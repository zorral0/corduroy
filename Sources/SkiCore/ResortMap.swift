import Foundation

public struct Coordinate: Codable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(_ latitude: Double, _ longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

public enum Difficulty: String, Codable, CaseIterable, Sendable {
    case novice, easy, intermediate, advanced, expert, freeride
}

/// A marked run. One run on the mountain is often several of these, split where it forks.
public struct Trail: Codable, Hashable, Identifiable, Sendable {
    public var id: Int
    public var name: String?
    public var difficulty: Difficulty?
    public var path: [Coordinate]
    /// Wide bowls are drawn as an outline rather than a line.
    public var isArea: Bool
    public var gladed: Bool
    public var lit: Bool
    public var groomed: Bool?
    /// The number on the signs, which is how Europe and Japan mostly tell trails apart.
    public var number: String?
    /// Its name in another language, for searching by either.
    public var otherName: String?
}

/// The colors and shapes a country puts on its trail signs. The same trail is a red in Austria and a blue in Utah.
public enum Signs: String, Codable, CaseIterable, Sendable {
    case northAmerica, europe, japan

    public enum Color: String, Codable, CaseIterable, Sendable { case green, blue, red, black, yellow, unrated }
    /// Only North America's signs differ by shape. Elsewhere a plain disc carries the trail's number.
    public enum Shape: String, Codable, CaseIterable, Sendable { case circle, square, diamond, doubleDiamond, disc }

    public init(at place: Coordinate) {
        let lat = place.latitude, lon = place.longitude
        if lat > 14, lon > -170, lon < -50 { self = .northAmerica }
        else if lat < -10, lon > 110 { self = .northAmerica } // Australia and New Zealand
        else if lat > 30, lat < 46, lon > 130.9, lon < 146.5 { self = .japan }
        else if lat > 18, lat < 54, lon > 80, lon <= 130.9 { self = .northAmerica } // China and Korea
        else { self = .europe }
    }

    public func color(for difficulty: Difficulty?) -> Color {
        switch (difficulty, self) {
        case (nil, _): .unrated
        case (.novice, _): .green
        case (.easy, .europe): .blue
        case (.easy, _): .green
        case (.intermediate, .northAmerica): .blue
        case (.intermediate, _): .red
        case (.advanced, _), (.expert, _): .black
        case (.freeride, .northAmerica): .black
        case (.freeride, _): .yellow
        }
    }

    public func shape(for difficulty: Difficulty?) -> Shape {
        guard self == .northAmerica else { return .disc }
        return switch difficulty {
        case .novice, .easy, nil: .circle
        case .intermediate: .square
        case .advanced: .diamond
        case .expert, .freeride: .doubleDiamond
        }
    }
}

public struct SkiLift: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case gondola, chair, drag, carpet, cableCar, other }

    public var id: Int
    public var name: String?
    public var kind: Kind
    public var path: [Coordinate]
    /// People per chair or cabin.
    public var seats: Int?
}

/// Somewhere worth finding on the mountain.
public struct Spot: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case peak, food, toilets, patrol, parking }

    public var id: Int
    public var name: String
    public var kind: Kind
    public var place: Coordinate
    /// Meters above sea level, where the map says.
    public var height: Double?
}

/// Land with a resort's name on it. A map can take in several, since resorts sit side by side.
public struct SkiArea: Codable, Hashable, Sendable {
    public var name: String
    /// The trails inside it.
    public var trails: Set<Int>
    public var outlines: [[Coordinate]]
    /// The resort's own page.
    public var website: String?
}

/// A resort's runs and lifts, from OpenStreetMap. Wherever it's shown, credit "© OpenStreetMap contributors".
public struct ResortMap: Codable, Sendable {
    /// The resort's own name, when OpenStreetMap has one: whichever named area holds the most trails.
    public var name: String?
    public var trails: [Trail]
    public var lifts: [SkiLift]
    public var spots: [Spot]
    /// Every named resort here, the one with the most trails first.
    public var areas: [SkiArea] = []
    /// How this country colors its signs.
    public var signs = Signs.northAmerica

    public init(name: String? = nil, trails: [Trail], lifts: [SkiLift], spots: [Spot] = []) {
        self.spots = spots
        if let first = trails.first?.path.first ?? lifts.first?.path.first { signs = Signs(at: first) }
        self.name = name
        self.trails = trails
        self.lifts = lifts
    }

