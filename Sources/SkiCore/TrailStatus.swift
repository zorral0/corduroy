import Foundation

// Which lifts and trails are open, for resorts that a source we're allowed to use covers. Each source's robots.txt
// and terms were read on December 22, 2026, before asking it for anything:
//
// - LiftRadar (liftradar.eu): Europe. CC BY 4.0, no key. Read three times a day, so ask at most once an hour.
// - fnugg (api.fnugg.no): Norway. Open to all if we name fnugg.no and don't build a copy of fnugg.no.
// - open-piste (open-piste.raed.dev): France. CC BY 4.0, no key. The only one that says what's groomed.
//
// Nothing we may use covers Mont Tremblant. Its own report sits behind a bot check, and its owner's terms don't
// allow showing the content anywhere else, so its trails can only be marked by hand (`TrailMark`).

// MARK: - Asking about a resort

public enum StatusAnswer: Sendable {
    case report(Fetched<LiftReport>)
    /// No source we may use lists this resort's lifts one by one. That doesn't mean it's closed.
    case notCovered
}

/// Somewhere to look a resort up by name and place.
public protocol ResortStatusSource: Sendable {
    /// Nil when it doesn't have the resort, or has it without a list of lifts.
    func report(for name: String, at place: Coordinate) async throws -> LiftReport?
}

public struct ResortStatusClient: Sendable {
    private let sources: [any ResortStatusSource]
    private let cache: FeedCache

    /// The national sources go first: they say more, and are read more often.
    public init(load: @escaping FeedLoader = Feed.load, cache: FeedCache = .standard) {
        self.init(sources: [Fnugg(load: load), OpenPiste(load: load, cache: cache), LiftRadar(load: load, cache: cache)],
                  cache: cache)
    }

    public init(sources: [any ResortStatusSource], cache: FeedCache) {
        self.sources = sources
        self.cache = cache
    }

    /// `place` is the resort's, never the skier's. Throws when a source might have the resort but can't be reached.
    public func status(of name: String, at place: Coordinate, now: Date = Date()) async throws -> StatusAnswer {
        let key = "status-1_" + TrailName.letters(name).filter(\.isASCII)
            + "_" + Feed.rounded(place.latitude) + "_" + Feed.rounded(place.longitude)
        do {
            // LiftRadar asks not to be read more than once an hour. After three hours without signal it's too old to show.
            return .report(try await cache.value(key, maxAge: 3600, keepFor: 3 * 3600, now: now) {
                var problem: FeedError?
                for source in sources {
                    do {
                        if let report = try await source.report(for: name, at: place) { return report }
                    } catch let error as FeedError { problem = problem ?? error }
                }
                throw problem ?? .noSource
            })
        } catch FeedError.noSource {
            return .notCovered
        }
    }
}

/// A box on the map, to skip sources that can't have the resort.
private struct Area {
    var south, north, west, east: Double

    func contains(_ place: Coordinate) -> Bool {
        (south...north).contains(place.latitude) && (west...east).contains(place.longitude)
    }
}

private enum ResortName {
    /// Picks the resort meant. The same name counts within 20 km, a longer or shorter one within 10, and any within 2.
    static func pick<R>(_ name: String, at place: Coordinate, from all: [R], names: (R) -> [String], place spot: (R) -> Coordinate) -> R? {
        let wanted = TrailName.letters(name)
        func away(_ other: Coordinate) -> Double {
            Geo.distance(place.latitude, place.longitude, other.latitude, other.longitude)
        }
        let near = all.map { (resort: $0, away: away(spot($0))) }.sorted { $0.away < $1.away }
        func first(within limit: Double, where fits: (String) -> Bool) -> R? {
            near.first { $0.away <= limit && names($0.resort).contains { fits(TrailName.letters($0)) } }?.resort
        }
        return first(within: 20_000) { $0 == wanted }
            ?? first(within: 10_000) { min($0.count, wanted.count) >= 4 && ($0.contains(wanted) || wanted.contains($0)) }
            ?? first(within: 2_000) { _ in true }
    }
}

