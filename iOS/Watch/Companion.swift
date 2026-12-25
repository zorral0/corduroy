import HealthKit
import SkiCore
import WatchKit

/// Heart rate for a day the phone is recording. The phone starts this, pauses it and ends it, so nobody has to touch the watch.
/// It saves no workout of its own: the phone does that, with the runs and the route.
@MainActor @Observable final class Companion: NSObject {
    static let shared = Companion()

    private(set) var isOn = false
    private(set) var isPaused = false
    private(set) var heartRate: Double?
    private(set) var hill: HillNews?
    private(set) var reachesPhone = false

    @ObservationIgnored private let health = HKHealthStore()
    @ObservationIgnored private var session: HKWorkoutSession?
    @ObservationIgnored private var builder: HKLiveWorkoutBuilder?
    @ObservationIgnored private var unsent: [HeartReading] = []
    @ObservationIgnored private var energy = 0.0
    @ObservationIgnored private var reached = Date.now
    @ObservationIgnored private var tried = Date.distantPast
    @ObservationIgnored private var keeper: Task<Void, Never>?
    @ObservationIgnored private var starting = false

    /// Asked when the app is first opened, so the question doesn't come up on the mountain.
    func askEarly() async {
        try? await health.requestAuthorization(
            toShare: [.workoutType(), HKSeriesType.workoutRoute()],
            read: [HKQuantityType(.heartRate), HKQuantityType(.activeEnergyBurned), HKQuantityType(.distanceDownhillSnowSports)])
    }

    func start(_ kind: HKWorkoutConfiguration) async {
        // A day the watch records by itself has its own heart rate.
        guard !WatchRecorder.shared.isBusy, !starting else { return }
        if session != nil { await mirror(); return }
        starting = true
        defer { starting = false }
        await askEarly()
        guard let new = try? HKWorkoutSession(healthStore: health, configuration: kind) else { return }
        attach(new, kind)
        await mirror()
        let now = Date.now
        new.startActivity(with: now)
        try? await builder?.beginCollection(at: now)
        WKInterfaceDevice.current().play(.start)
    }

    /// watchOS closed the app in the middle of a day.
    func recover() async {
        guard session == nil, let old = try? await health.recoverActiveWorkoutSession() else { return }
        attach(old, old.workoutConfiguration)
        isPaused = old.state == .paused
        await mirror()
    }

    func stop() {
        session?.end()
        close()
    }

    // MARK: Inside

    private func attach(_ new: HKWorkoutSession, _ kind: HKWorkoutConfiguration) {
        session = new
        builder = new.associatedWorkoutBuilder()
        let source = HKLiveWorkoutDataSource(healthStore: health, workoutConfiguration: kind)
        // The phone knows how far each run was.
        source.disableCollection(for: HKQuantityType(.distanceDownhillSnowSports))
        builder?.dataSource = source
        builder?.delegate = self
        new.delegate = self
        (isOn, isPaused, reached) = (true, false, .now)
        keeper = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                await self?.keepUp()
            }
        }
    }

    private func mirror() async {
        guard let session else { return }
        tried = .now
        reachesPhone = (try? await session.startMirroringToCompanionDevice()) != nil
        if reachesPhone { reached = .now }
    }

    private func keepUp() async {
        guard let session else { return }
        if !reachesPhone {
            // The phone is off, or left behind. Without it this only costs battery.
            if reached.timeIntervalSinceNow < -45 * 60 { stop(); return }
            if tried.timeIntervalSinceNow < -20 { await mirror() }
            guard reachesPhone else { return }
        }
        // There's a limit to how much may go at once, which only matters after a long time out of reach.
        let some = Array(unsent.prefix(1000))
        guard !some.isEmpty, let data = try? JSONEncoder().encode(WristNews(beats: some, energy: energy)) else { return }
        do {
            try await session.sendToRemoteWorkoutSession(data: data)
            unsent.removeFirst(min(some.count, unsent.count))
            reached = .now
        } catch { reachesPhone = false }
    }

    private func close() {
        keeper?.cancel()
        // The heartbeats stay in Apple Health. Only the workout itself is dropped, because the phone saves the real one.
        let old = builder
        Task { try? await old?.endCollection(at: .now); old?.discardWorkout() }
        (keeper, session, builder, hill, heartRate) = (nil, nil, nil, nil, nil)
        (isOn, isPaused, reachesPhone, unsent, energy) = (false, false, false, [], 0)
    }
}

extension Companion: HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutSession(_ session: HKWorkoutSession, didChangeTo to: HKWorkoutSessionState, from: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in
            guard session === self.session else { return }
            switch to {
            case .paused: (self.isPaused, self.heartRate) = (true, nil)
            case .running: self.isPaused = false
            case .stopped: session.end()
            case .ended: self.close()
            default: break
            }
        }
    }

    nonisolated func workoutSession(_ session: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in if session === self.session { self.close() } }
    }

    nonisolated func workoutSession(_ session: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) {
        guard let last = data.last, let news = try? JSONDecoder().decode(HillNews.self, from: last) else { return }
        Task { @MainActor in
            // A new run counted is worth a tap on the wrist.
            if let runs = self.hill?.runs, news.runs > runs { WKInterfaceDevice.current().play(.success) }
            self.hill = news
        }
    }

    nonisolated func workoutSession(_ session: HKWorkoutSession, didDisconnectFromRemoteDeviceWithError error: Error?) {
        Task { @MainActor in if session === self.session { self.reachesPhone = false } }
    }

    nonisolated func workoutBuilder(_ builder: HKLiveWorkoutBuilder, didCollectDataOf types: Set<HKSampleType>) {
        let kind = HKQuantityType(.heartRate)
        let burned = builder.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie())
        var reading: HeartReading?
        if types.contains(kind), let seen = builder.statistics(for: kind), let latest = seen.mostRecentQuantity() {
            reading = HeartReading(time: (seen.mostRecentQuantityDateInterval()?.end ?? .now).timeIntervalSince1970,
                                   rate: latest.doubleValue(for: .count().unitDivided(by: .minute())))
        }
        Task { @MainActor [reading] in
            guard self.isOn else { return }
            if let burned { self.energy = burned }
            guard let reading else { return }
            self.heartRate = reading.rate
            self.unsent.append(reading)
        }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ builder: HKLiveWorkoutBuilder) {}
}
