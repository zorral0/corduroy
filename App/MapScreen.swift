import Charts
import MapKit
import SkiCore
import SwiftUI
import UniformTypeIdentifiers

struct ResortPlace: Codable, Hashable, Identifiable, Sendable {
    var name: String
    var place: Coordinate
    var zone: String?
    var id: String { "\(name) \(place.latitude)" }

    /// Two pins on the same mountain, even when they're named differently.
    func near(_ other: ResortPlace) -> Bool { Geo.distance(place.latitude, place.longitude, other.place.latitude, other.place.longitude) < 4000 }
}

/// The resort that's open on the map, and what's being shown on it.
@MainActor @Observable final class Mountain {
    enum Pick: Hashable { case trail(String), lift(Int), spot(Int), saved(UUID) }

    private(set) var resort: ResortPlace?
    private(set) var map: ResortMap?
    private(set) var ground: Ground?
    private(set) var loading = false
    private(set) var working = false
    /// What went wrong, in words for the screen.
    private(set) var problem: String?
    /// Something that didn't work but leaves the map as it was.
    var notice: String?

    var layer = Layer.plain
    var look = UserDefaults.standard.string(forKey: "look").flatMap(Look.init) ?? .auto { didSet { UserDefaults.standard.set(look.rawValue, forKey: "look") } }
    var settings = LayerSettings()
    var showsTracks = false
    /// Colors trails and lifts by whether they're open.
    var showsStatus = UserDefaults.standard.bool(forKey: "showsWhatsOpen") { didSet { UserDefaults.standard.set(showsStatus, forKey: "showsWhatsOpen"); recolor() } }
    /// While a list of marks is being gone through, the mountain behind it isn't painted again for every tap.
    var marking = false { didSet { if !marking { recolor(); if router != nil { findTrails() } } } }
    var showsSaved = true
    var pick: Pick?
    var focus: Coordinate?
    /// Goes up each time something asks to be looked at, even if it's what was looked at before.
    private(set) var gaze = 0
    /// A whole route, trail or lift to keep in view, instead of the mountain.
    private(set) var frame: [Coordinate] = []

    /// Opens something's panel and brings all of it into view.
    func look(at pick: Pick, path: [Coordinate]) {
        self.pick = pick
        gaze += 1
        var whole = path
        if case .trail(let name) = pick { whole = map?.trails.filter { $0.name == name }.flatMap(\.path) ?? path }
        if case .lift(let id) = pick { whole = map?.lifts.first { $0.id == id }?.path ?? path }
        if whole.count > 1 { (frame, focus) = (whole, nil) } else { (frame, focus) = ([], whole.first) }
    }

    /// Back to the whole mountain, or on to one spot.
    func unframe(_ spot: Coordinate? = nil) { (frame, focus) = ([], spot); if spot != nil { gaze += 1 } }
    /// Where a finger is on a route's profile.
    var probe: Coordinate?
    /// The shape being drawn, or nil when just looking.
    var drawing: SavedItem.Shape?
    private(set) var draft = RouteDraft()
    /// The saved thing whose path is being changed, if it isn't a new one.
    private(set) var changing: UUID?
    /// The point of the line that's picked, and whether the next tap says where it goes.
    var held: Int?
    var moving = false
    /// Where the way leads once a start is tapped.
    private(set) var bound: (place: Coordinate, name: String)?
    /// Routes keep to trails and lifts instead of cutting straight across.
    var follows = UserDefaults.standard.object(forKey: "follows") as? Bool ?? true { didSet { UserDefaults.standard.set(follows, forKey: "follows") } }
    var avoidsBlack = UserDefaults.standard.bool(forKey: "avoidsBlack") { didSet { UserDefaults.standard.set(avoidsBlack, forKey: "avoidsBlack") } }
    private(set) var router: TrailRouter?
    @ObservationIgnored private var before: [RouteDraft] = []

    enum Coverage { case unasked, asking, live, none, unreachable }
    private(set) var coverage = Coverage.unasked
    private(set) var report: LiftReport?
    private(set) var status: MountainStatus?
    @ObservationIgnored private var marks: TrailMarks?

