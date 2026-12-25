import CoreLocation
import CoreMotion
import SkiCore
import SwiftUI
import UIKit
import UserNotifications

/// Records a day. Every reading goes straight to disk, so a dead battery or a crash loses nothing.
@MainActor @Observable final class Recorder: NSObject {
    enum Phase { case idle, recording, paused }

    private(set) var phase = Phase.idle
    private(set) var track: [TrackPoint] = []
    private(set) var legs: [SkiDay.Leg] = []
    private(set) var permission = CLAuthorizationStatus.notDetermined
    private(set) var resort: ResortMap?
    /// A run picked from today's list, to show on the map by itself.
    var spotlight: Int?
    /// Which way the phone points, from its compass.
    private var pointing: Double?
    /// When a pause ends by itself, if a time was set.
    private(set) var resumesAt: Date?

    @ObservationIgnored private var alarm: Task<Void, Never>?
    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private let altimeter = CMAltimeter()
    @ObservationIgnored private var background: CLBackgroundActivitySession?
    /// iOS only reopens an app it closed in the background if it was reading these. The readings themselves come from `manager`.
    @ObservationIgnored private var lifeline: Task<Void, Never>?
    @ObservationIgnored private var lastSign = Date.distantPast
    @ObservationIgnored private var watching = false
    @ObservationIgnored private var blend = AltitudeBlend()
    @ObservationIgnored private var climbed: Double?
    /// Whether GPS has given a height yet, and whether the pressure sensor has been lined up with it.
    @ObservationIgnored private var hasHeight = false
    @ObservationIgnored private var hasLevel = false
    @ObservationIgnored private var file: FileHandle?
    /// Record was tapped and iOS is asking about location, so go as soon as it's allowed.
    @ObservationIgnored private var wanted = false
    /// iOS hands over the last place it knew first, which can be hours old.
    @ObservationIgnored private var began = Date.distantPast
    @ObservationIgnored private var lastFlush = 0.0
    @ObservationIgnored private var lastRewrite = 0.0
    @ObservationIgnored private var lastLook = 0.0
    @ObservationIgnored private var looking = false
    @ObservationIgnored private var lookAgain = false
    /// Seconds the last look took.
    @ObservationIgnored private var cost = 0.0
    @ObservationIgnored private var finding = false
    @ObservationIgnored private var lastFind = 0.0
    @ObservationIgnored private let library: ResortLibrary
    @ObservationIgnored private let place = URL.documentsDirectory.appending(path: "Recording.csv")

    init(library: ResortLibrary) {
        self.library = library
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.activityType = .otherNavigation
        manager.pausesLocationUpdatesAutomatically = false
        permission = manager.authorizationStatus
    }

