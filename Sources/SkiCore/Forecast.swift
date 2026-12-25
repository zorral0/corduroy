import Foundation

// MARK: - Shared by every live feed

/// Why a feed has nothing new. The screen can say which, and nothing is filled in to hide it.
public enum FeedError: Error, Hashable, Sendable {
    /// The service couldn't be reached.
    case offline
    /// The service turned the app away, often with a bot check. We never work around that.
    case blocked
    /// Too many requests. Wait before asking again.
    case tooManyRequests
    /// Nothing has been published at that address.
    case notPublished
    /// Any other error answer, with its number.
    case refused(status: Int)
    /// The answer wasn't in the shape we know. The text says where it went wrong.
    case unreadable(String)
    /// No service we're allowed to use has been set up.
    case noSource
}

/// Fetches one address. Tests swap in saved answers.
public typealias FeedLoader = @Sendable (URL) async throws -> (data: Data, status: Int)

public enum Feed {
    /// All a service learns about who is asking.
    public static let userAgent = "Corduroy/0.1"

    /// Keeps no cookies, and nothing on disk: `FeedCache` does the saving.
    private static let session: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        settings.httpCookieAcceptPolicy = .never
        settings.httpShouldSetCookies = false
        settings.urlCache = nil
        // Without these, iOS sends its own version and the phone's languages.
        settings.httpAdditionalHeaders = ["User-Agent": userAgent, "Accept-Language": "en"]
        settings.timeoutIntervalForRequest = 30
        return URLSession(configuration: settings)
    }()

    public static let load: FeedLoader = { url in
        do {
            let (data, response) = try await session.data(from: url)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch let error as URLError {
            throw error.code == .cancelled ? CancellationError() : FeedError.offline
        }
    }

    static func get(_ url: URL, with load: FeedLoader) async throws -> Data {
        let (data, status) = try await load(url)
        switch status {
        case 200..<300: return data
        case 401, 403: throw FeedError.blocked
        case 404, 410: throw FeedError.notPublished
        case 429: throw FeedError.tooManyRequests
        default: throw FeedError.refused(status: status)
        }
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw FeedError.unreadable(String(describing: error))
        }
    }

    /// Two decimals is about a kilometer: enough for weather, too little to say where someone stands.
    static func rounded(_ degrees: Double) -> String { String(format: "%.2f", degrees) }
}

/// Something from a feed, and when it was fetched.
public struct Fetched<Value: Sendable>: Sendable {
    public var value: Value
    public var fetched: Date
    /// Set when a refresh failed, so `value` is the last copy saved.
    public var problem: FeedError?

    public init(value: Value, fetched: Date, problem: FeedError? = nil) {
        self.value = value
        self.fetched = fetched
        self.problem = problem
    }

    public func age(at now: Date = Date()) -> TimeInterval { now.timeIntervalSince(fetched) }
}

/// Keeps the last answer from each feed on disk, so a lift ride without signal still shows something.
public struct FeedCache: Sendable {
    public var folder: URL

    public init(folder: URL) { self.folder = folder }

    /// In the system's caches folder, which iOS may empty when space runs low.
    public static var standard: FeedCache {
        FeedCache(folder: URL.cachesDirectory.appending(path: "Feeds", directoryHint: .isDirectory))
    }

    private struct Saved<Value: Codable>: Codable {
        var fetched: Date
        var value: Value
    }

    /// The saved copy if it's younger than `maxAge`, otherwise a new one.
    /// When fetching fails, a saved copy younger than `keepFor` comes back with the reason; past that, the error does.
    func value<Value: Codable & Sendable>(
        _ key: String, maxAge: TimeInterval, keepFor: TimeInterval, now: Date,
        fetch: () async throws -> Value
    ) async throws -> Fetched<Value> {
        let file = folder.appending(path: key + ".json")
        let saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Saved<Value>.self, from: $0) }
        // A copy from the future means the clock was changed, so its age can't be trusted.
        let age = saved.map { now.timeIntervalSince($0.fetched) }.flatMap { $0 >= 0 ? $0 : nil }
        if let saved, let age, age < maxAge { return Fetched(value: saved.value, fetched: saved.fetched) }
        do {
            let value = try await fetch()
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? JSONEncoder().encode(Saved(fetched: now, value: value)).write(to: file, options: .atomic)
            return Fetched(value: value, fetched: now)
        } catch let error as FeedError {
            guard let saved, let age, age < keepFor else { throw error }
            return Fetched(value: saved.value, fetched: saved.fetched, problem: error)
        }
    }
}

