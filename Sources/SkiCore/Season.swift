import Foundation

/// Totals over any set of days: a season, or everything.
public struct SeasonSummary: Sendable {
    public struct Tally: Identifiable, Hashable, Sendable {
        public var name: String
        public var count: Int
        public var difficulty: Difficulty?
        public var id: String { name }
    }

    public var days: Int
    public var runs: Int
    public var vertical: Double
    public var distance: Double
    public var skiingTime: TimeInterval
    public var liftTime: TimeInterval
    /// Between lifts and runs: lunch, queues and waiting for friends.
    public var restingTime: TimeInterval
    public var topSpeed: Double
    /// Days at each resort, most first.
    public var resorts: [Tally]
    /// Times down each trail, most first.
    public var trails: [Tally]
    public var lifts: [Tally]
    public var biggestDay: SkiDay?
    public var fastestDay: SkiDay?
    /// The most vertical in one run, and the day it happened.
    public var tallestRun: (day: SkiDay, leg: SkiDay.Leg)?
    /// The most distance in one run.
    public var longestRun: (day: SkiDay, leg: SkiDay.Leg)?

    public init(_ all: [SkiDay]) {
        days = Self.dates(all)
        runs = all.reduce(0) { $0 + $1.runs.count }
        vertical = all.reduce(0) { $0 + $1.vertical }
        distance = all.reduce(0) { $0 + $1.distance }
        skiingTime = all.reduce(0) { $0 + $1.skiingTime }
        liftTime = all.reduce(0) { $0 + $1.liftTime }
        restingTime = all.reduce(0) { $0 + $1.restingTime }
        topSpeed = all.map(\.topSpeed).max() ?? 0
        biggestDay = all.max { $0.vertical < $1.vertical }
        fastestDay = all.max { $0.topSpeed < $1.topSpeed }
        let runs = all.flatMap { day in day.runs.map { (day, $0) } }
        tallestRun = runs.max { $0.1.segment.vertical < $1.1.segment.vertical }
        longestRun = runs.max { $0.1.segment.distance < $1.1.segment.distance }

        func tally(_ names: [(String, Difficulty?)]) -> [Tally] {
            Dictionary(grouping: names, by: \.0)
                .map { Tally(name: $0.key, count: $0.value.count, difficulty: $0.value.lazy.compactMap(\.1).first) }
                .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
        }
        resorts = Dictionary(grouping: all, by: \.resort).map { Tally(name: $0.key, count: Self.dates($0.value), difficulty: nil) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
        // Crossing a trail for a few seconds isn't skiing it.
        trails = tally(all.flatMap(\.runs).flatMap { run in run.trails.filter { $0.share >= 0.1 }.map { ($0.name, $0.difficulty) } })
        lifts = tally(all.flatMap(\.lifts).compactMap { $0.lift.map { ($0, nil) } })
    }

    /// How many days were skied. A morning and an afternoon recorded apart are still one.
    public static func dates(_ all: [SkiDay]) -> Int { Set(all.map { Int((($0.start + Double($0.secondsFromGMT)) / 86_400).rounded(.down)) }).count }

    /// The year a day's season began. Seasons run over New Year, so July starts a new one.
    public static func season(of day: SkiDay) -> Int { season(at: Date(timeIntervalSince1970: day.start), in: day.timeZone) }

    public static func season(at date: Date, in zone: TimeZone) -> Int {
        let parts = Calendar(identifier: .gregorian).dateComponents(in: zone, from: date)
        return (parts.month ?? 1) >= 7 ? parts.year ?? 0 : (parts.year ?? 0) - 1
    }

    /// The season before, for comparing. While a season is still going, only the days up to the same date a year
    /// earlier count, since a whole winter against half of one says nothing. Nil when there was nothing before.
    public static func before(_ season: Int, in days: [SkiDay], now: Date = Date(), zone: TimeZone = .current) -> (days: [SkiDay], toDate: Bool)? {
        let last = days.filter { Self.season(of: $0) == season - 1 }
        guard !last.isEmpty else { return nil }
        guard Self.season(at: now, in: zone) == season else { return (last, false) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard let then = calendar.date(byAdding: .year, value: -1, to: now), let end = calendar.dateInterval(of: .day, for: then)?.end else { return (last, false) }
        return (last.filter { $0.start < end.timeIntervalSince1970 }, true)
    }

    public static func label(_ season: Int) -> String {
        "\(season)–" + String(format: "%02d", (season + 1) % 100)
    }
}

extension SkiDay {
    /// Time that was neither riding nor on a lift. Stretches when the phone was off are unknown, so they don't count.
    public var restingTime: TimeInterval {
        guard let first = legs.first?.segment, let last = legs.last?.segment else { return 0 }
        let off = legs.filter(\.segment.inferred).reduce(0) { $0 + $1.segment.duration }
        return max(0, last.end - first.start - off - skiingTime - liftTime)
    }
}