    private(set) var overlay: CGImage?
    /// The mountain from above, while that's how it's shown.
    private(set) var photo: CGImage?
    private(set) var photographing = false
    private(set) var tracks: [[Coordinate]] = []
    @ObservationIgnored private var terrain: Terrain?
    /// The land itself, for working out sun and shade.
    var shape: Terrain? { terrain }
    @ObservationIgnored let store = MountainStore()

    var zone: TimeZone { resort?.zone.flatMap(TimeZone.init(identifier:)) ?? .current }

    func open(_ next: ResortPlace, library: ResortLibrary) async {
        guard next != resort || ground == nil else { return }
        resort = next
        stopDrawing()
        (map, ground, terrain, overlay, problem, pick, focus, router, frame) = (nil, nil, nil, nil, nil, nil, nil, nil, [])
        photo = nil
        (tracks, loading) = ([], true)
        (coverage, report, status, marks, states) = (.unasked, nil, nil, nil, nil)
        defer { if resort == next { loading = false } }
        do {
            let all = try await store.load(next.place, library: library)
            guard resort == next else { return }
            (terrain, map, ground) = (all.terrain, all.map, all.ground)
            // The map's own name, since one mountain can be opened under several.
            marks = TrailMarks(resort: all.map.name ?? next.name, zone: zone)
            restate()
        } catch {
            guard resort == next else { return }
            problem = switch error {
            case MountainStore.Problem.noTrails: "OpenStreetMap has no trails mapped here yet."
            case MountainStore.Problem.noGround: "The shape of the mountain couldn’t be fetched. Check your connection and try again."
            default: "The map couldn’t be fetched. Check your connection and try again."
            }
        }
    }

    /// Opens the resort at a place, unless what's on screen already covers it.
    func show(_ next: ResortPlace, library: ResortLibrary) async {
        if ground?.holds(next.place) == true { return }
        if loading, let resort, Geo.distance(resort.place.latitude, resort.place.longitude, next.place.latitude, next.place.longitude) < 5000 { return }
        await open(next, library: library)
    }

    func retry(library: ResortLibrary) async {
        guard let again = resort else { return }
        resort = nil
        await open(again, library: library)
    }

    var terrainLayer: TerrainLayer? { layer.terrain(settings, zone: zone) }

    /// Works out the overlay, waiting a moment so dragging a slider doesn't start one for every step.
    func refresh() async {
        guard let terrain, let layer = terrainLayer else { overlay = nil; working = false; return }
        working = true
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        let image = await Task.detached { terrain.overlay(layer).image() }.value
        guard !Task.isCancelled else { return }
        overlay = image
        working = false
    }

    func loadPhoto() async {
        guard look == .photo, photo == nil, let ground else { return }
        photographing = true
        defer { photographing = false }
        let picture = await SkyPhoto.take(ground)
        guard !Task.isCancelled else { return }
        photo = picture
        if picture == nil { look = .auto; notice = "No signal for the satellite picture" }
    }

    /// Asks what's open. Only the resort's name and place are sent.
    func loadStatus() async {
        guard showsStatus, let resort, map != nil, coverage != .asking, coverage != .live || isOld else { return }
        asked = .now
        coverage = .asking
        do {
            let answer = try await ResortStatusClient().status(of: resort.name, at: resort.place)
            guard resort == self.resort else { return }
            if case .report(let found) = answer { (report, coverage) = (found.value, .live) } else { coverage = .none }
        } catch { if resort == self.resort { coverage = .unreachable } }
        restate()
    }

    @ObservationIgnored private var asked = Date.distantPast
    private var isOld: Bool { asked.timeIntervalSinceNow < -1800 }

    /// Back on screen, perhaps the next morning: yesterday's marks are over, and lifts have opened or closed since.
    func freshen() async {
        guard map != nil else { return }
        if report == nil || isOld { restate() }
        await loadStatus()
    }

    /// Marks a trail open or closed for today, or takes the mark away.
    func mark(_ trail: String, as state: OpenState?) { mark(trails: [trail], as: state) }

    func mark(trails: Set<String> = [], lifts: Set<String> = [], as state: OpenState?) {
        try? marks?.mark(trails: trails, lifts: lifts, as: state)
        restate()
        // Ways already worked out may lead down something that just closed.
        if router != nil, !marking { findTrails() }
    }

