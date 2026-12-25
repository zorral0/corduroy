import SkiCore
import SwiftUI

@main struct CorduroyApp: App {
    @State private var model: AppModel

    init() {
        let model = AppModel()
        Health.shared.listen()
        // When iOS reopens the app in a pocket there's no screen to wait for, and a recording has to be taken up again right away.
        model.recorder.restore()
        _model = State(initialValue: model)
    }

    var body: some Scene {
        WindowGroup {
            Stage()
                .environment(model)
                .task { await model.start() }
                .onOpenURL { url in if !model.follow(url) { Task { await model.importDay(url) } } }
        }
    }
}

@MainActor @Observable final class AppModel {
    enum Tab { case days, ski, friends }
    /// Pages opened in the logbook.
    enum Page: Hashable { case trip(UUID), season, year(Int) }

    var tab = Tab.days
    private(set) var days: [SkiDay] = []
    var problem: String?
    var path: [Page] = []
    /// The day that's open over the mountain.
    private(set) var open: OpenDay?
    var showsRecorder = false
    /// A finished recording is being put in the logbook.
    private(set) var saving = false
    @ObservationIgnored private var importing: Set<String> = []
    var modal: Modal?
    /// The season whose story is playing.
    var year: Int?
    /// Trips still ahead, or going on now.
    var trips: [PlannedTrip] = PlannedTrip.read() { didSet { PlannedTrip.write(trips) } }

    let mountain = Mountain()
    #if DEBUG
    var replayFirst = false
    var also: String?
    var runFirst: Int?
    #endif
    /// The resort whose page is open.
    private(set) var visiting: ResortPlace?
    @ObservationIgnored private var feeds: [String: Conditions] = [:]
    /// Weather and snow where the map is.
    var conditions: Conditions { conditions(mountain.resort) }
    /// Resorts kept in the guide, in your order.
    var favorites: [ResortPlace] = Favorites.read() { didSet { Favorites.write(favorites) } }
    let friends = Friends()
    var saved: [SavedItem] = SavedFile.read() { didSet { SavedFile.write(saved) } }

    let store = DayStore(folder: .documentsDirectory.appending(path: "Days"))
    let library = ResortLibrary()
    @ObservationIgnored private(set) lazy var recorder = Recorder(library: library)