    /// When a pause was asked for, until when. Kept on disk, so a pause isn't taken for a crash when iOS has closed the app since.
    private var pausedUntil: Date? {
        get { UserDefaults.standard.object(forKey: "pausedUntil") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "pausedUntil") }
    }

    /// A recording that was cut off, by a flat battery or a restart, carries on where it stopped. One that was paused stays paused.
    func restore() {
        guard phase == .idle, reload(), let last = track.last else { return }
        phase = .paused
        Pulse.shared.load()
        if let until = pausedUntil {
            if until <= .now { if !isLeftOver { resume() } } else if until < .distantFuture { resume(in: until.timeIntervalSinceNow / Lookout.minute) }
        } else if Date.now.timeIntervalSince1970 - last.time < 7200, allowed { resume() }
        look()
    }

    /// A recording from an earlier day that nobody finished. Night skiing past midnight still counts as going on.
    var isLeftOver: Bool {
        guard phase == .paused, let last = track.last.map({ Date(timeIntervalSince1970: $0.time) }) else { return false }
        return !Calendar.current.isDateInToday(last) && last.timeIntervalSinceNow < -4 * 3600
    }

    /// Loads what's in the file. An empty one is a recording that never got a reading, so it goes.
    private func reload() -> Bool {
        guard let data = try? Data(contentsOf: place) else { return false }
        let points = SlopesFile.points(data)
        guard !points.isEmpty else { try? FileManager.default.removeItem(at: place); return false }
        track = points
        return true
    }

    var allowed: Bool { permission == .authorizedWhenInUse || permission == .authorizedAlways }

    func start() {
        guard phase == .idle else { return }
        guard allowed else { ask(); return }
        legs = []
        resort = nil
        (lastLook, lastFind, lastFlush, lastRewrite) = (0, 0, 0, 0)
        // A day that couldn't be saved is still in the file. Carry on with it rather than wipe it.
        if !reload() { track = [] }
        resume()
    }

    private func ask() {
        wanted = true
        manager.requestWhenInUseAuthorization()
    }

    func resume() {
        guard phase != .recording else { return }
        #if DEBUG
        if rehearsing { phase = .recording; Pulse.shared.carryOn(anew: false); return }
        #endif
        // "Allow Once" runs out, so a paused day may have to ask again.
        guard allowed else { ask(); return }
        wanted = false
        pausedUntil = nil
        // Coming off a timed break the phone is in a pocket, where iOS won't let a new session begin. So that one is kept.
        stopSensors(stayingAwake: resumesAt != nil)
        let anew = track.isEmpty
        phase = .recording
        began = .now
        open()
        blend = AltitudeBlend()
        climbed = nil
        (hasHeight, hasLevel) = (false, false)
        if background == nil { background = CLBackgroundActivitySession() }
        manager.allowsBackgroundLocationUpdates = true
        manager.startUpdatingLocation()
        face(UIApplication.shared.applicationState != .background)
        lifeline = Task { do { for try await update in CLLocationUpdate.liveUpdates(.otherNavigation) { if Task.isCancelled { break }; if still != update.stationary { still = update.stationary } } } catch {} }
        (lastSign, watching) = (.now, true)
        Pulse.shared.carryOn(anew: anew)
        Lookout.ask()
        Lookout.expect(within: 15 * Lookout.minute)
        showLive()
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, _ in
                guard let meters = data?.relativeAltitude.doubleValue else { return }
                MainActor.assumeIsolated { self?.climbed = meters }
            }
        }
    }

    func pause() {
        phase = .paused
        Pulse.shared.rest()
        stopSensors()
        pausedUntil = .distantFuture
        look()
        showLive()
    }

    /// Carries on by itself after a while, for a lunch nobody remembers to end.
    func resume(in minutes: Double) {
        guard phase == .paused, allowed else { return }
        stopSensors()
        let wait = minutes * Lookout.minute
        resumesAt = .now + wait
        pausedUntil = resumesAt
        // iOS puts an app that isn't doing anything to sleep, and it would miss the moment. Knowing roughly where you are keeps it awake for little battery.
        // Anything rougher than 100 m, or a distance filter, and iOS puts it to sleep anyway (since 16.4).
        background = CLBackgroundActivitySession()
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.allowsBackgroundLocationUpdates = true
        manager.startUpdatingLocation()
        Lookout.expect(within: wait + 3 * Lookout.minute, onBreak: true)
        alarm = Task {
            while let at = resumesAt, at > .now {
                try? await Task.sleep(for: .seconds(min(15, max(0.2, at.timeIntervalSinceNow))))
                if Task.isCancelled { return }
            }
            if resumesAt != nil { resume() }
        }
    }

    /// The compass only matters while someone looks at the map, so it stays off in a pocket.
    func face(_ seen: Bool) {
        guard seen, phase == .recording, CLLocationManager.headingAvailable() else { manager.stopUpdatingHeading(); pointing = nil; return }
        manager.headingFilter = 6
        manager.startUpdatingHeading()
    }

    func stayPaused() { if phase == .paused { stopSensors(); pausedUntil = .distantFuture } }

    /// Stops and hands back the finished track. It stays paused, with everything still in its file, until `forget`.
    func finish() -> [TrackPoint] {
        if phase == .recording { pause() } else { stayPaused() }
        return track
    }

    /// Call once the day is safely in the logbook, or to throw it away. `saved` is for the first, when its workout is about to be kept too.
    func forget(saved: Bool = false) {
        if !saved { Health.shared.discard() }
        stopSensors()
        phase = .idle
        track = []
        legs = []
        resort = nil
        spotlight = nil
        pausedUntil = nil
        Pulse.shared.forget()
        LiveDay.shared.end()
        try? FileManager.default.removeItem(at: place)
    }

    private func stopSensors(stayingAwake: Bool = false) {
        alarm?.cancel()
        (alarm, resumesAt) = (nil, nil)
        lifeline?.cancel()
        lifeline = nil
        watching = false
        Lookout.stop()
        if !stayingAwake { manager.stopUpdatingLocation() }
        manager.stopUpdatingHeading()
        pointing = nil
        manager.desiredAccuracy = kCLLocationAccuracyBest
        altimeter.stopRelativeAltitudeUpdates()
        if !stayingAwake {
            background?.invalidate()
            background = nil
        }
        try? file?.close()
        file = nil
    }

    func add(_ p: TrackPoint) {
        guard phase == .recording else { return }
        if let last = track.last, p.time <= last.time { return }
        track.append(p)
        write(p)
        WristLink.shared.moving(at: p.speed ?? 0)
        if watching, lastSign.timeIntervalSinceNow < -3 * Lookout.minute { lastSign = .now; Lookout.expect(within: 15 * Lookout.minute) }
        // Often enough to follow on screen, seldom enough in a pocket to spare the battery, and never more than a twentieth of the time.
        let pace = max(UIApplication.shared.applicationState == .active ? 5 : 20, cost * 20)
        if p.time - lastLook >= pace { look() }
    }

    // MARK: The file

    /// Opens the file to add to, making it if it isn't there.
    private func open() {
        if !FileManager.default.fileExists(atPath: place.path) { try? Data().write(to: place, options: .completeFileProtectionUntilFirstUserAuthentication) }
        file = try? FileHandle(forUpdating: place)
        // A crash can cut the last line short. End it, or the next reading would be glued to it and lost too.
        guard let file, let end = try? file.seekToEnd(), end > 0 else { return }
        try? file.seek(toOffset: end - 1)
        if (try? file.read(upToCount: 1)) != Data([10]) { try? file.write(contentsOf: Data([10])) }
    }

    private func write(_ p: TrackPoint) {
        do {
            guard let file else { throw CocoaError(.fileNoSuchFile) }
            try file.write(contentsOf: Data((SlopesFile.line(p) + "\n").utf8))
            // Past the system's own buffer once a minute, so a sudden power cut costs a minute at most.
            if p.time - lastFlush >= 60 { lastFlush = p.time; try file.synchronize() }
        } catch {
            // The phone is full, or the file is gone. Everything is still in memory, so keep trying to write it all again.
            guard p.time - lastRewrite >= 30 else { return }
            lastRewrite = p.time
            let all = Data(track.map { SlopesFile.line($0) + "\n" }.joined().utf8)
            guard (try? all.write(to: place, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil else { return }
            try? file?.close()
            open()
        }
    }

    /// Works out the lifts and runs so far, away from the main thread.
    private func look() {
        guard let last = track.last else { return }
        guard !looking else { lookAgain = true; return }
        (looking, lookAgain) = (true, false)
        lastLook = last.time
        findMap()
        let track = track, map = resort
        Task {
            let (legs, took) = await Task.detached {
                let clock = ContinuousClock(), start = clock.now
                let legs = SkiDay(resort: "", track: track.alongSlope(), secondsFromGMT: 0, map: map).legs
                return (legs, Double((clock.now - start).components.attoseconds) / 1e18 + Double((clock.now - start).components.seconds))
            }.value
            cost = took
            looking = false
            if phase != .idle { self.legs = legs; showLive() }
            if lookAgain { look() }
        }
    }

    /// Looks for the resort's map on the side, so runs keep being counted while a download waits for a signal.
    /// Asks again now and then, in case recording began at the hotel.
    private func findMap() {
        guard !finding, let now = track.last?.time, now - lastFind >= (resort == nil ? 120 : 600) else { return }
        finding = true
        lastFind = now
        let track = track, library = library
        Task {
            let found = await library.map(around: track)
            finding = false
            guard phase != .idle, let found else { return }
            let first = resort == nil
            resort = found
            if first { look() }
        }
    }

    // MARK: What's happening now

    /// The last reading, unless it's too old to say anything about now, as it is indoors or in a gondola.
    var fresh: TrackPoint? {
        #if DEBUG
        if rehearsing { return track.last }
        #endif
        return track.last.flatMap { Date.now.timeIntervalSince1970 - $0.time < 12 ? $0 : nil }
    }
    #if DEBUG
    @ObservationIgnored fileprivate var rehearsing = false
    #endif
    /// Standing in one place, when iOS may send nothing new though the signal is fine.
    private(set) var still = false
    var speed: Double { fresh == nil ? 0 : track.newestSpeed ?? 0 }
    /// Which way you're headed: where you're going, or where the phone points while you stand still.
    var facing: Double? {
        if let p = fresh, p.speed ?? 0 > 1.5, let course = p.course { return course }
        return pointing
    }
    /// Without Precise Location, iOS gives a place somewhere within a few kilometers, which is no use for a run.
    var isPrecise: Bool { manager.accuracyAuthorization == .fullAccuracy }
    /// Going somewhere, though it isn't clear yet whether that's a run or a lift.
    var moving: Bool { speed > 2 }
    var runs: [SkiDay.Leg] { legs.filter { $0.segment.kind == .run } }
    var vertical: Double { runs.reduce(0) { $0 + $1.segment.vertical } }
    var topSpeed: Double { runs.map(\.segment.topSpeed).max() ?? 0 }

    /// The lift or run under way, if it hasn't ended.
    var current: SkiDay.Leg? {
        guard let leg = legs.last, let now = track.last?.time, now - leg.segment.end < 20 else { return nil }
        return leg
    }
}

/// Speaks up if a recording goes quiet. The message is always set for a while from now and pushed back as readings come in,
/// so it still arrives when iOS has closed the app and nothing here is running.
@MainActor enum Lookout {
    private static let id = "quiet"
    /// Seconds in a minute, unless a test is in a hurry.
    static let minute: Double = {
        #if DEBUG
        if CommandLine.arguments.contains("--short-breaks") { return 1 }
        #endif
        return 60
    }()
    private static var center: UNUserNotificationCenter { .current() }

    static func ask() {
        guard UIApplication.shared.applicationState == .active else { return }
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func expect(within seconds: Double, onBreak: Bool = false) {
        let note = UNMutableNotificationContent()
        note.title = onBreak ? "Your break is over" : "Is Corduroy still recording?"
        note.body = onBreak ? "Recording hasn’t started again. Open Corduroy to carry on." : "Nothing has come in for 15 minutes. Open Corduroy and it picks up where it stopped."
        note.sound = .default
        note.interruptionLevel = .active
        center.add(UNNotificationRequest(identifier: id, content: note, trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, seconds), repeats: false)))
    }

    static func stop() {
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
    }
}

