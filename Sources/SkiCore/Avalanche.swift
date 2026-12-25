import Foundation

/// The five-step danger scale used in North America and Europe. No rating is a missing rating, never "low".
public enum AvalancheRating: Int, Codable, CaseIterable, Comparable, Sendable {
    case low = 1, moderate, considerable, high, extreme

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    /// Reads both feeds' words. "Early season", "no rating" and "no snow" all come back nil.
    init?(word: String) {
        switch word {
        case "low": self = .low
        case "moderate": self = .moderate
        case "considerable": self = .considerable
        case "high": self = .high
        case "extreme", "very_high": self = .extreme
        default: return nil
        }
    }
}

/// The danger in one part of the mountain.
public struct AvalancheBand: Codable, Hashable, Sendable {
    /// Such as "Alpine", "Above 2000 m" or, where a center gives one figure for the lot, "Whole zone".
    public var name: String
    /// Nil when the center gave no rating here.
    public var rating: AvalancheRating?
    /// The center's own words, such as "3 - Considerable" or "Early Season".
    public var stated: String
}

/// The danger for one day of a forecast.
public struct AvalancheDay: Codable, Hashable, Sendable {
    /// Such as "2026-12-23" in the zone's own time. Nil when it covers the forecast's whole life.
    public var day: String?
    /// Highest ground first, where the center splits it by height.
    public var bands: [AvalancheBand]

    public var highest: AvalancheRating? { bands.compactMap(\.rating).max() }
}

/// One kind of avalanche to watch for.
public struct AvalancheProblem: Codable, Hashable, Sendable {
    public var name: String
    /// Slopes facing these ways: "N", "NE" and so on.
    public var aspects: [String]
    /// Such as "Alpine" or "Above 2000 m".
    public var elevations: [String]
    public var likelihood: String?
    /// On the 1 to 5 scale of avalanche size.
    public var smallest: Double?
    public var largest: Double?
    public var detail: String?
}

/// An area one avalanche center forecasts for.
public struct AvalancheZone: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// Who issued it. Every source asks for this to be shown.
    public var center: String
    public var centerLink: URL?
    /// The center's own page for this forecast. The ratings here are a summary, so always offer it.
    public var link: URL?
    /// Each polygon is an outer ring followed by any holes.
    public var polygons: [[[Coordinate]]]
    public var issued: Date?
    public var expires: Date?
    public var timeZone: String?
    public var days: [AvalancheDay]
    public var problems: [AvalancheProblem]
    public var advice: String?
    /// Set when the center has a warning or watch out.
    public var warning: String?

    public func isExpired(at now: Date = Date()) -> Bool { expires.map { now >= $0 } ?? false }

    /// The part of the forecast that counts right now, or nil if it's out of date.
    /// A forecast with no expiry can't be shown to be current, so it isn't.
    public func today(at now: Date = Date()) -> AvalancheDay? {
        guard let expires, now < expires else { return nil }
        let zone = timeZone.flatMap(TimeZone.init(identifier:)) ?? .gmt
        let date = now.formatted(Date.ISO8601FormatStyle(timeZone: zone).year().month().day())
        guard let last = days.last(where: { ($0.day ?? date) <= date }) else {
            // Issued the evening before: the first day is the one it's about.
            return days.first
        }
        // Some forecasts stay valid for weeks after the last day they rate. That's not a rating for today.
        return (last.day ?? date) == date ? last : nil
    }

    /// The highest danger anywhere in the zone, as Slopes shows it. Nil when unrated or out of date.
    public func rating(at now: Date = Date()) -> AvalancheRating? { today(at: now)?.highest }

    public func contains(_ place: Coordinate) -> Bool {
        polygons.contains { rings in
            // Crossing a hole's edge flips the answer back to outside.
            rings.reduce(false) { inside, ring in Self.surrounds(ring, place) ? !inside : inside }
        }
    }

    private static func surrounds(_ ring: [Coordinate], _ place: Coordinate) -> Bool {
        var inside = false
        var previous = ring.last
        for corner in ring {
            if let a = previous, (a.latitude > place.latitude) != (corner.latitude > place.latitude) {
                let share = (place.latitude - a.latitude) / (corner.latitude - a.latitude)
                if place.longitude < a.longitude + share * (corner.longitude - a.longitude) { inside.toggle() }
            }
            previous = corner
        }
        return inside
    }
}

/// Where avalanche forecasts come from.
public enum AvalancheFeed: Hashable, Sendable {
    /// avalanche.org, for the US centers. Its public feed has one danger figure a zone, without heights or problems.
    case unitedStates
    /// Avalanche Canada, which also carries Avalanche Québec, Kananaskis and Parks Canada.
    case canada
    /// One warning service in the shared European format, such as "CH" or "AT-07".
    case europe(String)