    func start() async {
        #if DEBUG
        if CommandLine.arguments.contains("--no-signal") { URLProtocol.registerClass(NoSignal.self) }
        #endif
        days = store.all()
        // Files shared to the app land here.
        let inbox = URL.documentsDirectory.appending(path: "Inbox")
        for file in (try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? [] {
            await importDay(file)
        }
        recorder.restore()
        await tidy()
        // Cut off in the middle of a day, so go straight back to it.
        showsRecorder = recorder.phase != .idle
        connectExtras()
        if favorites.isEmpty, let home = await home() { favorites = [home] }
        #if DEBUG
        let arguments = CommandLine.arguments
        if arguments.contains("--season") { path = [.season] }
        if arguments.contains("--year") { path = [.season]; year = SeasonSummary.season(at: .now, in: .current) }
        if arguments.contains("--ski") { tab = .ski }
        if arguments.contains("--friends") { tab = .friends }
        if arguments.contains("--with-friend"), friends.days.isEmpty, let day = days.first {
            // The same day a little later and to the side, so there's someone to compare with.
            let theirs = store.track(for: day).map { p in var q = p; q.time += 45; q.latitude += 0.00006; q.speed = q.speed.map { $0 * 1.04 }; return q }
            var made = SkiDay(resort: day.resort, track: theirs, secondsFromGMT: day.secondsFromGMT)
            if let map = await library.map(around: theirs) { made.name(from: map, track: theirs) }
            try? friends.add(made, track: theirs, from: "Alex Roy")
        }
        if arguments.contains("--with-trip"), trips.isEmpty, let home = await home() {
            trips = [PlannedTrip(name: "Christmas at Tremblant", start: .now.addingTimeInterval(-86_400), end: .now.addingTimeInterval(3 * 86_400), resort: home, people: ["Alex Roy", "Maya"])]
        }
        if arguments.contains("--trip-page"), let trip = trips.first { modal = .trip(trip) }
        if arguments.contains("--past-trip"), let day = days.first { path = [.trip(Trip(days: [day]).id)] }
        if arguments.contains("--visit"), let home = await home() { tab = .ski; visit(home) }
        if let i = arguments.firstIndex(of: "--look"), let l = arguments.dropFirst(i + 1).first.flatMap(Look.init) { mountain.look = l }
        if arguments.contains("--replay") { replayFirst = true }
        if let i = arguments.firstIndex(of: "--map") {
            tab = .ski
            if let l = arguments.dropFirst(i + 1).first.flatMap(Layer.init) { mountain.layer = l }
        }
        if let i = arguments.firstIndex(of: "--resort"), arguments.count > i + 3, let lat = Double(arguments[i + 2]), let lon = Double(arguments[i + 3]) {
            tab = .ski
            await mountain.open(ResortPlace(name: arguments[i + 1], place: Coordinate(lat, lon), zone: nil), library: library)
        }
        if let i = arguments.firstIndex(of: "--draw") { let c = arguments[i + 1].split(separator: ",").compactMap { Double($0) }; Task { try? await Task.sleep(for: .seconds(4)); mountain.draw(.route); try? await Task.sleep(for: .seconds(1)); for k in stride(from: 0, to: c.count - 1, by: 2) { mountain.tapped(Coordinate(c[k], c[k + 1]), saved: []) } } }
        if let i = arguments.firstIndex(of: "--down"), let far = arguments.dropFirst(i + 1).first.flatMap(Double.init) {
            // Scrolls whatever is in front, so a picture can be taken of what's further down.
            Task {
                try? await Task.sleep(for: .seconds(6))
                @MainActor func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }
                let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
                let front = windows.flatMap(all).compactMap { $0 as? UIScrollView }.last { $0.contentSize.height > $0.bounds.height + 20 && $0.bounds.width > 250 }
                if let front { front.setContentOffset(CGPoint(x: 0, y: min(far, front.contentSize.height - front.bounds.height + front.adjustedContentInset.bottom)), animated: false) }
            }
        }
        if arguments.contains("--tracks") { mountain.showsTracks = true }
        if arguments.contains("--open-now") { mountain.showsStatus = true }
        if let i = arguments.firstIndex(of: "--pick"), arguments.count > i + 1 { Task { try? await Task.sleep(for: .seconds(4)); mountain.pick = .trail(arguments[i + 1].replacingOccurrences(of: "_", with: " ")) } }
        if arguments.contains("--flicker") { Task { try? await Task.sleep(for: .seconds(4)); mountain.draw(.route); try? await Task.sleep(for: .milliseconds(60)); mountain.stopDrawing() } }
        if let i = arguments.firstIndex(of: "--run") { runFirst = arguments.dropFirst(i + 1).first.flatMap(Int.init) }
        if let i = arguments.firstIndex(of: "--also") { also = arguments.dropFirst(i + 1).first }
        if arguments.contains("--first-day"), let day = days.first { show(day) }
        if arguments.contains("--record") { showsRecorder = true }
        // `sent` stands for the first day, sent to yourself.
        if let i = arguments.firstIndex(of: "--open-file"), let path = arguments.dropFirst(i + 1).first {
            if path == "sent", let day = days.first, let file = sendable(day, track: store.track(for: day)) { await importDay(file) } else { await importDay(URL(filePath: path)) }
        }
        if let i = arguments.firstIndex(of: "--sheet") {
            modal = switch arguments.dropFirst(i + 1).first { case "layers": .layers; case "search": .search; case "library": .library(.route); case "trip": .add; case "resorts": .resorts; case "patrol": .patrol; case "runs": .runs; case "status": .status; case "health": .health; case "help": .help; default: .settings }
        }
        if arguments.contains("--health-report") { try? await Health.shared.report().write(to: .documentsDirectory.appending(path: "health.txt"), atomically: true, encoding: .utf8) }
        if let i = arguments.firstIndex(of: "--rehearse"), let day = days.first {
            showsRecorder = true
            await recorder.rehearse(store.track(for: day), times: arguments.dropFirst(i + 1).first.flatMap(Double.init) ?? 30)
        }
        #endif
    }

    // MARK: What's open

    func show(_ day: SkiDay) {
        modal = nil
        mountain.pick = nil
        mountain.stopDrawing()
        guard open?.day.id != day.id else { return }
        open?.player?.stop()
        open = OpenDay(day)
    }

    func close() {
        open?.player?.stop()
        open = nil
    }

    /// One set of feeds for each resort, so a list of them can load side by side and going back is instant.
    func conditions(_ place: ResortPlace?) -> Conditions {
        let key = place.map { "\(($0.place.latitude * 50).rounded()) \(($0.place.longitude * 50).rounded())" } ?? ""
        if let known = feeds[key] { return known }
        let made = Conditions()
        feeds[key] = made
        return made
    }

