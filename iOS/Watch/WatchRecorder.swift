import CoreLocation
import CoreMotion
import HealthKit
import SkiCore
import WatchKit

/// Records a day on the watch by itself, as an Apple Health workout. Every reading goes straight to disk.
@MainActor @Observable final class WatchRecorder: NSObject {
    static let shared = WatchRecorder()

    enum Phase { case idle, recording, paused, saving }

    private(set) var phase = Phase.idle
    private(set) var speed = 0.0
    private(set) var heartRate: Double?
    private(set) var hasPlace = false
    private(set) var segments: [Segment] = []
    /// What's happening right now, or nil when standing still.
    private(set) var current: Segment.Kind?
    /// The run just finished, shown for the first part of the ride back up.
    private(set) var lastRun: Segment?
    private(set) var problem: String?
    private(set) var refused = false

    @ObservationIgnored private let health = HKHealthStore()
    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private let altimeter = CMAltimeter()
    @ObservationIgnored private var session: HKWorkoutSession?
    @ObservationIgnored private var builder: HKLiveWorkoutBuilder?
    @ObservationIgnored private var recording: Recording?
    @ObservationIgnored private var detector = RunningDetector()
    @ObservationIgnored private var blend = AltitudeBlend()
    @ObservationIgnored private var climbed: Double?
    @ObservationIgnored private var lastTime = 0.0
    @ObservationIgnored private var lastLook = 0.0
    @ObservationIgnored private var announced = 0.0
    @ObservationIgnored private var hideRunAt = 0.0
    @ObservationIgnored private var starting = false

    var isBusy: Bool { phase != .idle || recording != nil }
    var runs: [Segment] { segments.filter { $0.kind == .run } }
    var vertical: Double { runs.reduce(0) { $0 + $1.vertical } }
    var topSpeed: Double { runs.map(\.topSpeed).max() ?? 0 }