    /// To show next to the ratings, along with each zone's own center.
    public var credit: String {
        switch self {
        case .unitedStates: "Avalanche.org"
        case .canada: "Avalanche Canada"
        case .europe: "European Avalanche Warning Services"
        }
    }

    public var creditLink: URL {
        switch self {
        case .unitedStates: URL(string: "https://avalanche.org")!
        case .canada: URL(string: "https://avalanche.ca")!
        case .europe: URL(string: "https://www.avalanches.org")!
        }
    }

    /// The feeds whose area could take in a place. Only a zone's outline says whether it really does.
    public static func covering(_ place: Coordinate) -> [AvalancheFeed] {
        boxes.filter { _, box in
            box.west <= place.longitude && place.longitude <= box.east
                && box.south <= place.latitude && place.latitude <= box.north
        }.map(\.feed)
    }

    typealias Box = (west: Double, south: Double, east: Double, north: Double)

    /// Europe's come from the services' own outline list (regions.avalanches.org, public domain), for those that
    /// published on December 23, 2026.
    static let boxes: [(feed: AvalancheFeed, box: Box)] = [
        (.unitedStates, (-180, 31, -66, 72)), (.canada, (-141.1, 41, -52, 84)),
        (.europe("AD"), (1.4214, 42.4364, 1.7817, 42.656)),
        (.europe("AT-02"), (12.6561, 46.3723, 15.0655, 47.1305)),
        (.europe("AT-03"), (14.47, 47.4223, 16.3724, 48.1689)),
        (.europe("AT-04"), (13.4367, 47.4627, 14.7722, 48.0272)),
        (.europe("AT-05"), (12.0766, 46.9439, 13.9959, 47.8263)),
        (.europe("AT-06"), (13.5642, 46.6444, 16.1713, 47.8277)),
        (.europe("AT-07"), (10.0979, 46.6514, 12.9634, 47.7432)),
        (.europe("AT-08"), (9.5308, 46.8409, 10.2371, 47.5963)),
        (.europe("CH"), (5.9561, 45.8184, 10.4916, 47.8074)),
        (.europe("DE-BY"), (9.9656, 47.2702, 13.0982, 47.8283)),
        (.europe("ES-AR"), (-0.8586, 42.458, 0.7665, 42.9259)),
        (.europe("ES-CT-L"), (0.6397, 42.5895, 1.0375, 42.8614)),
        (.europe("ES-CT"), (0.7147, 42.1158, 2.4077, 42.7863)),
        (.europe("FI"), (20.5522, 66.1281, 29.4823, 69.153)),
        (.europe("FR"), (-1.3085, 41.7002, 9.2816, 46.4044)),
        (.europe("GB"), (-6.2266, 56.3872, -2.8003, 57.7074)),
        (.europe("IT-21"), (6.6266, 44.0596, 8.6978, 46.4641)),
        (.europe("IT-23"), (6.8012, 45.467, 7.9398, 45.9876)),
        (.europe("IT-25-SO-LI"), (10.0401, 46.4197, 10.2176, 46.6272)),
        (.europe("IT-25"), (8.5933, 44.6799, 10.8274, 46.6347)),
        (.europe("IT-32-BZ"), (10.3847, 46.2187, 12.4799, 47.0924)),
        (.europe("IT-32-TN"), (10.4519, 45.6733, 11.9622, 46.5319)),
        (.europe("IT-34"), (10.6441, 45.5269, 12.731, 46.6807)),
        (.europe("IT-36"), (12.3218, 45.9785, 13.7169, 46.6472)),
        (.europe("IT-57"), (12.1855, 42.6872, 13.5915, 43.8652)),
        (.europe("NO"), (5.2753, 58.5133, 28.5293, 78.3564)),
        (.europe("PL-12"), (19.759, 49.1791, 20.1265, 49.2955)),
        (.europe("PL"), (15.4609, 49.0021, 22.89, 50.8175)),
        (.europe("RO"), (22.3236, 45.1141, 26.1021, 47.6445)),
        (.europe("SE"), (11.9749, 62.5266, 19.7817, 68.5819)),
        (.europe("SI"), (13.3755, 45.4216, 16.0774, 46.6598)),
        (.europe("SK"), (18.5863, 48.789, 20.3844, 49.298)),
        (.europe("UA"), (22.7356, 47.7237, 25.3891, 49.1411)),
    ]
}