    /// Opens a resort's page while the camera goes there.
    func visit(_ place: ResortPlace) {
        modal = nil
        mountain.pick = nil
        mountain.unframe()
        visiting = place
        Recents.add(place)
        Task { await mountain.show(place, library: library) }
    }

    func leaveResort() { visiting = nil }

    /// Goes to the recording, or to the button that starts one.
    func record() {
        mountain.pick = nil
        showsRecorder = true
    }

    /// Opens where you last skied, or the last resort looked at.
    func openHome() async {
        guard mountain.resort == nil else { return }
        if let place = await home() { await mountain.open(place, library: library) }
        else if let first = await library.known().first { await mountain.open(first, library: library) }
    }

    /// The resort to open first: the last one looked at, or the last one skied.
    func home() async -> ResortPlace? {
        if let recent = Recents.read().first { return recent }
        let store = store
        if let day = days.first, let p = await Task.detached(operation: { store.track(for: day).first { $0.horizontalAccuracy >= 0 } }).value {
            return ResortPlace(name: day.resort, place: Coordinate(p.latitude, p.longitude), zone: nil)
        }
        return nil
    }

    /// Yesterday's recording, left paused overnight, goes in the logbook rather than swallowing today.
    func tidy() async {
        guard recorder.isLeftOver, !saving else { return }
        await saveRecording(opening: false)
        if recorder.phase == .idle { mountain.notice = "Your last recording is saved in your logbook" }
    }

    func importDay(_ url: URL) async {
        // Opening the app with a file asks for it twice: once for the file, once for what's in the inbox.
        guard importing.insert(url.lastPathComponent).inserted else { return }
        let isOurs = url.deletingLastPathComponent().lastPathComponent == "Inbox"
        defer {
            importing.remove(url.lastPathComponent)
            // The copy iOS made for us. Left there, it would be brought in again the next time the app opens.
            if isOurs { try? FileManager.default.removeItem(at: url) }
        }
        if isOurs, !FileManager.default.fileExists(atPath: url.path) { return }
        if days.isEmpty { days = store.all() }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if ["gpx", "kml", "geojson", "json"].contains(url.pathExtension.lowercased()) { return await importMap(url) }
        if url.pathExtension.lowercased() == "corduroy" {
            do {
                let sent = try SentDay(Data(contentsOf: url))
                // Two people who never gave their names can't be told apart, unless they skied at the same time.
                var name = sent.name.isEmpty ? "Friend" : sent.name, n = 2
                while sent.name.isEmpty, friends.days[name]?.contains(where: { $0.id != sent.day.id && $0.start < sent.day.end && $0.end > sent.day.start }) == true { name = "Friend \(n)"; n += 1 }
                try friends.add(sent.day, track: sent.points, from: name)
                tab = .friends
            } catch { problem = "“\(url.lastPathComponent)” couldn’t be read. Ask for it to be sent again." }
            return
        }
        do {
            let file = try await Task.detached { try SlopesFile(contentsOf: url) }.value
            let track = file.raw.alongSlope()
            guard let first = track.first, let last = track.last else { throw SlopesFile.Problem.damaged }
            guard !has(first, last) else { mountain.notice = "That day is already in your logbook."; return }
            let resort = await filed(track, as: file.resort)
            let day = await Task.detached { SkiDay(resort: resort, track: track, secondsFromGMT: file.secondsFromGMT) }.value
            guard !has(first, last) else { return }
            try keep(day, track: track)
            // It names itself once it's open.
            if recorder.phase == .idle { tab = .days; show(day) } else { Task { await name(day, track: track) } }
        } catch {
            problem = "“\(url.lastPathComponent)” couldn’t be read. Export the day from Slopes again, choosing Slopes File."
        }
    }

    /// The very same recording is already here. One made by another app alongside ours starts at nearly the same moment,
    /// but it's a day of its own and must never replace ours.
    private func has(_ first: TrackPoint, _ last: TrackPoint) -> Bool {
        days.contains { abs($0.start - first.time) < 1 && abs($0.end - last.time) < 1 }
    }

