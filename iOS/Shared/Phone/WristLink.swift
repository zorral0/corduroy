import HealthKit
import SkiCore
import WatchConnectivity

/// The watch's part in a recording made on this phone. Pressing Record here starts our app over there, and its heart rate comes back.
/// Nothing on the phone waits for it: a watch left at home changes nothing but the heart rate.
@MainActor @Observable final class WristLink: NSObject {
    static let shared = WristLink()

    enum Watch { case none, withoutApp, ready }

    private(set) var watch = Watch.none
    /// Sending heart rate right now.
    private(set) var isOn = false
    /// Kilocalories the watch has measured since the recording began. It starts at nothing again if the watch had to begin anew.
    @ObservationIgnored private(set) var energy = 0.0
    @ObservationIgnored private var before = 0.0
    @ObservationIgnored private var session: HKWorkoutSession?
    /// Whether a recording is going on, or resting, that a watch may join.
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var resting = false
    @ObservationIgnored private var hill = HillNews(title: "", runs: 0, vertical: 0, topSpeed: 0, speed: 0)
    @ObservationIgnored private var told: HillNews?
    @ObservationIgnored private var toldAt = Date.distantPast

    /// Has to be in place as soon as the app starts, because the watch can open the app in a pocket to get back in touch.
    func listen(_ store: HKHealthStore) {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        store.workoutSessionMirroringStartHandler = { [self] new in
            new.delegate = self
            Task { @MainActor in await take(new) }
        }
    }

    /// Call when iOS says something changed about the watch.
    func look() {
        let link = WCSession.default
        guard WCSession.isSupported(), link.activationState == .activated else { return }
        watch = !link.isPaired ? .none : link.isWatchAppInstalled ? .ready : .withoutApp
    }

    /// Starts our app on the watch. False if it isn't there, or doesn't answer within a while.
    func ask(_ kind: HKWorkoutConfiguration, _ store: HKHealthStore) async -> Bool {
        (wanted, resting) = (true, false)
        look()
        guard watch == .ready else { return false }
        guard (try? await store.startWatchApp(toHandle: kind)) != nil else { return false }
        for _ in 0..<40 where session == nil { try? await Task.sleep(for: .milliseconds(500)) }
        return session != nil
    }

    private func take(_ new: HKWorkoutSession) async {
        // After a crash the watch can be back before the recording is.
        for _ in 0..<10 where !wanted { try? await Task.sleep(for: .seconds(1)) }
        guard wanted else { new.end(); return }
        session = new
        isOn = true
        told = nil
        if resting { new.pause() } else if new.state == .paused { new.resume() }
        Health.shared.watchJoined()
        tell()
    }

    func resume() -> Bool {
        (wanted, resting) = (true, false)
        guard let session else { return false }
        session.resume()
        return true
    }

    func pause() {
        resting = true
        session?.pause()
    }

    /// The day is over. Gives back the energy the watch measured, if it was there.
    func finish() -> Double? {
        let burned = energy
        session?.end()
        (session, isOn, wanted, resting, told, energy, before) = (nil, false, false, false, nil, 0, 0)
        return burned >= 1 ? burned : nil
    }

    // MARK: To the wrist

    func show(_ title: String, runs: Int, vertical: Double, topSpeed: Double) {
        (hill.title, hill.runs, hill.vertical, hill.topSpeed) = (title, runs, vertical, topSpeed)
        tell()
    }

    func moving(at speed: Double) {
        hill.speed = speed
        if toldAt.timeIntervalSinceNow < -4, abs(speed - (told?.speed ?? 0)) > 0.4 { tell() }
    }

    private func tell() {
        guard let session, hill != told, let data = try? JSONEncoder().encode(hill) else { return }
        (told, toldAt) = (hill, .now)
        Task { try? await session.sendToRemoteWorkoutSession(data: data) }
    }

    // MARK: From the wrist

    func hear(_ data: Data) {
        guard let news = try? JSONDecoder().decode(WristNews.self, from: data) else { return }
        // Less than last time means the watch started over.
        if before + news.energy < energy { before = energy }
        energy = before + news.energy
        for b in news.beats { Pulse.shared.add(b, from: .health) }
    }

    private func lost(_ old: HKWorkoutSession) {
        // Out of reach. The watch keeps counting and gets back in touch by itself.
        if session === old { (session, isOn) = (nil, false) }
    }
}

extension WristLink: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(_ session: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) {
        Task { @MainActor in data.forEach(self.hear) }
    }

    nonisolated func workoutSession(_ session: HKWorkoutSession, didDisconnectFromRemoteDeviceWithError error: Error?) {
        Task { @MainActor in self.lost(session) }
    }

    nonisolated func workoutSession(_ session: HKWorkoutSession, didChangeTo to: HKWorkoutSessionState, from: HKWorkoutSessionState, date: Date) {
        guard to == .ended || to == .stopped else { return }
        Task { @MainActor in self.lost(session) }
    }

    nonisolated func workoutSession(_ session: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in self.lost(session) }
    }
}