extension Recorder: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated {
            if let at = resumesAt, at <= .now { resume() }
            for l in locations where l.horizontalAccuracy >= 0 && l.timestamp > began - 5 {
                let time = l.timestamp.timeIntervalSince1970
                #if targetEnvironment(simulator)
                let known = true
                #else
                let known = l.verticalAccuracy > 0
                #endif
                hasHeight = hasHeight || known
                // The first fixes often have a place but call the height 0. Kept, they'd look like a lift from sea level.
                guard hasHeight else { continue }
                if known, climbed != nil { hasLevel = true }
                let height = known || (hasLevel && climbed != nil)
                    ? blend.altitude(gps: l.altitude, accuracy: l.verticalAccuracy, relative: climbed)
                    : track.last?.altitude ?? l.altitude
                add(TrackPoint(time: time, latitude: l.coordinate.latitude, longitude: l.coordinate.longitude,
                               altitude: height, course: l.course < 0 ? nil : l.course, speed: l.speed < 0 ? nil : l.speed,
                               horizontalAccuracy: l.horizontalAccuracy, verticalAccuracy: l.verticalAccuracy))
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading new: CLHeading) {
        MainActor.assumeIsolated { if new.headingAccuracy >= 0 { pointing = new.trueHeading >= 0 ? new.trueHeading : new.magneticHeading } }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            permission = manager.authorizationStatus
            guard permission != .notDetermined else { return }
            // Only if they tapped Record. Location can also be allowed for the map alone.
            let go = wanted
            wanted = false
            if allowed {
                if go { phase == .idle ? start() : resume() }
            } else if phase == .recording {
                pause()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

#if DEBUG
extension Recorder {
    /// Plays a saved day through the recorder, for testing without a mountain.
    /// `--now` moves the day's clock so it happens at this very moment, `--skip` starts it that many seconds in.
    func rehearse(_ whole: [TrackPoint], times faster: Double) async {
        let arguments = CommandLine.arguments
        let skip = arguments.firstIndex(of: "--skip").flatMap { arguments.dropFirst($0 + 1).first }.flatMap(Double.init) ?? 0
        var day = whole.filter { $0.time >= (whole.first?.time ?? 0) + skip }
        if arguments.contains("--now"), let first = day.first?.time {
            let later = Date.now.timeIntervalSince1970 - first
            for i in day.indices { day[i].time += later }
        }
        track = []; legs = []; resort = nil; rehearsing = true
        try? Data().write(to: place)
        file = try? FileHandle(forWritingTo: place)
        phase = .recording
        if arguments.contains("--now") { Pulse.shared.carryOn(anew: true) }
        for (i, p) in day.enumerated() {
            guard phase != .idle else { return }
            if i > 0 {
                let wait = min(p.time - day[i - 1].time, 60) / faster
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            }
            add(p)
            if arguments.contains("--wrist"), i == 20 { Health.shared.watchJoined() }
            if arguments.contains("--wrist"), i % 5 == 0, let news = try? JSONEncoder().encode(WristNews(beats: [HeartReading(time: p.time, rate: 100 + (p.speed ?? 0) * 3)], energy: Double(i) / 10)) { WristLink.shared.hear(news) }
            if arguments.contains("--pulse"), phase == .recording { Pulse.shared.pretend(p, going: current?.segment.kind) }
        }
    }
}
#endif