// MARK: - Snow forecast

/// Snow over part of a day, in meters of fresh snow.
public struct SnowAmount: Codable, Hashable, Sendable {
    /// What the main forecast says.
    public var expected: Double
    /// Eight in ten of the forecasts land between these. Widened to take in `expected`, which is from another model.
    /// Nil for days before today, and when the range couldn't be fetched.
    public var low: Double?
    public var high: Double?
    /// The share of forecasts, 0 to 1, with at least `SnowAmount.countsAsSnow`.
    public var chance: Double?

    /// One centimeter. Less than that is a dusting.
    public static let countsAsSnow = 0.01

    public init(expected: Double, low: Double? = nil, high: Double? = nil, chance: Double? = nil) {
        self.expected = expected
        self.low = low
        self.high = high
        self.chance = chance
    }
}

/// A ski day runs from 4 pm to 4 pm, as Slopes counts it: snow that falls after the lifts close is tomorrow's snow.
public struct SnowDay: Codable, Hashable, Identifiable, Sendable {
    public enum Callout: String, Codable, CaseIterable, Sendable {
        /// It thawed, then froze hard before the lifts opened: expect a firm morning.
        case overnightFreeze
        /// It gets above freezing while the lifts run: expect soft or sticky snow.
        case daytimeThaw
        /// Gusts strong enough that lifts may slow down or stop.
        case strongGusts
    }

    /// The date it's skied on, such as "2026-12-23", in the resort's time.
    public var day: String
    /// 4 pm the day before.
    public var start: Date
    public var liftsOpen: Date
    /// 4 pm.
    public var end: Date
    /// Nil when the source left out any hour, rather than a total that's too low.
    public var overnight: SnowAmount?
    public var whileLiftsRun: SnowAmount?
    public var total: SnowAmount?
    /// Coldest and warmest over the whole ski day, in °C.
    public var coldest: Double?
    public var warmest: Double?
    /// While lifts run, in m/s: the strongest steady wind, the direction it comes from in degrees, and the top gust.
    public var wind: Double?
    public var windFrom: Double?
    public var gust: Double?
    /// While lifts run: the lowest and highest the 0 °C line gets, in meters above the sea. 0 means freezing all the way down.
    public var freezingLevelLow: Double?
    public var freezingLevelHigh: Double?
    public var callouts: [Callout]

    public var id: String { day }

    /// Our own limits, in °C and m/s. 17 m/s is about 60 km/h.
    static let hardFreeze = -2.0
    static let thaw = 1.0
    static let gusty = 17.0
}

/// The forecast at one height.
public struct HeightForecast: Codable, Hashable, Sendable {
    /// Meters above the sea.
    public var elevation: Double
    /// Oldest first. Days gone by are what the weather models worked out, not what anyone measured on the hill.
    public var days: [SnowDay]

    /// Today until 4 pm, then tomorrow.
    public func current(at now: Date = Date()) -> SnowDay? { days.first { $0.start <= now && now < $0.end } }

    /// The current ski day and those after it.
    public func upcoming(_ count: Int = 10, at now: Date = Date()) -> [SnowDay] {
        Array(days.filter { $0.end > now }.prefix(count))
    }

    public func past(_ count: Int = 7, at now: Date = Date()) -> [SnowDay] {
        Array(days.filter { $0.end <= now }.suffix(count))
    }
}

public struct SnowForecast: Codable, Hashable, Sendable {
    public var base: HeightForecast
    public var summit: HeightForecast
    public var timeZone: String
    /// False when only the main forecast came through, so amounts have no range or chance.
    public var hasRange: Bool

    /// Open-Meteo's licence (CC BY 4.0) asks for this next to the numbers, as a link.
    public static let credit = "Weather data by Open-Meteo.com"
    public static let creditLink = URL(string: "https://open-meteo.com/")!
}

/// Snow forecasts from Open-Meteo. Free without a key for non-commercial use, under 10,000 calls a day:
/// an app with ads or a subscription would need their paid plan.
public struct SnowForecastClient: Sendable {
    /// Local hours.
    public static let dayStarts = 16

    private let cache: FeedCache
    private let load: FeedLoader

    public init(cache: FeedCache = .standard, load: @escaping FeedLoader = Feed.load) {
        self.cache = cache
        self.load = load
    }