    /// What to ask an Overpass server for, to get everything in a box.
    public static func query(south: Double, west: Double, north: Double, east: Double) -> String {
        let box = [south, west, north, east].map { String(format: "%.5f", $0) }.joined(separator: ",")
        return "[out:json][timeout:60];("
            + "way[\"piste:type\"=\"downhill\"](\(box));"
            + "way[\"aerialway\"][\"aerialway\"!~\"pylon|station|goods|zip_line\"](\(box));"
            + "way[\"railway\"=\"funicular\"](\(box));"
            + "node[\"natural\"=\"peak\"][\"name\"](\(box));"
            + "nwr[\"amenity\"~\"^(restaurant|cafe|fast_food|bar|toilets|parking)$\"](\(box));"
            + "nwr[\"emergency\"~\"^(ski_patrol|first_aid)$\"](\(box));"
            + ");out tags geom;"
            + "(relation[\"piste:type\"=\"downhill\"](\(box));nwr[\"landuse\"=\"winter_sports\"](\(box)););out body geom;"
            + "relation[\"site\"=\"piste\"](\(box));out body;"
    }

    /// Asks OpenStreetMap for everything in a box. Only the box is sent.
    public static func fetch(south: Double, west: Double, north: Double, east: Double) async throws -> (map: ResortMap, data: Data) {
        var request = URLRequest(url: URL(string: "https://overpass-api.de/api/interpreter")!, timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("Corduroy/0.1", forHTTPHeaderField: "User-Agent")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        // Everything but plain letters and digits is escaped. URLComponents leaves ";" and "$" alone, and
        // the server then reads the question as several broken ones.
        let question = query(south: south, west: west, north: north, east: east)
        request.httpBody = Data(("data=" + question.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!).utf8)
        let (data, answer) = try await URLSession.shared.data(for: request)
        guard (answer as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return (try ResortMap(overpass: data), data)
    }

    /// Reads an Overpass answer.
    public init(overpass data: Data) throws {
        try self.init(overpass: data, language: Locale.preferredLanguages.first ?? "en")
    }

    /// - Parameter language: the reader's own, such as "en" or "fr-CA". Trails keep the name on their signs, but a name
    ///   in letters the reader may not know gives way to the English one where the map has it.
    public init(overpass data: Data, language: String) throws {
        let elements = try JSONDecoder().decode(Answer.self, from: data).elements
        trails = []
        lifts = []
        spots = []
        var seen = Set<String>(), byID: [Int: Int] = [:]
        for e in elements {
            guard let tags = e.tags, !Self.isGone(tags), seen.insert("\(e.type ?? "way")\(e.id)").inserted else { continue }
            if tags["landuse"] == "winter_sports" || tags["site"] == "piste" { continue }
            if let kind = Self.spot(tags) {
                if let place = e.middle {
                    spots.append(Spot(id: e.id, name: Self.names(tags, language).name ?? "", kind: kind, place: place,
                                      height: tags["ele"].flatMap(Self.number)))
                }
                continue
            }
            guard e.type != "relation" else { continue }
            let path = Self.tidy(e.geometry)
            guard path.count > 1, Self.length(path) > 5 else { continue }
            if let kind = tags["aerialway"] ?? (tags["railway"] == "funicular" ? "funicular" : nil) {
                lifts.append(SkiLift(id: e.id, name: Self.names(tags, language).name, kind: Self.kind(kind), path: path,
                                     seats: tags["aerialway:occupancy"].flatMap(Int.init)))
            } else if tags["piste:type"]?.contains("downhill") == true {
                byID[e.id] = trails.count
                trails.append(Self.trail(e.id, tags, path, language))
            }
        }
        for e in elements where e.type == "relation" && e.tags?["piste:type"] == "downhill" && e.tags?["site"] == nil {
            guard let tags = e.tags, let members = e.members, !Self.isGone(tags) else { continue }
            if tags["type"] == "multipolygon" {
                // Ways and relations are numbered separately, so these get numbers no way can have.
                for (i, m) in members.enumerated() where m.role != "inner" {
                    let ring = Self.tidy(m.geometry)
                    guard ring.count > 3, ring.first == ring.last else { continue }
                    var area = Self.trail(-(e.id * 100 + i), tags, ring, language)
                    area.isArea = true
                    trails.append(area)
                }
                continue
            }
            // A route ties the pieces of one trail together, and often only it carries the name. Some people also
            // use one for a whole side of a mountain, which shows in the pieces having names of their own.
            let own = Set(members.compactMap { byID[$0.ref] }.compactMap { trails[$0].name })
            let about = Self.trail(e.id, tags, [], language)
            guard own.count <= 1, about.name != nil || about.difficulty != nil else { continue }
            for m in members where m.type == "way" {
                if let i = byID[m.ref] {
                    if trails[i].name == nil { (trails[i].name, trails[i].otherName) = (own.first ?? about.name, about.otherName) }
                    if trails[i].difficulty == nil { trails[i].difficulty = about.difficulty }
                } else {
                    let path = Self.tidy(m.geometry)
                    guard path.count > 1 else { continue }
                    byID[m.ref] = trails.count
                    trails.append(Self.trail(m.ref, tags, path, language))
                }
            }
        }
        dropStrays()
        if let first = trails.first?.path.first ?? lifts.first?.path.first { signs = Signs(at: first) }
        areas = Self.areas(elements, trails, language)
        name = areas.first?.name
    }

    private struct Answer: Decodable {
        struct Place: Decodable { var lat, lon: Double }
        struct Member: Decodable { var type: String; var ref: Int; var role: String?; var geometry: [Place?]? }
        struct Element: Decodable {
            struct Bounds: Decodable { var minlat, minlon, maxlat, maxlon: Double }
            var type: String?
            var id: Int
            var tags: [String: String]?
            var lat, lon: Double?
            var geometry: [Place?]?
            var bounds: Bounds?
            var members: [Member]?

            var middle: Coordinate? {
                if let lat, let lon { return Coordinate(lat, lon) }
                let outline = (geometry ?? []).compactMap { $0 }
                if !outline.isEmpty {
                    return Coordinate(outline.map(\.lat).reduce(0, +) / Double(outline.count), outline.map(\.lon).reduce(0, +) / Double(outline.count))
                }
                return bounds.map { Coordinate(($0.minlat + $0.maxlat) / 2, ($0.minlon + $0.maxlon) / 2) }
            }
        }
        var elements: [Element]
    }

    // MARK: Reading one thing

    private static func trail(_ id: Int, _ tags: [String: String], _ path: [Coordinate], _ language: String) -> Trail {
        let closed = path.first == path.last && path.count > 3
        let (name, other) = names(tags, language)
        // Ratings like "advanced;expert" cover a trail with more than one way down. The harder one is the safer sign.
        let levels = (tags["piste:difficulty"] ?? "").split(whereSeparator: { ";,/".contains($0) })
            .compactMap { difficulty($0.trimmingCharacters(in: .whitespaces)) }
        return Trail(id: id, name: name, difficulty: levels.max { rank($0) < rank($1) }, path: path,
                     isArea: tags["area"] == "yes" || (closed && tags["area"] != "no"), gladed: tags["gladed"] == "yes",
                     lit: tags["piste:lit"] == "yes" || tags["lit"] == "yes",
                     groomed: tags["piste:grooming"].map { $0 != "backcountry" && $0 != "no" },
                     number: tags["piste:ref"] ?? tags["ref"], otherName: other)
    }

    private static func rank(_ d: Difficulty) -> Int { Difficulty.allCases.firstIndex(of: d)! }

    private static let goneWords: Set<String> = ["abandoned", "disused", "razed", "demolished", "proposed", "construction", "removed"]
    /// Languages written in other letters, whose readers don't need the English name.
    private static let otherLetters: Set<String> = ["ja", "zh", "ko", "ru", "uk", "bg", "el", "ka", "hy", "sr", "mk", "kk", "fa", "ar"]

    /// Closed for good, not built yet, or gone from the hill but not from the map.
    private static func isGone(_ tags: [String: String]) -> Bool {
        for (key, value) in tags {
            if goneWords.contains(key), value != "no" { return true }
            if key == "piste:status" || key == "aerialway", goneWords.contains(value) { return true }
        }
        return false
    }

    static func names(_ tags: [String: String], _ language: String) -> (name: String?, other: String?) {
        func tidy(_ s: String?) -> String? {
            let s = s?.trimmingCharacters(in: .whitespaces)
            return s?.isEmpty == false ? s : nil
        }
        guard let local = tidy(tags["piste:name"]) ?? tidy(tags["name"]) else { return (tidy(tags["name:en"]), nil) }
        let english = tidy(tags["name:en"]) ?? tidy(tags["int_name"]) ?? tidy(tags["name:ja_rm"]) ?? tidy(tags["name:ja-Latn"])
        guard let english, english != local else { return (local, nil) }
        let foreign = local.unicodeScalars.contains { $0.properties.isAlphabetic && $0.value > 0x24F }
        let readsIt = otherLetters.contains(String(language.prefix(2)))
        return foreign && !readsIt ? (english, local) : (local, english)
    }

    /// Without repeated points, and without stretches that have no place.
    private static func tidy(_ geometry: [Answer.Place?]?) -> [Coordinate] {
        var path: [Coordinate] = []
        for case let p? in geometry ?? [] where path.last != Coordinate(p.lat, p.lon) { path.append(Coordinate(p.lat, p.lon)) }
        return path
    }

    private static func length(_ path: [Coordinate]) -> Double {
        zip(path, path.dropFirst()).reduce(0) { $0 + Geo.distance($1.0.latitude, $1.0.longitude, $1.1.latitude, $1.1.longitude) }
    }

    private static func number(_ s: String) -> Double? {
        Double(s.prefix { $0.isNumber || $0 == "." || $0 == "-" })
    }

    // MARK: Making sense of the whole

    /// Lifts that serve no trail: town gondolas, zoo chairlifts, and freight ropeways someone tagged as a lift.
    private mutating func dropStrays() {
        guard !trails.isEmpty else { return }
        let near = Nearby(trails.map(\.path), cell: 400)
        lifts.removeAll { lift in !lift.path.contains { near.anything(by: $0) } }
    }

    private static func areas(_ elements: [Answer.Element], _ trails: [Trail], _ language: String) -> [SkiArea] {
        var found: [String: SkiArea] = [:], sites = Set<String>()
        for e in elements {
            guard let tags = e.tags, tags["landuse"] == "winter_sports" || tags["site"] == "piste",
                  // Cross-country networks are often mapped the same way, and they aren't the resort.
                  tags["piste:type"] != "nordic", !isGone(tags), let name = names(tags, language).name else { continue }
            var area = found[name] ?? SkiArea(name: name, trails: [], outlines: [])
            area.website = area.website ?? tags["website"] ?? tags["contact:website"]
            if tags["site"] == "piste" {
                sites.insert(name)
                let members = Set((e.members ?? []).filter { $0.type == "way" }.map(\.ref))
                area.trails.formUnion(trails.map(\.id).filter(members.contains))
            }
            let rings = tags["landuse"] != "winter_sports" ? []
                : e.members.map { $0.filter { $0.role != "inner" }.map { tidy($0.geometry) } } ?? [tidy(e.geometry)]
            for ring in join(rings) where ring.count > 3 {
                area.outlines.append(ring)
                for t in trails where !area.trails.contains(t.id) {
                    let inside = t.path.filter { contains(ring, $0) }.count
                    if inside * 2 > t.path.count { area.trails.insert(t.id) }
                }
            }
            found[name] = area
        }
        // With no trails to go by, a site is still the resort itself and land is only the ground it's on.
        return found.values.sorted {
            if $0.trails.count != $1.trails.count { return $0.trails.count > $1.trails.count }
            if sites.contains($0.name) != sites.contains($1.name) { return sites.contains($0.name) }
            return $0.name < $1.name
        }
    }

    /// Large outlines come in several stretches that have to be laid end to end.
    private static func join(_ pieces: [[Coordinate]]) -> [[Coordinate]] {
        var left = pieces.filter { $0.count > 1 }, rings: [[Coordinate]] = []
        while var ring = left.popLast() {
            while ring.first != ring.last, let i = left.firstIndex(where: { $0.first == ring.last || $0.last == ring.last }) {
                let next = left.remove(at: i)
                ring += next.first == ring.last ? Array(next.dropFirst()) : Array(next.reversed().dropFirst())
            }
            rings.append(ring)
        }
        return rings
    }

    static func contains(_ ring: [Coordinate], _ p: Coordinate) -> Bool {
        var inside = false, j = ring.count - 1
        for i in ring.indices {
            let a = ring[i], b = ring[j]
            if (a.latitude > p.latitude) != (b.latitude > p.latitude),
               p.longitude < (b.longitude - a.longitude) * (p.latitude - a.latitude) / (b.latitude - a.latitude) + a.longitude { inside.toggle() }
            j = i
        }
        return inside
    }

    /// Only the resort at a place, with everything you can reach from it on skis and lifts. Neighbors you'd have to
    /// drive to are left out. The whole map comes back when it's all one resort.
    public func resort(at place: Coordinate) -> ResortMap {
        let lines = trails.map(\.path) + lifts.map(\.path)
        guard !lines.isEmpty else { return self }
        // Two lines within about 60 m belong together.
        let group = Nearby(lines, cell: 60).groups(of: lines.count)

        func away(_ path: [Coordinate]) -> Double { path.map { Geo.distance($0.latitude, $0.longitude, place.latitude, place.longitude) }.min() ?? .infinity }
        // The land a place is on decides, and failing that the nearest line. A pin is often on the village.
        // Areas nest, a resort inside a valley's worth of them, so the smallest one wins.
        let land = areas.last { a in !a.trails.isEmpty && a.outlines.contains { Self.contains($0, place) } }
        var keep = Set<Int>()
        if let land { for (i, t) in trails.enumerated() where land.trails.contains(t.id) { keep.insert(group[i]) } }
        else { keep.insert(group[lines.indices.min { away(lines[$0]) < away(lines[$1]) }!]) }
        // Whichever name fits what's been found most closely, and then any separate corner of that resort too.
        func fit(_ a: SkiArea) -> Double {
            let reached = Set(trails.indices.filter { keep.contains(group[$0]) }.map { trails[$0].id })
            return Double(a.trails.intersection(reached).count) / Double(max(1, a.trails.union(reached).count))
        }
        let best = land ?? areas.map { ($0, fit($0)) }.filter { $0.1 > 0 }.max { $0.1 < $1.1 }?.0
        if let best { for (i, t) in trails.enumerated() where best.trails.contains(t.id) { keep.insert(group[i]) } }
        var map = self
        map.name = best?.name ?? (areas.isEmpty ? name : nil)
        map.trails = trails.indices.filter { keep.contains(group[$0]) }.map { trails[$0] }
        map.lifts = lifts.indices.filter { keep.contains(group[$0 + trails.count]) }.map { lifts[$0] }
        guard map.trails.count < trails.count || map.lifts.count < lifts.count else { return map }
        let ids = Set(map.trails.map(\.id)), ground = Nearby(map.trails.map(\.path) + map.lifts.map(\.path), cell: 700)
        map.areas = areas.filter { !$0.trails.isDisjoint(with: ids) }
        map.spots = spots.filter { ground.anything(by: $0.place) }
        return map
    }

    /// The same map with every trail running from its top to its bottom. Most are drawn that way already.
    public func facingDownhill(height: (Double, Double) -> Double?) -> ResortMap {
        var map = self
        for (i, t) in trails.enumerated() where !t.isArea {
            guard let a = t.path.first, let b = t.path.last, let top = height(a.latitude, a.longitude), let bottom = height(b.latitude, b.longitude) else { continue }
            // Traverses can rise a little, so only a real climb counts as backward.
            if bottom - top > 8 { map.trails[i].path.reverse() }
        }
        return map
    }

    static func spot(_ tags: [String: String]) -> Spot.Kind? {
        if tags["natural"] == "peak" { return .peak }
        if tags["emergency"] == "ski_patrol" || tags["emergency"] == "first_aid" { return .patrol }
        switch tags["amenity"] {
        case "restaurant", "cafe", "fast_food", "bar": return .food
        case "toilets": return .toilets
        case "parking": return .parking
        default: return nil
        }
    }

    static func difficulty(_ tag: String) -> Difficulty? {
        tag == "extreme" ? .expert : Difficulty(rawValue: tag)
    }

    static func kind(_ tag: String) -> SkiLift.Kind {
        switch tag {
        case "gondola", "mixed_lift": return .gondola
        case "chair_lift": return .chair
        case "drag_lift", "t-bar", "j-bar", "platter", "rope_tow": return .drag
        case "magic_carpet": return .carpet
        case "cable_car": return .cableCar
        default: return .other
        }
    }
}

/// Works out which lift was ridden and which trails were skied.
public struct TrailMatcher: Sendable {
    public struct Skied: Codable, Hashable, Sendable {
        public var name: String
        public var difficulty: Difficulty?
        /// Share of the run spent on this trail, 0...1.
        public var share: Double
    }

    /// Farther than this from any mapped line and it's off the map: trees, or a run nobody has drawn.
    static let nearest = 40.0
    /// How much closer another trail has to be, summed over readings, before it's worth switching to.
    static let switching = 6.0

    private struct Line: Sendable { var name: String?; var difficulty: Difficulty?; var path: [Coordinate]; var box: Box }
    private struct Box: Sendable {
        var south, west, north, east: Double
        init(_ path: [Coordinate], margin: Double) {
            let lat = path.map(\.latitude), lon = path.map(\.longitude)
            let up = margin / Geo.metersPerDegree, across = up / max(0.1, cos(lat[0] * .pi / 180))
            south = lat.min()! - up; north = lat.max()! + up
            west = lon.min()! - across; east = lon.max()! + across
        }
        func holds(_ p: TrackPoint) -> Bool {
            p.latitude >= south && p.latitude <= north && p.longitude >= west && p.longitude <= east
        }
    }

    private let trails: [Line]
    private let lifts: [(lift: SkiLift, box: Box)]

    public init(_ map: ResortMap) {
        trails = map.trails.map {
            Line(name: $0.name, difficulty: $0.difficulty, path: $0.path, box: Box($0.path, margin: Self.nearest))
        }
        lifts = map.lifts.map { ($0, Box($0.path, margin: Self.nearest)) }
    }

    /// The lift whose line the ride follows, if most of the ride was on it.
    public func lift(for segment: Segment, in track: [TrackPoint]) -> SkiLift? {
        let ride = points(segment, track, every: 10)
        guard ride.count > 2 else { return nil }
        let scored = lifts.map { item in
            (item.lift, ride.filter { item.box.holds($0) && Self.distance($0, item.lift.path) < Self.nearest }.count)
        }
        guard let best = scored.max(by: { $0.1 < $1.1 }), Double(best.1) > Double(ride.count) * 0.6 else { return nil }
        return best.0
    }

    /// The trails skied, in the order they were reached.
    public func trails(for segment: Segment, in track: [TrackPoint]) -> [Skied] {
        let ride = points(segment, track, every: 4)
        guard !ride.isEmpty else { return [] }

        // The cheapest way to explain the whole run: stay near the lines, and don't hop between them.
        // The extra last choice means "not on any trail".
        let off = trails.count
        var cost = [Double](repeating: 0, count: off + 1)
        var cameFrom: [[Int]] = []
        for p in ride {
            let cheapest = cost.indices.min { cost[$0] < cost[$1] }!
            var next = cost, from = Array(cost.indices)
            for i in cost.indices {
                let away = i == off ? Self.nearest
                    : trails[i].box.holds(p) ? Self.distance(p, trails[i].path) : .infinity
                // Pieces of the same named trail join up for free.
                let joined = i != off && cheapest != off && trails[i].name != nil && trails[i].name == trails[cheapest].name
                let hop = cost[cheapest] + (joined ? 0.5 : Self.switching)
                if hop < cost[i] { next[i] = hop; from[i] = cheapest }
                next[i] += min(away, Self.nearest * 3) / 10
            }
            cost = next
            cameFrom.append(from)
        }
        var at = cost.indices.min { cost[$0] < cost[$1] }!
        var path: [Int] = []
        for from in cameFrom.reversed() {
            path.append(at)
            at = from[at]
        }

        var order: [String] = [], count: [String: Int] = [:], level: [String: Difficulty] = [:]
        for i in path.reversed() where i != off {
            guard let name = trails[i].name else { continue }
            if count[name] == nil { order.append(name) }
            count[name, default: 0] += 1
            if let d = trails[i].difficulty { level[name] = d }
        }
        return order.map { Skied(name: $0, difficulty: level[$0], share: Double(count[$0]!) / Double(ride.count)) }
            .filter { $0.share >= 0.04 }
    }

    /// Readings from a segment, thinned to one every few seconds.
    private func points(_ s: Segment, _ track: [TrackPoint], every seconds: Double) -> [TrackPoint] {
        guard !s.inferred else { return [] }
        var last = -Double.infinity
        return track.filter { p in
            guard p.time >= s.start, p.time <= s.end, p.horizontalAccuracy >= 0, p.horizontalAccuracy <= 50,
                  p.time - last >= seconds else { return false }
            last = p.time
            return true
        }
    }

    /// Meters from a reading to the closest part of a line.
    static func distance(_ p: TrackPoint, _ path: [Coordinate]) -> Double {
        let across = Geo.metersPerDegree * cos(p.latitude * .pi / 180)
        var best = Double.infinity
        for (a, b) in zip(path, path.dropFirst()) {
            let ax = (a.longitude - p.longitude) * across, ay = (a.latitude - p.latitude) * Geo.metersPerDegree
            let vx = (b.longitude - a.longitude) * across, vy = (b.latitude - a.latitude) * Geo.metersPerDegree
            let length = vx * vx + vy * vy
            let t = length == 0 ? 0 : min(1, max(0, -(ax * vx + ay * vy) / length))
            let dx = ax + t * vx, dy = ay + t * vy
            best = min(best, dx * dx + dy * dy)
        }
        return best.squareRoot()
    }
}

/// Finds which lines come close to each other, by dropping points along them into squares.
private struct Nearby {
    private struct Square: Hashable { var x, y: Int }

    private var squares: [Square: [Int]] = [:]
    private let cell, across: Double

    init(_ lines: [[Coordinate]], cell: Double) {
        self.cell = cell
        across = Geo.metersPerDegree * cos((lines.first { !$0.isEmpty }?[0].latitude ?? 0) * .pi / 180)
        for (i, line) in lines.enumerated() {
            for (a, b) in zip(line, line.dropFirst()) {
                let steps = max(1, Int(Geo.distance(a.latitude, a.longitude, b.latitude, b.longitude) / cell * 2))
                for s in 0...steps {
                    let f = Double(s) / Double(steps)
                    let at = square(Coordinate(a.latitude + (b.latitude - a.latitude) * f, a.longitude + (b.longitude - a.longitude) * f))
                    if squares[at]?.last != i { squares[at, default: []].append(i) }
                }
            }
        }
    }

    private func square(_ c: Coordinate) -> Square {
        Square(x: Int((c.longitude * across / cell).rounded(.down)), y: Int((c.latitude * Geo.metersPerDegree / cell).rounded(.down)))
    }

    /// Whether any line passes within about one square of a place.
    func anything(by c: Coordinate) -> Bool {
        let s = square(c)
        return (-1...1).contains { dx in (-1...1).contains { dy in squares[Square(x: s.x + dx, y: s.y + dy)] != nil } }
    }

    /// A number for each line, the same for all lines joined up by sharing a square or sitting in touching ones.
    func groups(of count: Int) -> [Int] {
        var parent = Array(0..<count)
        for (s, here) in squares {
            for other in here.dropFirst() { Self.join(here[0], other, &parent) }
            for step in [Square(x: 1, y: 0), Square(x: 0, y: 1), Square(x: 1, y: 1), Square(x: 1, y: -1)] {
                if let next = squares[Square(x: s.x + step.x, y: s.y + step.y)]?.first { Self.join(here[0], next, &parent) }
            }
        }
        return (0..<count).map { Self.root($0, parent) }
    }

    private static func root(_ i: Int, _ parent: [Int]) -> Int {
        var i = i
        while parent[i] != i { i = parent[i] }
        return i
    }
    private static func join(_ a: Int, _ b: Int, _ parent: inout [Int]) {
        let x = root(a, parent), y = root(b, parent)
        // The lower number wins, which keeps the chains short.
        if x != y { parent[max(x, y)] = min(x, y) }
    }
}