private func date(_ text: String?) -> Date? {
    // Fractions of a second come with anything from three to six digits, so they're cut off.
    text.flatMap { ISO8601DateFormatter().date(from: $0.replacing(#/\.\d+/#, with: "")) }
}

// MARK: - LiftRadar

struct LiftRadar: ResortStatusSource {
    var load: FeedLoader
    var cache: FeedCache
    private let server = URL(string: "https://liftradar.eu")!

    init(load: @escaping FeedLoader, cache: FeedCache) {
        self.load = load
        self.cache = cache
    }

    private struct Index: Codable {
        struct Resort: Codable {
            struct Place: Codable { var lat, lon: Double }
            var id, country, name: String
            var aliases: [String]?
            var location: Place?
        }
        var resorts: [Resort]
    }

    private struct Resort: Decodable {
        var name, status: String
        var website: String?
        /// The address of the list of lifts. Missing when the resort has none.
        var details: String?
    }

    private struct Details: Decodable {
        struct Item: Decodable { var name, status: String }
        var fetched_at, updated_at, source: String?
        var lifts, slopes: [Item]?
    }

    func report(for name: String, at place: Coordinate) async throws -> LiftReport? {
        guard Area(south: 35, north: 71.5, west: -10, east: 32).contains(place) else { return nil }
        // The list of resorts hardly changes, and it's the one big file.
        let index = try await cache.value("liftradar-1", maxAge: 86_400, keepFor: 30 * 86_400, now: Date()) {
            try Feed.decode(Index.self, from: try await Feed.get(server.appending(path: "json/index.json"), with: load))
        }.value
        guard let found = ResortName.pick(name, at: place, from: index.resorts.filter({ $0.location != nil }),
                                          names: { [$0.name] + ($0.aliases ?? []) },
                                          place: { Coordinate($0.location!.lat, $0.location!.lon) }) else { return nil }
        let resort = try Feed.decode(Resort.self, from: try await Feed.get(
            server.appending(path: "json/\(found.country)/\(found.id).json"), with: load))
        // "no_report" means the numbers are left over from an earlier day.
        guard resort.status != "no_report", let address = resort.details else { return nil }
        let details = try Feed.decode(Details.self, from: try await Feed.get(server.appending(path: address), with: load))
        guard let lifts = details.lifts else { return nil }

        func items(_ list: [Details.Item]) -> [LiftReport.Item] {
            // A closed resort's list often still has last season's lights on.
            list.map { .init(name: $0.name, state: resort.status == "closed" ? .closed : state($0.status)) }
        }
        let from = details.source.flatMap { URL(string: $0)?.host() }.map { ", from \($0)" } ?? ""
        return LiftReport(resort: resort.name, lifts: items(lifts), trails: details.slopes.map(items),
                          checked: date(details.fetched_at), reported: date(details.updated_at),
                          link: resort.website.flatMap(URL.init(string:)), credit: "LiftRadar (liftradar.eu), CC BY 4.0" + from)
    }

    /// "preparation" isn't explained anywhere. It isn't open, so it shows as closed.
    private func state(_ word: String) -> OpenState { word == "preparation" ? .closed : OpenState(word: word) }
}

// MARK: - fnugg

struct Fnugg: ResortStatusSource {
    var load: FeedLoader

    private struct Answer: Decodable {
        struct Hits: Decodable { var hits: [Hit] }
        struct Hit: Decodable { var _source: Resort }
        struct Resort: Decodable {
            struct Place: Decodable { var lat, lon: Double }
            struct List: Decodable { var list: [Item]? }
            /// "1" is open and "0" is closed: they add up to the open and closed counts fnugg gives.
            struct Item: Decodable { var name: String; var status: String? }
            var name: String
            var location: Place
            var lifts, slopes: List?
            var last_updated, site_path: String?
            var resort_open: Bool?
        }
        var hits: Hits
    }

    func report(for name: String, at place: Coordinate) async throws -> LiftReport? {
        guard Area(south: 57.8, north: 71.3, west: 4.4, east: 31.2).contains(place) else { return nil }
        var address = URLComponents(string: "https://api.fnugg.no/geodata/getnearest")!
        address.queryItems = [
            .init(name: "lat", value: Feed.rounded(place.latitude)), .init(name: "lon", value: Feed.rounded(place.longitude)),
            .init(name: "distance", value: "20"),
            .init(name: "sourceFields", value: "name,location,lifts,slopes,last_updated,site_path,resort_open"),
        ]
        let answer = try Feed.decode(Answer.self, from: try await Feed.get(address.url!, with: load))
        guard let resort = ResortName.pick(name, at: place, from: answer.hits.hits.map(\._source), names: { [$0.name] },
                                           place: { Coordinate($0.location.lat, $0.location.lon) }),
              let lifts = resort.lifts?.list, !lifts.isEmpty else { return nil }

        func items(_ list: [Answer.Resort.Item]) -> [LiftReport.Item] {
            list.map { item in
                let state: OpenState = switch item.status { case "1": .open; case "0": .closed; default: .unknown }
                return .init(name: item.name, state: resort.resort_open == false ? .closed : state)
            }
        }
        return LiftReport(resort: resort.name, lifts: items(lifts), trails: resort.slopes?.list.map(items),
                          // Every resort gets the same time to the second or so: it's fnugg's own update, not the resort's.
                          checked: date(resort.last_updated), link: URL(string: "https://fnugg.no" + (resort.site_path ?? "")), credit: "Information from fnugg.no")
    }
}

// MARK: - open-piste

struct OpenPiste: ResortStatusSource {
    var load: FeedLoader
    var cache: FeedCache
    private let server = URL(string: "https://open-piste.raed.dev/resorts")!

    init(load: @escaping FeedLoader, cache: FeedCache) {
        self.load = load
        self.cache = cache
    }

    private struct Resort: Codable { var slug, name, region: String }

    private struct Detail: Decodable {
        struct Item: Decodable { var name, status: String; var grooming, activity_type: String? }
        var lifts, pistes: [Item]
        var lifts_updated_at: String?
    }

    /// It gives a region for each resort but no coordinates.
    private static let regions = [
        "alpes": Area(south: 43.9, north: 46.6, west: 5.2, east: 7.9),
        "pyrenees": Area(south: 42.2, north: 43.3, west: -1.6, east: 2.7),
        "massif-central": Area(south: 44.2, north: 46, west: 2.4, east: 4.4),
        "jura": Area(south: 46, north: 47.4, west: 5.5, east: 7.1),
        "vosges": Area(south: 47.7, north: 48.8, west: 6.6, east: 7.5),
        "andorra": Area(south: 42.4, north: 42.7, west: 1.4, east: 1.8),
    ]

    func report(for name: String, at place: Coordinate) async throws -> LiftReport? {
        guard Self.regions.values.contains(where: { $0.contains(place) }) else { return nil }
        let resorts = try await cache.value("open-piste-1", maxAge: 86_400, keepFor: 30 * 86_400, now: Date()) {
            try Feed.decode([Resort].self, from: try await Feed.get(server, with: load))
        }.value
        guard let found = resorts.first(where: {
            TrailName.letters($0.name) == TrailName.letters(name) && Self.regions[$0.region]?.contains(place) == true
        }) else { return nil }
        let detail = try Feed.decode(Detail.self, from: try await Feed.get(server.appending(path: found.slug), with: load))
        guard !detail.lifts.isEmpty else { return nil }

        // The same list has sledding, snowshoe and cross-country trails.
        let skied: Set = ["downhill", "snowpark", "boardercross"]
        return LiftReport(
            resort: found.name, lifts: detail.lifts.map { .init(name: $0.name, state: state($0.status)) },
            trails: detail.pistes.filter { $0.activity_type.map(skied.contains) ?? true }
                .map { .init(name: $0.name, state: state($0.status), groomed: groomed($0.grooming)) },
            checked: date(detail.lifts_updated_at), link: URL(string: "https://open-piste.raed.dev"),
            credit: "open-piste (open-piste.raed.dev), CC BY 4.0, original data from Lumiplan resort bulletins")
    }

    private func state(_ word: String) -> OpenState {
        switch word {
        case "on_hold": .hold
        case "delayed": .scheduled
        case "out_of_period": .closed
        default: OpenState(word: word)
        }
    }

    private func groomed(_ word: String?) -> Bool? {
        switch word {
        case "groomed", "groomed_morning", "groomed_evening": true
        case "not_groomed": false
        // Half groomed, groomed two days ago, or only planned: neither answer would be right.
        default: nil
        }
    }
}

// MARK: - Matching names to the map

/// A lift or trail name taken apart, so the resort's spelling can be compared with OpenStreetMap's.
struct TrailName {
    /// Everything but accents, capitals, spaces and punctuation.
    var exact: String
    /// The number in front, as in "9a Olperer 2" or "T1 Liekspressen".
    var number: String?
    /// The words that tell trails apart, with and without the number in front.
    var words, wordsAfterNumber: String

    static func folded(_ name: String) -> String {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en"))
            .replacing("ø", with: "o").replacing("æ", with: "ae").replacing("ß", with: "ss")
    }

    static func letters(_ name: String) -> String { folded(name).filter { $0.isLetter || $0.isNumber } }

    private static let same = [
        "haut": "upper", "haute": "upper", "ober": "upper", "obere": "upper", "oberer": "upper",
        "bas": "lower", "basse": "lower", "unter": "lower", "untere": "lower", "unterer": "lower",
        "bd": "boulevard", "st": "saint", "ste": "sainte", "telecabine": "gondola", "gondelbahn": "gondola",
    ]
    private static let small: Set = ["le", "la", "les", "l", "the", "de", "du", "des", "d", "der", "die", "das", "il", "lo"]
    private static let liftWords: Set = [
        "express", "gondola", "telesiege", "teleski", "telepherique", "funitel", "chair", "chairlift", "lift", "quad",
        "ts", "tsd", "tsf", "tk", "tc", "eub", "rulleband", "tapis", "magique", "magic", "carpet",
    ]

    init(_ name: String, isLift: Bool = false) {
        exact = Self.letters(name)
        var text = Self.folded(name)
        // "8er Sommerberg" and "10 EUB Gefrorene Wand" start with the number of seats, not the lift's number.
        if isLift { text = text.replacing(#/^\d{1,2} ?(er|eub|sb|kb)\b ?|^\d{1,2}er/#, with: "") }
        var rest = text
        if let front = text.prefixMatch(of: #/([a-z]{0,2}\d{1,3}[a-z]?)(?:[ .:\-–]+|$)/#) {
            number = String(front.1)
            rest = String(text[front.range.upperBound...])
        }
        words = Self.words(text, isLift: isLift)
        wordsAfterNumber = number == nil ? words : Self.words(rest, isLift: isLift)
    }

    private static func words(_ text: String, isLift: Bool) -> String {
        var all = text.split { !$0.isLetter && !$0.isNumber }.map { same[String($0)] ?? String($0) }.filter { !small.contains($0) }
        if let last = all.last, all.count > 1, let digit = ["i": "1", "ii": "2", "iii": "3"][last] { all[all.count - 1] = digit }
        // "Lower Ryan" and "Ryan Bas" are the same trail.
        let half = all.filter { $0 == "upper" || $0 == "lower" }
        all = all.filter { $0 != "upper" && $0 != "lower" } + half
        if isLift {
            let own = all.filter { !liftWords.contains($0) }
            // "Télécabine Express" is nothing but lift words, so it keeps them, in any order.
            all = own.isEmpty ? all.sorted() : own
        }
        return all.joined(separator: " ")
    }
}

/// What to draw on each named trail and lift of a map.
///
/// A trail that may be closed must never show as open because of a loose match. So when a map name could be several
/// lines of the report and they disagree, or the report only has the upper half, the map name gets no state.
public struct MountainStatus: Sendable {
    public struct Line: Hashable, Sendable {
        public var state: OpenState
        public var groomed: Bool?
        /// When it was checked, or marked by hand.
        public var when: Date?
        public var byHand = false
    }

    public private(set) var trails: [String: Line]
    public private(set) var lifts: [String: Line]
    /// Lines of the report that no trail or lift on the map got its state from.
    public private(set) var trailsNotOnMap: [String]
    public private(set) var liftsNotOnMap: [String]

    /// Marks that have run out should be left out: `TrailMarks.current` does that.
    public init(map: ResortMap, report: LiftReport?, marks: [TrailMark] = []) {
        self.init(trails: map.trails.compactMap(\.name), lifts: map.lifts.compactMap(\.name), report: report, marks: marks)
    }

    init(trails trailNames: [String], lifts liftNames: [String], report: LiftReport?, marks: [TrailMark] = []) {
        (trails, trailsNotOnMap) = Self.match(trailNames, with: report?.trails ?? [], isLift: false, checked: report?.checked)
        (lifts, liftsNotOnMap) = Self.match(liftNames, with: report?.lifts ?? [], isLift: true, checked: report?.checked)
        // Someone who stood in front of the rope knows better than a page read this morning.
        for mark in marks {
            let line = Line(state: mark.state, when: mark.marked, byHand: true)
            if mark.isLift == true { lifts[mark.trail] = line } else { trails[mark.trail] = line }
        }
    }

    private static func match(_ names: [String], with items: [LiftReport.Item], isLift: Bool, checked: Date?) -> ([String: Line], [String]) {
        let report = items.map { TrailName($0.name, isLift: isLift) }
        let map = Set(names).map { (name: $0, parts: TrailName($0, isLift: isLift)) }
        // "9 Olperer" is trail 9, but "2 Combes" is a name. A number counts as one only when most of the list has them.
        let reportIsNumbered = report.filter { $0.number != nil }.count * 2 > report.count
        let mapIsNumbered = map.filter { $0.parts.number != nil }.count * 2 > map.count

        let all = report.indices
        let byExact = Dictionary(grouping: all) { report[$0].exact }
        let byWords = Dictionary(grouping: all) { reportIsNumbered ? report[$0].wordsAfterNumber : report[$0].words }
        let byNumber = reportIsNumbered ? Dictionary(grouping: all.filter { report[$0].number != nil }) { report[$0].number! } : [:]

        var found: [String: Line] = [:]
        var used = Set<Int>()
        for (name, parts) in map {
            let words = mapIsNumbered ? parts.wordsAfterNumber : parts.words
            var lines = byExact[parts.exact] ?? []
            if lines.isEmpty, !words.isEmpty {
                lines = (byWords[words] ?? []).filter {
                    !(mapIsNumbered && reportIsNumbered) || parts.number == nil || report[$0].number == nil || parts.number == report[$0].number
                }
            }
            // Some maps call a trail only "13".
            if lines.isEmpty, parts.wordsAfterNumber.isEmpty, let number = parts.number { lines = byNumber[number] ?? [] }
            guard let first = lines.first, lines.allSatisfy({ items[$0].state == items[first].state }) else { continue }
            let groomed = items[first].groomed
            found[name] = Line(state: items[first].state,
                               groomed: lines.allSatisfy { items[$0].groomed == groomed } ? groomed : nil, when: checked)
            used.formUnion(lines)
        }
        return (found, all.filter { !used.contains($0) }.map { items[$0].name })
    }
}

// MARK: - Marking trails by hand

/// A trail or lift someone marked open or closed themselves. It holds until the end of that day at the resort.
public struct TrailMark: Codable, Hashable, Identifiable, Sendable {
    /// The name on the map.
    public var trail: String
    public var state: OpenState
    public var marked: Date
    /// Only set for lifts, which can share a name with a trail.
    public var isLift: Bool?
    public var id: String { (isLift == true ? "lift " : "") + trail }

    public init(trail: String, state: OpenState, marked: Date, isLift: Bool = false) {
        self.isLift = isLift ? true : nil
        self.trail = trail
        self.state = state
        self.marked = marked
    }

    /// `zone` is the resort's. A mark from the future means the clock was changed, and doesn't count.
    public func holds(at now: Date, in zone: TimeZone) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return marked <= now && calendar.isDate(marked, inSameDayAs: now)
    }
}

/// One resort's marks, kept in a file on this phone and sent nowhere.
public struct TrailMarks: Sendable {
    private let file: URL
    private let zone: TimeZone
    private var marks: [TrailMark]

    /// In Application Support, since iOS may empty the caches folder.
    public static var standardFolder: URL { URL.applicationSupportDirectory.appending(path: "Trail marks", directoryHint: .isDirectory) }

    public init(resort: String, zone: TimeZone, folder: URL = TrailMarks.standardFolder) {
        file = folder.appending(path: TrailName.letters(resort) + ".json")
        self.zone = zone
        marks = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([TrailMark].self, from: $0) } ?? []
    }

    /// Today's marks.
    public func current(at now: Date = Date()) -> [TrailMark] { marks.filter { $0.holds(at: now, in: zone) } }

    /// Marks a trail, or takes its mark away when `state` is nil. Yesterday's marks are dropped from the file.
    public mutating func mark(_ trail: String, as state: OpenState?, now: Date = Date()) throws { try mark(trails: [trail], as: state, now: now) }

    /// Marks many at once, in one go.
    public mutating func mark(trails: Set<String> = [], lifts: Set<String> = [], as state: OpenState?, now: Date = Date()) throws {
        var kept = current(at: now).filter { !($0.isLift == true ? lifts : trails).contains($0.trail) }
        if let state {
            kept += trails.sorted().map { TrailMark(trail: $0, state: state, marked: now) } + lifts.sorted().map { TrailMark(trail: $0, state: state, marked: now, isLift: true) }
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(kept).write(to: file, options: .atomic)
        marks = kept
    }
}
