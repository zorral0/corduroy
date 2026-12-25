import SkiCore
import WidgetKit

/// The few places the app calls out to the Lock Screen, widgets, watch and Apple Health.
extension AppModel {
    /// Call once at launch, after the logbook has loaded.
    func connectExtras() {
        publish()
        // One left over from a recording that's gone.
        if recorder.phase == .idle { LiveDay.shared.end() }
        WatchInbox.shared.start { [weak self] in await self?.keep(fromWatch: $0) ?? false }
    }

    /// Call whenever the logbook changes.
    func publish() {
        let glance = Glance(days)
        guard glance != Shelf.read() else { return }
        Shelf.write(glance)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Opens the day a widget points at. False means the link is a file to import.
    func follow(_ url: URL) -> Bool {
        guard url.scheme == "corduroy" else { return false }
        let days = days.isEmpty ? store.all() : days
        if let id = UUID(uuidString: url.lastPathComponent), let day = days.first(where: { $0.id == id }) {
            tab = .days
            show(day)
        }
        return true
    }

    func heartFile(for day: UUID) -> URL {
        store.folder.appending(path: day.uuidString).appending(path: "heart.csv")
    }

    /// The recording's own heart rate, or whatever Apple Health has for that time.
    func beats(for day: SkiDay) async -> [HeartReading] {
        let own = HeartFile.read(heartFile(for: day.id))
        return own.isEmpty ? await Health.shared.heartRate(from: Date(timeIntervalSince1970: day.start), to: Date(timeIntervalSince1970: day.end)) : own
    }

    /// Days that couldn't go to Apple Health when they were saved, because the phone was locked or the app was closed.
    func payHealth() async {
        guard Health.shared.isOn, recorder.phase == .idle else { return }
        for day in days where Health.shared.owed.contains(day.id.uuidString) {
            let store = store, track = await Task.detached { store.track(for: day) }.value
            _ = try? await Health.shared.save(day, track: track, sport: [.snowboard, .splitboard].contains(day.gear) ? .snowboard : .ski, beats: HeartFile.read(heartFile(for: day.id)))
        }
    }

    private func keep(fromWatch w: WatchDay) async -> Bool {
        // Sent twice because our answer got lost.
        if days.contains(where: { $0.id == w.id }) { return true }
        guard !w.track.isEmpty else { return true }
        let map = await library.map(around: w.track)
        let resort = await filed(w.track, as: map?.name ?? Self.unnamed, on: map)
        let day = await Task.detached {
            SkiDay(id: w.id, resort: resort, track: w.track, secondsFromGMT: w.secondsFromGMT, map: map)
        }.value
        do {
            try keep(day, track: w.track)
            if !w.heart.isEmpty { try? HeartFile.write(w.heart, to: heartFile(for: day.id)) }
            return true
        } catch {
            return false
        }
    }
}

extension Recorder {
    /// Call each time the lifts and runs are worked out again, and when pausing.
    func showLive() {
        let leg = current
        let doing: OnTheHill.ContentState.Doing = switch (phase, leg?.segment.kind) {
        case (.paused, _): .paused
        case (_, .run): .skiing
        case (_, .lift): .lift
        case (_, .climb): .climbing
        case (_, nil): moving ? .moving : .stopped
        }
        // The trail you're on now, not the one you spent longest on.
        let trail = leg?.trails.last
        let state = OnTheHill.ContentState(doing: doing, name: doing == .skiing ? trail?.name : doing == .lift ? leg?.lift : nil,
                                           difficulty: doing == .skiing ? trail?.difficulty : nil,
                                           runs: runs.count, vertical: vertical, topSpeed: topSpeed)
        LiveDay.shared.update(state)
        WristLink.shared.show(state.title, runs: state.runs, vertical: state.vertical, topSpeed: state.topSpeed)
    }
}