    /// Marks everything from the text of the resort's report. False when the text isn't one, or is about another mountain.
    func fill(from text: String) -> Bool {
        guard let map, let list = ReportText.read(text, resort: map.name ?? "") else { return false }
        let trails = Set(map.trails.compactMap(\.name)), lifts = Set(map.lifts.compactMap(\.name)), open = MountainStatus.named(in: list, trails: Array(trails), lifts: Array(lifts))
        guard !open.trails.isEmpty || !open.lifts.isEmpty else { return false }
        // A list of trails alone says nothing about the lifts.
        if list.trails?.isEmpty == false { mark(trails: open.trails, as: .open); mark(trails: trails.subtracting(open.trails), as: .closed) }
        if !list.lifts.isEmpty { mark(lifts: open.lifts, as: .open); mark(lifts: lifts.subtracting(open.lifts), as: .closed) }
        return true
    }

    /// The resort's own page about what's running today, or its front page.
    var reportPage: URL? {
        #if DEBUG
        if let i = CommandLine.arguments.firstIndex(of: "--report-file"), let path = CommandLine.arguments.dropFirst(i + 1).first { return URL(filePath: path) }
        #endif
        guard let site = map?.areas.first(where: { $0.name == map?.name })?.website ?? map?.areas.lazy.compactMap(\.website).first, let url = report?.link ?? URL(string: site) else { return nil }
        return url.host()?.hasSuffix("tremblant.ca") == true ? URL(string: "https://www.tremblant.ca/mountain-village/mountain-report") : url
    }

    private func restate() {
        guard let map else { return }
        let mine = marks?.current() ?? []
        status = report == nil && mine.isEmpty ? nil : MountainStatus(map: map, report: report, marks: mine)
        recolor()
    }

    /// The state of trail and lift pieces, for painting. Once anything is known, only what's open keeps its color and the rest goes gray.
    private(set) var states: [Int: OpenState]?

    private func recolor() {
        guard !marking else { return }
        guard showsStatus, let map else { states = nil; return }
        var out: [Int: OpenState] = [:]
        let rest: OpenState? = status == nil ? nil : .unknown
        for t in map.trails { out[t.id] = t.name.flatMap { status?.trails[$0]?.state } ?? rest }
        for l in map.lifts { out[l.id] = l.name.flatMap { status?.lifts[$0]?.state } ?? rest }
        states = out
    }

    @ObservationIgnored private var previews: [Layer: CGImage] = [:]
    @ObservationIgnored private var previewsFor: ResortPlace?

    /// The middle of the mountain with a layer on it, small, for picking from.
    func preview(_ layer: Layer) async -> CGImage? {
        if previewsFor != resort { (previews, previewsFor) = ([:], resort) }
        if let made = previews[layer] { return made }
        guard let terrain, let kind = layer.terrain(settings, zone: zone) else { return nil }
        let asked = resort
        let made = await Task.detached(priority: .utility) { () -> CGImage? in
            guard let whole = terrain.overlay(kind).image() else { return nil }
            let side = Double(min(whole.width, whole.height)) * 0.3
            guard let part = whole.cropping(to: CGRect(x: (Double(whole.width) - side) / 2, y: (Double(whole.height) - side) / 2, width: side, height: side)),
                  let c = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            c.interpolationQuality = .high
            c.setFillColor(CGColor(red: 0.95, green: 0.97, blue: 0.98, alpha: 1))
            c.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
            c.draw(part, in: CGRect(x: 0, y: 0, width: 256, height: 256))
            return c.makeImage()
        }.value
        if asked == resort { previews[layer] = made }
        return made
    }

    /// Every run you've made here, thinned out so years of them still draw quickly.
    func loadTracks(_ days: [SkiDay], store: DayStore) async {
        guard showsTracks, let ground else { tracks = []; return }
        let made = await Task.detached {
            days.flatMap { day -> [[Coordinate]] in
                let all = store.track(for: day)
                // Where the skiing began, not where the phone was switched on.
                let began = day.legs.first?.segment.start ?? 0
                guard let some = all.first(where: { $0.horizontalAccuracy >= 0 && $0.time >= began }), ground.holds(Coordinate(some.latitude, some.longitude)) else { return [] }
                return day.runs.map { run in
                    Geo.eased(all.filter { $0.time >= run.segment.start && $0.time <= run.segment.end && $0.horizontalAccuracy <= 50 }
                        .enumerated().filter { $0.offset % 3 == 0 }.map { Coordinate($0.element.latitude, $0.element.longitude) }, reach: 14)
                }
            }
        }.value
        if !Task.isCancelled { tracks = made }
    }