    /// GPX and KML can hold recordings, which become days, and places and routes, which go on the map.
    private func importMap(_ url: URL) async {
        do {
            let read = try await Task.detached { try MapFile.read(Data(contentsOf: url)) }.value
            let new = read.items.filter { item in !saved.contains { $0.name == item.name && $0.path == item.path } }
            saved += new
            if !new.isEmpty { mountain.notice = new.count == 1 ? "“\(new[0].name)” is on your map." : "\(new.count) places and routes are on your map." }
            var latest: SkiDay?
            for var r in read.recordings {
                guard let first = r.track.first, let last = r.track.last, !has(first, last) else { continue }
                r.track = r.track.alongSlope()
                let map = await library.map(around: r.track)
                let zone = TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: first.time))
                let resort = await filed(r.track, as: map?.name ?? r.name, on: map)
                let day = await Task.detached { SkiDay(resort: resort, track: r.track, secondsFromGMT: zone, map: map) }.value
                try keep(day, track: r.track)
                if day.start > latest?.start ?? 0 { latest = day }
            }
            if let latest, recorder.phase == .idle { tab = .days; show(latest) }
            else if latest == nil, new.isEmpty { mountain.notice = "Everything in that file is already here." }
        } catch {
            problem = "“\(url.lastPathComponent)” has no recordings, places or routes that could be read."
        }
    }

    /// One mountain can go by two names: the one another app wrote down, and the one on the map.
    /// Days there are kept under whichever name came first, so they count and compare as one place.
    func filed(_ track: [TrackPoint], as name: String, on map: ResortMap? = nil) async -> String {
        guard !days.contains(where: { $0.resort == name }), let first = track.first(where: { $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= 50 }) else { return name }
        var here = map
        if here == nil { here = await library.map(around: track) }
        guard let here else { return name }
        var tried: Set<String> = ["Ski day"]
        for day in days where tried.insert(day.resort).inserted {
            guard let spot = store.place(of: day), Geo.distance(spot.latitude, spot.longitude, first.latitude, first.longitude) < 12_000 else { continue }
            if await library.map(near: spot)?.name == here.name { return day.resort }
        }
        return name
    }

    /// Fills in lift and trail names. Without a connection this waits until the day is next opened.
    func name(_ day: SkiDay, track: [TrackPoint]) async {
        // Only from where the lifts are, since a drive home would make it look like half a province.
        let lifts = day.legs.filter { $0.segment.kind == .lift && !$0.segment.inferred }, on = track.filter { p in lifts.contains { p.time >= $0.segment.start && p.time <= $0.segment.end } }
        guard let map = await library.map(around: on.isEmpty ? track : on) else { return }
        let resort = day.resort == Self.unnamed ? await filed(on.isEmpty ? track : on, as: map.name ?? Self.unnamed, on: map) : nil
        // This can take a while, and the day may have been changed or deleted meanwhile. So it's done to the day as it is now.
        while let now = days.first(where: { $0.id == day.id }) {
            let named = await Task.detached { var d = now; d.name(from: map, track: track); if let resort, d.resort == Self.unnamed { d.resort = resort }; return d }.value
            guard days.first(where: { $0.id == day.id }) == now else { continue }
            try? keep(named)
            return
        }
    }

    /// What a day is called until its mountain is known.
    nonisolated static let unnamed = "Ski day"

    func saveRecording(opening: Bool = true) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        let track = recorder.finish().alongSlope()
        guard let first = track.first else { recorder.forget(); showsRecorder = false; return }
        // The recorder usually knows the mountain already. If not, the day is saved without names rather than wait for a signal.
        var map = recorder.resort
        if map == nil { map = await library.known(around: track) }
        let zone = TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: first.time)), gear = Gear.chosen
        let resort = map == nil ? Self.unnamed : await filed(track, as: map?.name ?? Self.unnamed, on: map)
        let day = await Task.detached {
            var day = SkiDay(resort: resort, track: track, secondsFromGMT: zone, map: map)
            day.gear = gear
            return day
        }.value
        let beats = Pulse.shared.readings.filter { $0.time >= day.start - 60 && $0.time <= day.end + 60 }
        do {
            try keep(day, track: track)
            if !beats.isEmpty { try? HeartFile.write(beats, to: heartFile(for: day.id)) }
            recorder.forget(saved: true)
            Task { try? await Health.shared.save(day, track: track, sport: [.snowboard, .splitboard].contains(gear) ? .snowboard : .ski, beats: beats, recorded: true) }
            showsRecorder = false
            if opening { tab = .days; show(day) } else if !day.isNamed { Task { await name(day, track: track) } }
        } catch {
            problem = "The day couldn’t be saved, so the recording has been kept. Free up some space and try again."
        }
    }

    func keep(_ day: SkiDay, track: [TrackPoint]? = nil) throws {
        try store.save(day, track: track)
        days.removeAll { $0.id == day.id }
        days.append(day)
        days.sort { $0.start > $1.start }
        open?.update(day)
        publish()
    }

    func delete(_ day: SkiDay) {
        if open?.day.id == day.id { close() }
        try? store.delete(day)
        days.removeAll { $0.id == day.id }
        publish()
    }
}