/// Avalanche danger, straight from the centers' public feeds. A place is looked up on the phone, so it's never sent.
public struct AvalancheClient: Sendable {
    private let cache: FeedCache
    private let load: FeedLoader

    public init(cache: FeedCache = .standard, load: @escaping FeedLoader = Feed.load) {
        self.cache = cache
        self.load = load
    }

    /// The zone a place is in. Nil means every feed that could cover it was checked and no center does, which isn't
    /// the same as safe. Throws when a feed couldn't be checked and the others had nothing.
    public func zone(at place: Coordinate, now: Date = Date()) async throws -> Fetched<AvalancheZone>? {
        var found: [Fetched<AvalancheZone>] = []
        var failure: FeedError?
        for feed in AvalancheFeed.covering(place) {
            do {
                let zones = try await zones(from: feed, now: now)
                found += zones.value.filter { $0.contains(place) }
                    .map { Fetched(value: $0, fetched: zones.fetched, problem: zones.problem) }
            } catch let error as FeedError {
                failure = error
            }
        }
        // Zones can overlap near a border. Take the more serious one.
        if let worst = found.max(by: {
            ($0.value.rating(at: now)?.rawValue ?? 0) < ($1.value.rating(at: now)?.rawValue ?? 0)
        }) { return worst }
        if let failure { throw failure }
        return nil
    }

    /// Every zone in a feed, to draw on a map. Saved copies are used for up to `maxAge` seconds, and for two days
    /// without signal. Each zone still goes out of date on its own.
    public func zones(
        from feed: AvalancheFeed, maxAge: TimeInterval = 1800, now: Date = Date()
    ) async throws -> Fetched<[AvalancheZone]> {
        let key = switch feed {
        case .unitedStates: "us"
        case .canada: "ca"
        case .europe(let service): "eu-" + service
        }
        return try await cache.value("avalanche-1_" + key, maxAge: maxAge, keepFor: 2 * 86_400, now: now) {
            switch feed {
            case .unitedStates:
                return try Self.american(await get("https://api.avalanche.org/v2/public/products/map-layer"))
            case .canada:
                async let areas = get("https://api.avalanche.ca/forecasts/en/areas")
                async let products = get("https://api.avalanche.ca/forecasts/en/products")
                return try await Self.canadian(products: products, areas: areas)
            case .europe(let service):
                return try await european(service, now: now)
            }
        }
    }

    private func get(_ address: String) async throws -> Data {
        guard let url = URL(string: address) else { throw FeedError.unreadable("bad address \(address)") }
        return try await Feed.get(url, with: load)
    }

    // MARK: United States

    private struct Shapes<Properties: Decodable>: Decodable {
        struct Feature: Decodable {
            var id: Name?
            var properties: Properties
            var geometry: Outline
        }
        var features: [Feature]
    }