    /// `opening` is the local hour the lifts start, which splits overnight snow from the rest.
    /// Saved copies are used for up to `maxAge` seconds, and for a day when there's no signal.
    public func forecast(
        latitude: Double, longitude: Double, baseElevation: Double, summitElevation: Double,
        opening: Int = 9, maxAge: TimeInterval = 3600, now: Date = Date()
    ) async throws -> Fetched<SnowForecast> {
        let place = "\(Feed.rounded(latitude))_\(Feed.rounded(longitude))"
        let heights = [baseElevation, summitElevation].map { String(Int($0.rounded())) }
        let key = "snow-2_\(place)_\(heights[0])_\(heights[1])_\(opening)"
        return try await cache.value(key, maxAge: maxAge, keepFor: 86_400, now: now) {
            async let main = Feed.get(Self.address(latitude, longitude, heights, range: false), with: load)
            async let spread = Feed.get(Self.address(latitude, longitude, heights, range: true), with: load)
            let mainData = try await main
            // The range is a bonus: without it the forecast still stands, and says so.
            let spreadData: Data?
            do { spreadData = try await spread } catch is FeedError { spreadData = nil }
            return try Self.build(main: mainData, range: spreadData, opening: opening)
        }
    }

    static func address(_ latitude: Double, _ longitude: Double, _ heights: [String], range: Bool) -> URL {
        // Both heights go in one request, as a list of places.
        func twice(_ value: Double) -> String { [value, value].map(Feed.rounded).joined(separator: ",") }
        var parts = URLComponents(string: range
            ? "https://ensemble-api.open-meteo.com/v1/ensemble" : "https://api.open-meteo.com/v1/forecast")!
        parts.queryItems = [
            .init(name: "latitude", value: twice(latitude)),
            .init(name: "longitude", value: twice(longitude)),
            .init(name: "elevation", value: heights.joined(separator: ",")),
            .init(name: "forecast_days", value: "11"),
            .init(name: "timeformat", value: "unixtime"),
            .init(name: "timezone", value: "auto"),
        ] + (range ? [
            // The European model run 51 times with small changes, which is where the range comes from.
            .init(name: "models", value: "ecmwf_ifs025"),
            .init(name: "hourly", value: "snowfall"),
        ] : [
            // One more than the 30 days shown, because the first of them starts at 4 pm the day before.
            .init(name: "past_days", value: "31"),
            .init(name: "wind_speed_unit", value: "ms"),
            .init(name: "hourly", value: "snowfall,temperature_2m,wind_speed_10m,wind_direction_10m,"
                + "wind_gusts_10m,freezing_level_height"),
        ])
        return parts.url!
    }

    private struct Answer: Decodable {
        var elevation: Double
        var timezone: String
        var hourly: [String: [Double?]]
    }

    static func build(main: Data, range: Data?, opening: Int = 9) throws -> SnowForecast {
        let places = try Feed.decode([Answer].self, from: main)
        guard places.count == 2 else { throw FeedError.unreadable("expected 2 heights, got \(places.count)") }
        guard let zone = TimeZone(identifier: places[0].timezone) else {
            throw FeedError.unreadable("unknown time zone \(places[0].timezone)")
        }
        let spreads = range.flatMap { try? Feed.decode([Answer].self, from: $0) }.flatMap { $0.count == 2 ? $0 : nil }
        let heights = try places.indices.map { index in
            HeightForecast(elevation: places[index].elevation,
                           days: try days(places[index], spread: spreads?[index], zone: zone, opening: opening))
        }
        return SnowForecast(base: heights[0], summit: heights[1], timeZone: zone.identifier,
                            hasRange: heights.allSatisfy { $0.days.contains { $0.total?.low != nil } })
    }

    /// Hourly readings. Snowfall and gusts are for the hour that ends at the time given, so a span leaves out its
    /// first moment and takes in its last.
    private struct Hours {
        var times: [Double]
        var values: [String: [Double?]]

        init(_ answer: Answer) throws {
            times = (answer.hourly["time"] ?? []).compactMap { $0 }
            values = answer.hourly
            guard !times.isEmpty, times == times.sorted(), values.values.allSatisfy({ $0.count == times.count }) else {
                throw FeedError.unreadable("the hours don't line up")
            }
        }