    // MARK: Drawing

    /// Starts a new shape, or picks up a saved one again.
    func draw(_ shape: SavedItem.Shape, from item: SavedItem? = nil) {
        stopDrawing()
        (pick, changing, drawing) = (nil, item?.id, shape)
        if let item { draft = RouteDraft(path: item.path); if item.path.count > 1 { (frame, focus) = (item.path, nil) } }
        findTrails()
    }

    /// The way to a place, from where you are or from wherever is tapped next.
    func way(to place: Coordinate, _ name: String, from here: Coordinate?) {
        draw(.route)
        follows = true
        bound = (place, name)
        Task {
            // Nobody has to be recording to be somewhere. Whoever taps a start in the meantime has already said it.
            let start = if let here { Optional(here) } else { await Whereabouts.now() }
            guard let start, ground?.holds(start) == true else { return }
            while router == nil, drawing == .route { try? await Task.sleep(for: .milliseconds(40)) }
            if draft.isEmpty, bound?.place == place { tapped(start, saved: []) }
        }
    }

    func stopDrawing() { (drawing, draft, changing, held, moving, bound, probe, before) = (nil, RouteDraft(), nil, nil, false, nil, nil, []) }

    /// Shows a line that isn't being drawn, such as the part a route is being cropped to.
    func preview(_ path: [Coordinate]) { draft = path.isEmpty ? RouteDraft() : RouteDraft(path: path, bend: .infinity) }

    /// Changes the line, remembering how it was.
    func change(_ how: (inout RouteDraft) -> Void) {
        before.append(draft)
        how(&draft)
        if let h = held, h >= draft.points.count { held = nil }
    }

    var canUndo: Bool { !before.isEmpty }
    func grab(_ i: Int) { (held, moving) = (held == i || drawing == nil || drawing == .place ? nil : i, false) }
    func undo() {
        guard let last = before.popLast() else { return }
        (draft, held, moving) = (last, nil, false)
    }

    /// How the next stretch finds its way. Nil when it just goes straight.
    var finder: RouteDraft.Finder? {
        guard drawing == .route, follows, let router else { return nil }
        return { [avoidsBlack] in router.way(from: $0, to: $1, avoidingBlack: avoidsBlack) }
    }
    private func snapped(_ c: Coordinate) -> Coordinate { drawing == .route && follows ? router?.snapped(c) ?? c : c }

    /// Learns the trails for finding a way on them. Ones that are closed today are left out.
    func findTrails() {
        guard var map, let ground else { return }
        let closed = Set(status?.trails.filter { $0.value.state == .closed }.keys.map { $0 } ?? []), shut = Set(status?.lifts.filter { $0.value.state == .closed }.keys.map { $0 } ?? [])
        map.trails.removeAll { $0.name.map(closed.contains) == true }
        map.lifts.removeAll { $0.name.map(shut.contains) == true }
        let resort = resort, open = map
        Task {
            let made = await Task.detached(priority: .userInitiated) { TrailRouter(map: open, height: ground.height) }.value
            if resort == self.resort { router = made }
        }
    }