    override private init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.activityType = .otherNavigation
    }

    func start(_ sport: Sport) async {
        // Gloves double-tap, and asking for permission takes a while.
        guard phase == .idle, !starting else { return }
        starting = true
        defer { starting = false }
        problem = nil
        // Only one workout can run at a time.
        Companion.shared.stop()
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        // Refusing Apple Health still leaves a recording, just without heart rate.
        try? await health.requestAuthorization(
            toShare: [.workoutType(), HKSeriesType.workoutRoute()],
            read: [HKQuantityType(.heartRate), HKQuantityType(.activeEnergyBurned), HKQuantityType(.distanceDownhillSnowSports)])
        guard manager.authorizationStatus != .denied, manager.authorizationStatus != .restricted else {
            problem = "Turn on Location for Corduroy in the watch’s Settings, under Privacy."
            return
        }
        let kind = HKWorkoutConfiguration()
        kind.activityType = sport == .ski ? .downhillSkiing : .snowboarding
        kind.locationType = .outdoor
        do {
            let new = try HKWorkoutSession(healthStore: health, configuration: kind)
            recording = try Recording(sport: sport)
            clear()
            attach(new, kind)
            new.startActivity(with: .now)
            phase = .recording
            startSensors()
            try? await builder?.beginCollection(at: .now)
        } catch {
            problem = "The recording couldn’t start. Check the watch has free space and try again."
            recording = nil
        }
    }

    /// Picks a day back up after the app was closed in the middle of it.
    func recover() async {
        guard phase == .idle, let old = try? await health.recoverActiveWorkoutSession(), let open = Recording.unfinished() else { return }
        attach(old, old.workoutConfiguration)
        recording = open
        clear()
        for p in open.track() { detector.add(p); lastTime = p.time }
        look(quietly: true)
        phase = old.state == .paused ? .paused : .recording
        startSensors()
    }

    func togglePause() {
        let working = session.map { $0.state == .running || $0.state == .paused } ?? false
        switch phase {
        case .recording: if working { session?.pause() } else { phase = .paused; speed = 0 }
        case .paused: if working { session?.resume() } else { phase = .recording }
        default: break
        }
    }

    func finish() async {
        guard phase == .recording || phase == .paused, let recording else { return }
        phase = .saving
        manager.stopUpdatingLocation()
        altimeter.stopRelativeAltitudeUpdates()
        let end = Date.now
        // Marked finished first, so nothing Apple Health does can lose the day.
        recording.finish()
        let track = recording.track()
        session?.stopActivity(with: end)
        if let builder {
            try? await builder.addMetadata([HKMetadataKeyExternalUUID: recording.id.uuidString,
                                            HKMetadataKeyElevationDescended: HKQuantity(unit: .meter(), doubleValue: vertical)])
            try? await builder.endCollection(at: end)
            // Without permission for Apple Health this fails, and the recording itself is unaffected.
            if let workout = try? await builder.finishWorkout() { try? await health.save(route: track, for: workout) }
        }
        session?.end()
        session = nil
        builder = nil
        self.recording = nil
        problem = nil
        clear()
        phase = .idle
        Outbox.shared.send()
    }

    // MARK: Inside

    private func clear() {
        detector = RunningDetector()
        blend = AltitudeBlend()
        climbed = nil
        segments = []
        current = nil
        lastRun = nil
        speed = 0
        heartRate = nil
        hasPlace = false
        lastTime = 0
        lastLook = 0
        announced = 0
    }

    private func attach(_ new: HKWorkoutSession, _ kind: HKWorkoutConfiguration) {
        session = new
        builder = new.associatedWorkoutBuilder()
        builder?.dataSource = HKLiveWorkoutDataSource(healthStore: health, workoutConfiguration: kind)
        builder?.delegate = self
        new.delegate = self
    }

    private func startSensors() {
        manager.allowsBackgroundLocationUpdates = true
        manager.startUpdatingLocation()
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, _ in
                guard let meters = data?.relativeAltitude.doubleValue else { return }
                MainActor.assumeIsolated { self?.climbed = meters }
            }
        }
    }

    /// Apple Health refused, or another app's workout took over. The track carries on without it.
    private func workoutLost() {
        guard phase == .recording || phase == .paused else { return }
        heartRate = nil
        problem = "Heart rate stopped. Your day is still recording."
    }

    private func add(_ l: CLLocation) {
        let time = l.timestamp.timeIntervalSince1970
        guard phase == .recording, l.horizontalAccuracy >= 0, time - lastTime >= 0.9 else { return }
        lastTime = time
        let p = TrackPoint(time: time, latitude: l.coordinate.latitude, longitude: l.coordinate.longitude,
                           altitude: blend.altitude(gps: l.altitude, accuracy: l.verticalAccuracy, relative: climbed),
                           course: l.course < 0 ? nil : l.course, speed: l.speed < 0 ? nil : l.speed,
                           horizontalAccuracy: l.horizontalAccuracy, verticalAccuracy: l.verticalAccuracy)
        recording?.add(p)
        detector.add(p)
        speed = p.speed ?? 0
        hasPlace = true
        if time - lastLook >= 10 { look(quietly: false) }
        if time > hideRunAt || current == .run { lastRun = nil }
    }

    private func look(quietly: Bool) {
        lastLook = lastTime
        detector.look()
        segments = detector.segments
        current = segments.last.flatMap { lastTime - $0.end < 25 ? $0.kind : nil }
        // A stop halfway down isn't the end of a run. Getting on a lift is.
        guard segments.last?.kind == .lift, let run = segments.dropLast().last, run.kind == .run, run.end > announced else { return }
        announced = run.end
        // An inferred lift means the signal was gone for a while, so the run is old news.
        guard !quietly, segments.last?.inferred == false else { return }
        lastRun = run
        hideRunAt = lastTime + 300
        WKInterfaceDevice.current().play(.success)
    }
}

extension WatchRecorder: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated { locations.forEach(add) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated { refused = [.denied, .restricted].contains(manager.authorizationStatus) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

extension WatchRecorder: HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutSession(_ session: HKWorkoutSession, didChangeTo to: HKWorkoutSessionState, from: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in
            guard self.phase == .recording || self.phase == .paused else { return }
            if to == .paused { self.phase = .paused; self.speed = 0 }
            if to == .running { self.phase = .recording }
            if to == .stopped || to == .ended { self.workoutLost() }
        }
    }

    nonisolated func workoutSession(_ session: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in self.workoutLost() }
    }

    /// Pressing the crown and the side button together, which works through any glove.
    nonisolated func workoutSession(_ session: HKWorkoutSession, didGenerate event: HKWorkoutEvent) {
        guard event.type == .pauseOrResumeRequest else { return }
        Task { @MainActor in self.togglePause() }
    }

    nonisolated func workoutBuilder(_ builder: HKLiveWorkoutBuilder, didCollectDataOf types: Set<HKSampleType>) {
        let kind = HKQuantityType(.heartRate)
        guard types.contains(kind), let seen = builder.statistics(for: kind), let latest = seen.mostRecentQuantity() else { return }
        let reading = HeartReading(time: (seen.mostRecentQuantityDateInterval()?.end ?? .now).timeIntervalSince1970,
                                   rate: latest.doubleValue(for: .count().unitDivided(by: .minute())))
        Task { @MainActor in
            self.heartRate = reading.rate
            self.recording?.add(reading)
        }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ builder: HKLiveWorkoutBuilder) {}
}