/// Resort maps: the ones that come with the app, then ones fetched before, then OpenStreetMap.
actor ResortLibrary {
    private var loaded: [(box: Box, map: ResortMap)] = []
    private var triedBundle = false
    /// Kept for good rather than as a cache, so a resort opened once always works without a signal.
    private let cache = URL.applicationSupportDirectory.appending(path: "Resorts")

    struct Box {
        var south, west, north, east: Double
        func holds(_ b: Box) -> Bool { south <= b.south && north >= b.north && west <= b.west && east >= b.east }
    }

    func map(around track: [TrackPoint]) async -> ResortMap? {
        guard let box = Self.box(around: track) else { return nil }
        loadSaved()
        if let known = loaded.first(where: { $0.box.holds(box) }) { return known.map }
        return await fetch(box)
    }

    /// The same without asking the internet.
    func known(around track: [TrackPoint]) -> ResortMap? {
        guard let box = Self.box(around: track) else { return nil }
        loadSaved()
        return loaded.first { $0.box.holds(box) }?.map
    }

    private static func box(around track: [TrackPoint]) -> Box? {
        let good = track.filter { $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= 50 }
        guard let first = good.first else { return nil }
        var box = Box(south: first.latitude, west: first.longitude, north: first.latitude, east: first.longitude)
        for p in good {
            box.south = min(box.south, p.latitude); box.north = max(box.north, p.latitude)
            box.west = min(box.west, p.longitude); box.east = max(box.east, p.longitude)
        }
        // Nobody skis across half a degree in a day, so that would be a bad reading or a drive home.
        guard box.north - box.south < 0.5, box.east - box.west < 0.7 else { return nil }
        return box
    }

    /// The resort at a place, for looking around one you haven't skied.
    func map(near c: Coordinate) async -> ResortMap? {
        loadSaved()
        let spot = Box(south: c.latitude, west: c.longitude, north: c.latitude, east: c.longitude)
        if let known = loaded.first(where: { $0.box.holds(spot) }) { return known.map }
        return await fetch(Box(south: c.latitude - 0.03, west: c.longitude - 0.045, north: c.latitude + 0.03, east: c.longitude + 0.045))
    }

    /// Forgets everything that was fetched. What comes with the app is put back the next time it's needed.
    func clear() {
        for name in ["Resorts", "Terrain", "Land"] { try? FileManager.default.removeItem(at: .applicationSupportDirectory.appending(path: name)) }
        (loaded, triedBundle) = ([], false)
        MountainStore.unpack()
        loadSaved()
    }

    /// Every resort already on the phone.
    func known() -> [ResortPlace] {
        loadSaved()
        return loaded.compactMap { box, map in
            map.name.map { ResortPlace(name: $0, place: Coordinate((box.south + box.north) / 2, (box.west + box.east) / 2)) }
        }
    }

    private func loadSaved() {
        guard !triedBundle else { return }
        triedBundle = true
        let places = [Bundle.main.resourceURL?.appending(path: "Data/Resorts"), cache].compactMap { $0 }
        for file in places.flatMap({ (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }) {
            if let map = try? ResortMap(overpass: Data(contentsOf: file)), let box = Self.box(of: map) { loaded.append((box, map)) }
        }
    }

    /// Only a box a few kilometers around the resort is sent, never the track.
    private func fetch(_ b: Box) async -> ResortMap? {
        func down(_ x: Double) -> Double { (x * 50).rounded(.down) / 50 - 0.02 }
        func up(_ x: Double) -> Double { (x * 50).rounded(.up) / 50 + 0.02 }
        let wide = Box(south: down(b.south), west: down(b.west), north: up(b.north), east: up(b.east))
        guard let (map, data) = try? await ResortMap.fetch(south: wide.south, west: wide.west, north: wide.north, east: wide.east) else { return nil }
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try? data.write(to: cache.appending(path: "\(wide.south),\(wide.west).json"))
        loaded.append((wide, map))
        return map
    }

    private static func box(of map: ResortMap) -> Box? {
        let all = map.trails.flatMap(\.path) + map.lifts.flatMap(\.path)
        guard let south = all.map(\.latitude).min(), let north = all.map(\.latitude).max(),
              let west = all.map(\.longitude).min(), let east = all.map(\.longitude).max() else { return nil }
        // A little room, since people wander past the last mapped trail.
        return Box(south: south - 0.01, west: west - 0.015, north: north + 0.01, east: east + 0.015)
    }
}

#if DEBUG
/// Fails every request, the way a dead spot on the mountain does.
final class NoSignal: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}
#endif