    /// What's under a finger: the nearest trail, lift, or place within reach.
    /// `reach` is how many meters a fingertip covers, which is a lot more from far away.
    func tapped(_ c: Coordinate, saved: [SavedItem], reach: Double = 60) {
        if let drawing {
            if drawing == .place { change { $0 = RouteDraft(path: [c]) } }
            else if moving, let i = held { change { $0.move(i, to: snapped(c), by: finder) }; moving = false }
            else if held != nil { held = nil }
            else {
                change { $0.add(snapped(c), by: finder) }
                if let bound {
                    // A straight line over the trees isn't a way there.
                    guard let router, let way = router.way(from: c, to: bound.place, avoidingBlack: avoidsBlack, within: 600) else {
                        stopDrawing()
                        notice = "No way to \(bound.name) on what’s open"
                        return
                    }
                    change { $0.add(bound.place) { _, _ in way } }
                    self.bound = nil
                    // All of it in view, from where you are to where it ends.
                    (frame, focus) = (draft.path, nil)
                    gaze += 1
                }
            }
            return
        }
        guard let map else { return }
        func away(_ path: [Coordinate]) -> Double {
            guard path.count > 1 else { return path.first.map { Geo.distance(c.latitude, c.longitude, $0.latitude, $0.longitude) } ?? .infinity }
            return zip(path, path.dropFirst()).map { Self.distance(c, $0, $1) }.min() ?? .infinity
        }
        let reach = min(260, max(25, reach))
        var best: (Double, Pick?) = (reach, nil)
        func offer(_ d: Double, _ p: Pick) { if d < best.0 { best = (d, p) } }
        // Points are harder to hit than lines, so they get a head start.
        if showsSaved { for s in saved where !s.isHidden { offer(away(s.path) - (s.shape == .place ? reach * 0.4 : reach * 0.1), .saved(s.id)) } }
        for s in map.spots where s.kind == .peak { offer(away([s.place]) - reach * 0.4, .spot(s.id)) }
        for l in map.lifts { offer(away(l.path), .lift(l.id)) }
        for t in map.trails { if let name = t.name { offer(away(t.path), .trail(name)) } }
        pick = best.1 == pick ? nil : best.1
    }

    private static func distance(_ p: Coordinate, _ a: Coordinate, _ b: Coordinate) -> Double {
        let across = cos(p.latitude * .pi / 180)
        let ax = (a.longitude - p.longitude) * across, ay = a.latitude - p.latitude
        let vx = (b.longitude - a.longitude) * across, vy = b.latitude - a.latitude
        let long = vx * vx + vy * vy, t = long == 0 ? 0 : min(1, max(0, -(ax * vx + ay * vy) / long))
        return hypot(ax + t * vx, ay + t * vy) * Geo.metersPerDegree
    }

    var pickedPieces: Set<Int> {
        switch pick {
        case .trail(let name): Set(map?.trails.filter { $0.name == name }.map(\.id) ?? [])
        case .lift(let id): [id]
        default: []
        }
    }
}

enum SavedFile {
    private static let place = URL.documentsDirectory.appending(path: "Saved places.json")
    static func read() -> [SavedItem] { (try? JSONDecoder().decode([SavedItem].self, from: Data(contentsOf: place))) ?? [] }
    static func write(_ items: [SavedItem]) { try? JSONEncoder().encode(items).write(to: place, options: .atomic) }
}

/// Resorts opened lately, newest first.
/// Resorts kept in the guide.
enum Favorites {
    static func read() -> [ResortPlace] {
        UserDefaults.standard.data(forKey: "favorites").flatMap { try? JSONDecoder().decode([ResortPlace].self, from: $0) } ?? []
    }
    static func write(_ all: [ResortPlace]) { UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: "favorites") }
}

enum Recents {
    static func read() -> [ResortPlace] {
        UserDefaults.standard.data(forKey: "resorts").flatMap { try? JSONDecoder().decode([ResortPlace].self, from: $0) } ?? []
    }
    static func add(_ r: ResortPlace) {
        let all = [r] + read().filter { $0.name != r.name }
        UserDefaults.standard.set(try? JSONEncoder().encode(Array(all.prefix(20))), forKey: "resorts")
    }
}

// MARK: Cards