        /// Every reading in the span, or nil if any hour of it is missing.
        func all(_ name: String, _ from: Date, _ to: Date) -> [Double]? {
            guard let column = values[name] else { return nil }
            let found = times.indices.filter {
                times[$0] > from.timeIntervalSince1970 && times[$0] <= to.timeIntervalSince1970
            }
            let numbers = found.compactMap { column[$0] }
            let expected = Int((to.timeIntervalSince(from) / 3600).rounded())
            return expected > 0 && numbers.count == expected ? numbers : nil
        }
    }

    private static func days(_ answer: Answer, spread: Answer?, zone: TimeZone, opening: Int) throws -> [SnowDay] {
        let hours = try Hours(answer)
        let runs = try spread.map(Hours.init)
        let members = runs?.values.keys.filter { $0.hasPrefix("snowfall") } ?? []
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone

        func snow(_ from: Date, _ to: Date) -> SnowAmount? {
            guard let fall = hours.all("snowfall", from, to) else { return nil }
            // The source gives centimeters.
            let expected = fall.reduce(0, +) / 100
            let sums = members.compactMap { runs?.all($0, from, to)?.reduce(0, +) }.map { $0 / 100 }.sorted()
            // A handful of runs says nothing about chance.
            guard sums.count >= 10, sums.count == members.count else { return SnowAmount(expected: expected) }
            return SnowAmount(expected: expected,
                              low: min(expected, rank(sums, 0.1)), high: max(expected, rank(sums, 0.9)),
                              chance: Double(sums.filter { $0 >= SnowAmount.countsAsSnow }.count) / Double(sums.count))
        }

        var result: [SnowDay] = []
        var noon = calendar.date(bySettingHour: 12, minute: 0, second: 0,
                                 of: Date(timeIntervalSince1970: hours.times[0]))
        while let today = noon, today.timeIntervalSince1970 <= hours.times.last! {
            let next = calendar.date(byAdding: .day, value: 1, to: today)
            defer { noon = next }
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
                  let start = calendar.date(bySettingHour: dayStarts, minute: 0, second: 0, of: yesterday),
                  let open = calendar.date(bySettingHour: opening, minute: 0, second: 0, of: today),
                  let end = calendar.date(bySettingHour: dayStarts, minute: 0, second: 0, of: today),
                  start.timeIntervalSince1970 >= hours.times[0] - 3600,
                  end.timeIntervalSince1970 <= hours.times.last!
            else { continue }

            let temperatures = hours.all("temperature_2m", start, end)
            let running = hours.all("temperature_2m", open, end)
            let winds = hours.all("wind_speed_10m", open, end)
            let from = hours.all("wind_direction_10m", open, end)
            let gust = hours.all("wind_gusts_10m", open, end)?.max()
            let freezing = hours.all("freezing_level_height", open, end)
            let strongest = winds.flatMap { all in all.indices.max { all[$0] < all[$1] } }

            var callouts: [SnowDay.Callout] = []
            // Look back to yesterday's lift hours, since that's usually when it thawed.
            let before = hours.all("temperature_2m", start - end.timeIntervalSince(open), open)
                ?? hours.all("temperature_2m", start, open) ?? []
            if let thawed = before.firstIndex(where: { $0 >= SnowDay.thaw }),
               before[thawed...].contains(where: { $0 <= SnowDay.hardFreeze }) { callouts.append(.overnightFreeze) }
            if let warm = running?.max(), warm >= SnowDay.thaw { callouts.append(.daytimeThaw) }
            if let gust, gust >= SnowDay.gusty { callouts.append(.strongGusts) }

            let date = calendar.dateComponents([.year, .month, .day], from: today)
            result.append(SnowDay(
                day: String(format: "%04d-%02d-%02d", date.year!, date.month!, date.day!),
                start: start, liftsOpen: open, end: end,
                overnight: snow(start, open), whileLiftsRun: snow(open, end), total: snow(start, end),
                coldest: temperatures?.min(), warmest: temperatures?.max(),
                wind: winds?.max(), windFrom: strongest.flatMap { from?[$0] }, gust: gust,
                freezingLevelLow: freezing?.min(), freezingLevelHigh: freezing?.max(), callouts: callouts))
        }
        return result
    }

    /// The value a given share of the way up a sorted list, sliding between neighbors.
    private static func rank(_ sorted: [Double], _ share: Double) -> Double {
        let place = share * Double(sorted.count - 1)
        let below = Int(place)
        let above = min(below + 1, sorted.count - 1)
        return sorted[below] + (sorted[above] - sorted[below]) * (place - Double(below))
    }
}