    /// Ids are numbers in one feed and text in another.
    private struct Name: Decodable {
        var text: String
        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            text = try (try? value.decode(String.self)) ?? String(value.decode(Int.self))
        }
    }

    private struct Outline: Decodable {
        var polygons: [[[Coordinate]]]

        enum Key: CodingKey { case type, coordinates }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: Key.self)
            let raw: [[[[Double]]]] = switch try values.decode(String.self, forKey: .type) {
            case "Polygon": [try values.decode([[[Double]]].self, forKey: .coordinates)]
            default: try values.decode([[[[Double]]]].self, forKey: .coordinates)
            }
            polygons = raw.map { $0.map { $0.compactMap { $0.count >= 2 ? Coordinate($0[1], $0[0]) : nil } } }
        }
    }

    private struct American: Decodable {
        struct Warning: Decodable { var product: String? }
        var name: String
        var center: String
        var center_link: String?
        var link: String?
        var timezone: String?
        var travel_advice: String?
        var danger: String
        var danger_level: Int
        var start_date: String?
        var end_date: String?
        var warning: Warning?
    }

    static func american(_ data: Data) throws -> [AvalancheZone] {
        try Feed.decode(Shapes<American>.self, from: data).features.map { zone in
            let facts = zone.properties
            let band = AvalancheBand(name: "Whole zone", rating: AvalancheRating(rawValue: facts.danger_level),
                                     stated: facts.danger.prefix(1).uppercased() + facts.danger.dropFirst())
            return AvalancheZone(
                id: "us-" + (zone.id?.text ?? facts.name), name: facts.name, center: facts.center,
                centerLink: facts.center_link.flatMap(URL.init(string:)), link: facts.link.flatMap(URL.init(string:)),
                polygons: zone.geometry.polygons,
                issued: facts.start_date.flatMap(date), expires: facts.end_date.flatMap(date),
                timeZone: facts.timezone, days: [AvalancheDay(day: nil, bands: [band])], problems: [],
                advice: facts.travel_advice.flatMap(plain), warning: facts.warning?.product.flatMap(plain))
        }
    }

    // MARK: Canada

    private struct Term: Decodable {
        var value: String
        var display: String
    }

    private struct Canadian: Decodable {
        struct Area: Decodable { var id: String }
        struct Owner: Decodable { var display: String; var url: String? }
        struct Band: Decodable { var display: String; var rating: Term }
        struct Day: Decodable { var date: Term; var ratings: [String: Band] }
        struct Size: Decodable { var min: String?; var max: String? }
        struct Details: Decodable {
            var elevations: [Term]?
            var aspects: [Term]?
            var likelihood: Term?
            var expectedSize: Size?
        }
        struct Problem: Decodable { var type: Term; var comment: String?; var data: Details? }
        struct Report: Decodable {
            var title: String
            var dateIssued: String?
            var validUntil: String?
            var timezone: String?
            var dangerRatings: [Day]
            var problems: [Problem]
        }
        var id: String
        var url: String?
        var area: Area
        var report: Report
        var owner: Owner
    }

    private struct Empty: Decodable {}

    static func canadian(products: Data, areas: Data) throws -> [AvalancheZone] {
        let shapes = try Feed.decode(Shapes<Empty>.self, from: areas).features
        let outlines = Dictionary(shapes.map { ($0.id?.text ?? "", $0.geometry.polygons) }, uniquingKeysWith: +)
        return try Feed.decode([Canadian].self, from: products).map { product in
            let report = product.report
            let zone = report.timezone.flatMap(TimeZone.init(identifier:)) ?? .gmt
            let local = Date.ISO8601FormatStyle(timeZone: zone).year().month().day()
            return AvalancheZone(
                id: "ca-" + product.area.id, name: report.title, center: product.owner.display,
                centerLink: product.owner.url.flatMap(URL.init(string:)), link: product.url.flatMap(URL.init(string:)),
                polygons: outlines[product.area.id] ?? [],
                issued: report.dateIssued.flatMap(date), expires: report.validUntil.flatMap(date),
                timeZone: report.timezone,
                days: report.dangerRatings.compactMap { day in
                    guard let when = date(day.date.value) else { return nil }
                    return AvalancheDay(day: when.formatted(local), bands: ["alp", "tln", "btl"].compactMap { key in
                        day.ratings[key].map {
                            AvalancheBand(name: $0.display, rating: AvalancheRating(word: $0.rating.value),
                                          stated: $0.rating.display)
                        }
                    })
                },
                problems: report.problems.map { problem in
                    AvalancheProblem(
                        name: problem.type.display, aspects: problem.data?.aspects?.map { $0.value.uppercased() } ?? [],
                        elevations: problem.data?.elevations?.map(\.display) ?? [],
                        likelihood: problem.data?.likelihood?.display,
                        smallest: problem.data?.expectedSize?.min.flatMap(Double.init),
                        largest: problem.data?.expectedSize?.max.flatMap(Double.init),
                        detail: problem.comment.flatMap(plain))
                })
        }
    }

    // MARK: Europe

    private func european(_ service: String, now: Date) async throws -> [AvalancheZone] {
        // A file covers the evening before its date through that afternoon, so late in the day the next one counts.
        let format = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()
        let dates = Set([now, now + 8 * 3600].map { $0.formatted(format) }).sorted()
        var files: [Data] = []
        for date in dates {
            do {
                files.append(try await get("https://static.avalanche.report/eaws_bulletins/\(date)/\(date)-\(service).json"))
            } catch FeedError.notPublished { continue }
        }
        guard !files.isEmpty else { throw FeedError.notPublished }
        let shapes = try await get("https://regions.avalanches.org/micro-regions/\(service)_micro-regions.geojson.json")
        return try Self.european(bulletins: files, outlines: shapes, now: now)
    }

    private struct European: Decodable {
        struct Region: Decodable { var regionID: String; var name: String? }
        struct Span: Decodable { var startTime: String?; var endTime: String? }
        struct Height: Decodable {
            var lowerBound: String?
            var upperBound: String?

            var name: String {
                func words(_ bound: String) -> String { Int(bound) == nil ? bound : bound + " m" }
                return switch (lowerBound, upperBound) {
                case (let low?, let high?): "\(words(low)) to \(words(high))"
                case (let low?, nil): "Above \(words(low))"
                case (nil, let high?): "Below \(words(high))"
                case (nil, nil): "All heights"
                }
            }
        }
        struct Rating: Decodable { var mainValue: String; var elevation: Height?; var validTimePeriod: String? }
        struct Problem: Decodable {
            var problemType: String
            var aspects: [String]?
            var elevation: Height?
            var avalancheSize: Double?
            var comment: String?
        }
        struct Source: Decodable {
            struct Provider: Decodable { var name: String?; var website: String? }
            var provider: Provider?
        }
        struct Bulletin: Decodable {
            var regions: [Region]?
            var publicationTime: String?
            var validTime: Span?
            var dangerRatings: [Rating]?
            var avalancheProblems: [Problem]?
            var source: Source?
        }
        var bulletins: [Bulletin]
    }

    private struct EuropeanShape: Decodable { var id: String; var end_date: String? }

    static func european(bulletins files: [Data], outlines: Data, now: Date) throws -> [AvalancheZone] {
        // Outlines that have been replaced stay in the file, with an end date.
        let shapes = try Feed.decode(Shapes<EuropeanShape>.self, from: outlines).features
            .filter { $0.properties.end_date == nil }
        let polygons = Dictionary(shapes.map { ($0.properties.id, $0.geometry.polygons) }, uniquingKeysWith: +)

        var newest: [String: AvalancheZone] = [:]
        for bulletin in try files.flatMap({ try Feed.decode(European.self, from: $0).bulletins }) {
            let begins = bulletin.validTime?.startTime.flatMap(date)
            // Tomorrow's bulletin can be out before it applies.
            if let begins, begins > now { continue }
            let provider = bulletin.source?.provider
            let website = provider?.website.flatMap(URL.init(string:))
            // Highest ground first: a rating with only an upper limit is the low ground.
            let ratings = (bulletin.dangerRatings ?? []).sorted {
                $0.elevation?.lowerBound != nil && $1.elevation?.lowerBound == nil
            }
            let bands = ratings.map { rating in
                let when = switch rating.validTimePeriod {
                case "earlier": ", earlier"
                case "later": ", later"
                default: ""
                }
                return AvalancheBand(name: (rating.elevation?.name ?? "All heights") + when,
                                     rating: AvalancheRating(word: rating.mainValue), stated: words(rating.mainValue))
            }
            let problems = (bulletin.avalancheProblems ?? []).map {
                AvalancheProblem(name: words($0.problemType), aspects: $0.aspects ?? [],
                                 elevations: $0.elevation.map { [$0.name] } ?? [], likelihood: nil,
                                 smallest: nil, largest: $0.avalancheSize, detail: $0.comment.flatMap(plain))
            }
            for region in bulletin.regions ?? [] {
                // Services share bulletins with neighbors. Those zones belong to the neighbor's own file.
                guard let outline = polygons[region.regionID] else { continue }
                let zone = AvalancheZone(
                    id: "eu-" + region.regionID, name: region.name ?? region.regionID,
                    center: provider?.name ?? "European Avalanche Warning Services",
                    centerLink: website, link: website, polygons: outline,
                    issued: bulletin.publicationTime.flatMap(date) ?? begins,
                    expires: bulletin.validTime?.endTime.flatMap(date), timeZone: nil,
                    days: [AvalancheDay(day: nil, bands: bands)], problems: problems, advice: nil, warning: nil)
                if let other = newest[region.regionID],
                   (other.expires ?? .distantPast) > (zone.expires ?? .distantPast) { continue }
                newest[region.regionID] = zone
            }
        }
        return newest.values.sorted { $0.id < $1.id }
    }

    // MARK: Reading

    /// avalanche.org leaves the time zone off. Its times are UTC: on December 22, 2026 Colorado's forecast, issued at
    /// 4:30 pm there, was marked 23:30.
    static func date(_ text: String) -> Date? {
        guard let split = text.firstIndex(of: "T") else { return nil }
        let hasZone = text[split...].contains { "Z+-".contains($0) }
        let reader = ISO8601DateFormatter()
        reader.formatOptions = text.contains(".") ? [.withInternetDateTime, .withFractionalSeconds] : .withInternetDateTime
        return reader.date(from: hasZone ? text : text + "Z")
    }

    /// "wind_slab" to "Wind slab".
    private static func words(_ code: String) -> String {
        let text = code.replacingOccurrences(of: "_", with: " ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// Centers write their notes as web pages. Keeps the words, and nil when there are none.
    static func plain(_ html: String) -> String? {
        var text = html.replacingOccurrences(of: "(?i)<br[^>]*>|</p>|</li>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (code, character) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"),
                                  ("&rsquo;", "’"), ("&deg;", "°"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: code, with: character)
        }
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}