/// Details of the trail, lift or place that's picked.
struct PickPanel: View {
    @Environment(AppModel.self) private var model
    let pick: Mountain.Pick

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch pick {
            case .trail(let name): trail(name)
            case .lift(let id): if let lift = map?.lifts.first(where: { $0.id == id }) { self.lift(lift) }
            case .spot(let id): if let spot = map?.spots.first(where: { $0.id == id }) { self.spot(spot) }
            case .saved(let id): if let item = model.saved.first(where: { $0.id == id }) { SavedPanel(item: item).id(id) }
            }
        }
    }

    private var map: ResortMap? { model.mountain.map }
    private func height(_ lat: Double, _ lon: Double) -> Double? { model.mountain.ground?.height(lat, lon) }

    private func header(_ title: String, _ detail: String? = nil, difficulty: Difficulty?? = nil, symbol: String? = nil) -> some View {
        HStack(spacing: 10) {
            Button("Close", systemImage: "xmark") { model.mountain.pick = nil }.buttonStyle(RoundStyle())
            VStack(spacing: 4) {
                if difficulty != nil || symbol != nil { TrailSign(name: title, difficulty: difficulty, symbol: symbol ?? "cablecar.fill") } else { Text(title).font(.title2.weight(.heavy)) }
                if let detail, !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity)
            if case .trail(let name) = pick {
                Menu {
                    Button("Open Today", systemImage: "checkmark.circle") { model.mountain.mark(name, as: .open) }
                    Button("Closed Today", systemImage: "xmark.circle") { model.mountain.mark(name, as: .closed) }
                    if model.mountain.status?.trails[name]?.byHand == true { Button("Remove Your Mark", systemImage: "eraser") { model.mountain.mark(name, as: nil) } }
                } label: { Label("Mark This Trail", systemImage: "ellipsis") }
                    .buttonStyle(RoundStyle())
            } else { Color.clear.frame(width: 46, height: 46) }
        }
    }

    private func stat(_ line: MountainStatus.Line?) -> [Stat] {
        guard let line else { return [] }
        return [Stat(value: line.state.words, name: line.byHand ? "your mark" : "status", symbol: line.state.symbol, tint: line.state.color)]
    }

    @ViewBuilder private func trail(_ name: String) -> some View {
        let pieces = map?.trails.filter { $0.name == name } ?? [], difficulty = pieces.lazy.compactMap(\.difficulty).first
        let skied = model.days.flatMap(\.runs).filter { $0.trails.contains { $0.name == name && $0.share >= 0.1 } }.count
        let kind = [pieces.contains { $0.gladed } ? "Glades" : nil, pieces.contains { $0.lit } ? "Lit at night" : nil,
                    pieces.contains { $0.groomed == true } ? "Groomed" : nil].compactMap { $0 }
        let number = pieces.lazy.compactMap(\.number).first
        header(name, ((number.map { ["No. " + $0] } ?? []) + kind).joined(separator: ", "), difficulty: .some(difficulty))
        if let line = map?.line(of: name, height: height), let p = Profile(line, height: height) {
            StatStrip(stats: stat(model.mountain.status?.trails[name]) + [
                Stat(value: Self.facing(line), name: "facing", symbol: "location.north.fill"),
                Stat(value: Show.height(p.drop), name: "vertical", symbol: "arrow.down"),
                Stat(value: "\(Int(p.steepest.rounded()))°", name: "steepest", symbol: "angle"),
                Stat(value: "\(Int(abs(p.average).rounded()))°", name: "average", symbol: "angle"),
                Stat(value: Show.distance(p.length), name: "long", symbol: "arrow.right"),
                Stat(value: skied == 0 ? "Not yet" : skied == 1 ? "Once" : "\(skied) times", name: "skied", symbol: "checkmark"),
            ])
            ProfileChart(profile: p, color: difficulty.color)
        }
        HStack(spacing: 10) {
            if let top = map?.line(of: name, height: height).first { wayHere(top, name) }
            marks(model.mountain.status?.trails[name]) { model.mountain.mark(name, as: $0) }
        }
    }

    /// Says for today whether something is running. Tapping the same answer again takes it back.
    @ViewBuilder private func marks(_ line: MountainStatus.Line?, _ mark: @escaping (OpenState?) -> Void) -> some View {
        if model.mountain.showsStatus {
            ForEach([OpenState.open, .closed], id: \.self) { state in
                let on = line?.byHand == true && line?.state == state
                Button(state == .open ? "It’s Open" : "It’s Closed", systemImage: state.symbol) { mark(on ? nil : state) }
                    .buttonStyle(TileStyle(main: on, tint: state.color))
                    .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    /// The way the trail points down the hill, which is the way its snow faces.
    private static func facing(_ line: [Coordinate]) -> String {
        guard let a = line.first, let b = line.last else { return "" }
        let names = ["North", "Northeast", "East", "Southeast", "South", "Southwest", "West", "Northwest"]
        let turn = (Geo.bearing(a.latitude, a.longitude, b.latitude, b.longitude) + 360).truncatingRemainder(dividingBy: 360)
        return names[Int((turn / 45).rounded()) % 8]
    }

    @ViewBuilder private func lift(_ l: SkiLift) -> some View {
        let rides = l.name.map { name in model.days.flatMap(\.lifts).filter { $0.lift == name }.count } ?? 0
        let kind = switch l.kind {
        case .gondola: "Gondola"
        case .chair: "Chairlift"
        case .drag: "Drag lift"
        case .carpet: "Magic carpet"
        case .cableCar: "Cable car"
        case .other: "Lift"
        }
        header(l.name ?? kind, symbol: "cablecar.fill")
        if let p = Profile(l.path, height: height) {
            StatStrip(stats: stat(l.name.flatMap { model.mountain.status?.lifts[$0] }) + [
                Stat(value: kind, name: l.seats.map { "\($0) seats" } ?? "kind", symbol: "cablecar"),
                Stat(value: Show.height(abs(p.steps[0].height - p.steps.last!.height)), name: "climb", symbol: "arrow.up"),
                Stat(value: Show.distance(p.length), name: "long", symbol: "arrow.right"),
                Stat(value: rides == 0 ? "Not yet" : rides == 1 ? "Once" : "\(rides) times", name: "ridden", symbol: "checkmark"),
            ])
        }
        HStack(spacing: 10) {
            if let bottom = l.path.min(by: { (height($0.latitude, $0.longitude) ?? 0) < (height($1.latitude, $1.longitude) ?? 0) }) { wayHere(bottom, l.name ?? kind) }
            if let name = l.name { marks(model.mountain.status?.lifts[name]) { model.mountain.mark(lifts: [name], as: $0) } }
        }
    }

    @ViewBuilder private func spot(_ s: Spot) -> some View {
        let kind = s.kind.label
        header(s.name.isEmpty ? kind : s.name, [s.name.isEmpty ? nil : kind, (s.height ?? height(s.place.latitude, s.place.longitude)).map(Show.height)].compactMap { $0 }.joined(separator: ", "))
        wayHere(s.place, s.name.isEmpty ? kind : s.name)
    }

    /// Draws the way here from where you are, or from the next place tapped.
    private func wayHere(_ place: Coordinate, _ name: String) -> some View {
        Button("Way Here", systemImage: "arrow.triangle.turn.up.right.diamond.fill") {
            model.mountain.way(to: place, name, from: model.recorder.track.last.map { Coordinate($0.latitude, $0.longitude) })
        }
        .buttonStyle(TileStyle())
    }
}

extension OpenState {
    var words: String {
        switch self {
        case .open: "Open"
        case .hold: "On hold"
        case .scheduled: "Opens later"
        case .closed: "Closed"
        case .unknown: "Unknown"
        }
    }
    var symbol: String {
        switch self {
        case .open: "checkmark"
        case .hold, .scheduled: "clock"
        case .closed: "xmark"
        case .unknown: "questionmark"
        }
    }
    var color: Color {
        switch self {
        case .open: Color(0x17803D, 0x3CC46C)
        case .hold, .scheduled: Color(0xA85B00, 0xFFB347)
        case .closed: Color(0xC22835, 0xFF6B73)
        case .unknown: .secondary
        }
    }
}

extension Spot.Kind {
    var label: String {
        switch self {
        case .peak: "Peak"
        case .food: "Food and drink"
        case .toilets: "Toilets"
        case .patrol: "Ski patrol"
        case .parking: "Parking"
        }
    }
    var symbol: String {
        switch self {
        case .peak: "mountain.2.fill"
        case .food: "fork.knife"
        case .toilets: "toilet.fill"
        case .patrol: "cross.case.fill"
        case .parking: "parkingsign"
        }
    }
}

/// Length, drop and steepness of a line, with its shape drawn.
struct ProfileChart: View {
    let profile: Profile
    var color = Color.accentColor
    var figures = false

    var body: some View {
        let low = profile.steps.map(\.height).min() ?? 0, high = profile.steps.map(\.height).max() ?? 1
        VStack(alignment: .leading, spacing: 10) {
            Chart(profile.steps, id: \.distance) { s in
                AreaMark(x: .value("Distance", s.distance), yStart: .value("Base", low - (high - low) * 0.08), yEnd: .value("Height", s.height))
                    .foregroundStyle(.linearGradient(colors: [color.opacity(0.55), color.opacity(0.3)], startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Distance", s.distance), y: .value("Height", s.height)).foregroundStyle(color).lineStyle(StrokeStyle(lineWidth: 2))
            }
            .chartXAxis(.hidden).chartYAxis(.hidden)
            .chartYScale(domain: (low - (high - low) * 0.08)...(high + 1))
            .chartXScale(domain: 0...max(1, profile.length))
            .frame(height: 92)
            .background(Color.card)
            .clipShape(.rect(cornerRadius: 16))
            .accessibilityHidden(true)
            if figures { HStack(alignment: .top) {
                figure(Show.distance(profile.length), "long")
                figure(Show.height(profile.drop), "down")
                if profile.climb >= 10 { figure(Show.height(profile.climb), "up") }
                figure("\(Int(abs(profile.average).rounded()))°", "average")
                figure("\(Int(profile.steepest.rounded()))°", "steepest")
            } }
        }
    }

    private func figure(_ value: String, _ name: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.subheadline.weight(.semibold)).monospacedDigit()
            Text(name).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: Sheets

struct ResortsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var known: [ResortPlace] = []
    @State private var found: [ResortPlace] = []
    @State private var looking = false

    var body: some View {
        let shown = search.isEmpty ? known : found
        VStack(spacing: 14) {
            SheetHeader(title: "Resorts", detail: nil, close: { dismiss() }) { Color.clear.frame(width: 46, height: 46) }
            SearchField(prompt: "Any ski resort", text: $search)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if search.isEmpty { Text("On this iPhone").font(.headline.weight(.heavy)).padding(.leading, 4) }
                    if !shown.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(Array(shown.enumerated()), id: \.offset) { i, r in
                                if i > 0 { Divider() }
                                row(r)
                            }
                        }
                        .padding(.horizontal, 16).background(Color.card, in: .rect(cornerRadius: 22))
                    } else if !search.isEmpty {
                        if looking { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) } else { ContentUnavailableView.search(text: search) }
                    }
                    if search.isEmpty { Text("These work without a signal. Search to add any other resort to your guide.").font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4) }
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden).scrollDismissesKeyboard(.immediately)
        }
        .padding(.horizontal, 16).padding(.top, 18)
        .background(Color.page).presentationDragIndicator(.visible)
        .task {
            let recent = Recents.read(), bundled = await model.library.known()
            known = recent + bundled.filter { b in !recent.contains { Geo.distance($0.place.latitude, $0.place.longitude, b.place.latitude, b.place.longitude) < 5000 } }
        }
        .task(id: search) { await look() }
    }

    private func row(_ r: ResortPlace) -> some View {
        Button {
            if !model.favorites.contains(where: { $0.near(r) }) { model.favorites.append(r) }
            model.tab = .ski
            dismiss()
            // The page can only come up once this sheet is out of the way.
            Task { try? await Task.sleep(for: .milliseconds(450)); model.visit(r) }
        } label: {
            HStack {
                Text(r.name).font(.headline).multilineTextAlignment(.leading).foregroundStyle(Color.primary)
                Spacer()
                if model.mountain.resort == r { Image(systemName: "checkmark").fontWeight(.bold).foregroundStyle(Color.accentColor).accessibilityLabel("On the map") }
            }
            .frame(minHeight: 56).contentShape(.rect)
        }
        .buttonStyle(CardButton())
    }

    private func look() async {
        guard search.count > 1 else { found = []; return }
        looking = true
        defer { looking = false }
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = search
        request.resultTypes = .pointOfInterest
        request.pointOfInterestFilter = MKPointOfInterestFilter(including: [.skiing])
        let answer = try? await MKLocalSearch(request: request).start()
        guard !Task.isCancelled else { return }
        found = answer?.mapItems.compactMap { item in
            let c = item.placemark.coordinate
            return item.name.map { ResortPlace(name: $0, place: Coordinate(c.latitude, c.longitude), zone: item.timeZone?.identifier) }
        } ?? []
    }
}

