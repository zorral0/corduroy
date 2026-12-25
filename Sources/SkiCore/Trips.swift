import Foundation

/// Days that belong together: one after another, or with a single day off, at resorts near each other.
public struct Trip: Hashable, Identifiable, Sendable {
    /// Oldest first.
    public let days: [SkiDay]

    /// - Parameter days: at least one, in any order.
    public init(days: [SkiDay]) { self.days = days.sorted { $0.start < $1.start } }

    /// A day off in the middle still counts as the same trip.
    static let reach = 2
    /// Meters between one day's resort and the next.
    static let near = 150_000.0

    /// The first day's id with one bit turned, so a trip keeps its id while it grows and never shares one with a day.
    public var id: UUID {
        var b = days[0].id.uuid
        b.15 ^= 1
        return UUID(uuid: b)
    }

    /// Resorts in the order they were first skied.
    public var resorts: [String] {
        var seen = Set<String>()
        return days.map(\.resort).filter { seen.insert($0).inserted }
    }

    /// Trips among these days, newest first. A single day out isn't one.
    /// - Parameter place: where a day was skied. Days without one only join others at the same resort.
    public static func among(_ days: [SkiDay], place: (SkiDay) -> Coordinate?) -> [Trip] {
        var trips: [[SkiDay]] = []
        for day in days.sorted(by: { $0.start < $1.start }) {
            if let last = trips.last?.last, day.date - last.date <= reach, together(last, day, place) {
                trips[trips.count - 1].append(day)
            } else { trips.append([day]) }
        }
        return trips.filter { $0.last!.date > $0[0].date }.map { Trip(days: $0) }.reversed()
    }

    private static func together(_ a: SkiDay, _ b: SkiDay, _ place: (SkiDay) -> Coordinate?) -> Bool {
        if a.resort == b.resort { return true }
        guard let p = place(a), let q = place(b) else { return false }
        return Geo.distance(p.latitude, p.longitude, q.latitude, q.longitude) <= near
    }
}

extension SkiDay {
    /// The calendar date it was skied on, as a day count, going by the clock there.
    public var date: Int { Int(((start + Double(secondsFromGMT)) / 86_400).rounded(.down)) }

    /// Whether every word typed turns up somewhere: the resort, a trail or lift, the notes, or the date.
    public func matches(_ search: String, locale: Locale = .current) -> Bool {
        var style = Date.FormatStyle(locale: locale).weekday(.wide).month(.wide).day().year()
        style.timeZone = timeZone
        let names = legs.flatMap { leg in leg.trails.map(\.name) + (leg.lift.map { [$0] } ?? []) }
        let all = ([resort, notes, Date(timeIntervalSince1970: start).formatted(style), SeasonSummary.label(SeasonSummary.season(of: self))] + names).joined(separator: "\n")
        return search.split(whereSeparator: \.isWhitespace).allSatisfy {
            all.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive], locale: locale) != nil
        }
    }

    /// The trails and lifts a search was probably about, with how often each came up that day.
    public func named(_ search: String, locale: Locale = .current) -> [(name: String, count: Int)] {
        let words = search.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [] }
        let names = runs.flatMap { $0.trails.filter { $0.share >= 0.1 }.map(\.name) } + lifts.compactMap(\.lift)
        let found = names.filter { name in
            words.allSatisfy { name.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive], locale: locale) != nil }
        }
        return Dictionary(grouping: found, by: { $0 }).map { ($0.key, $0.value.count) }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
    }
}

extension DayStore {
    /// Roughly where a day was skied, from the start of its track. Reading a whole track for this would be slow.
    public func place(of day: SkiDay) -> Coordinate? {
        let file = folder.appendingPathComponent(day.id.uuidString).appendingPathComponent("track.csv")
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 16_384) else { return nil }
        // The last line is probably cut short, and half a number is a wrong number.
        let whole = head.lastIndex(of: 0x0A).map { head[..<$0] } ?? head
        let points = SlopesFile.points(Data(whole))
        return (points.first { $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= 50 } ?? points.first).map { Coordinate($0.latitude, $0.longitude) }
    }
}
