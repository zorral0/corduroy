import Foundation

// Fixing a day by hand: a run the phone missed, a lift it took for a run, a lunch break counted as skiing.
// Every change is measured again from the track, so the numbers always match what's on the timeline.

extension SkiDay {
    /// Shorter than this can't be tapped on a timeline, or mean anything.
    public static let shortestLeg: TimeInterval = 10

    /// How far a leg can reach before it would run into its neighbors or out of the day.
    public func room(for id: Int) -> ClosedRange<TimeInterval> {
        guard let i = legs.firstIndex(where: { $0.id == id }) else { return start...max(start, end) }
        let low = i > 0 ? legs[i - 1].segment.end : start, high = i + 1 < legs.count ? legs[i + 1].segment.start : end
        return min(low, legs[i].segment.start)...max(high, legs[i].segment.end)
    }

    public mutating func change(_ id: Int, to kind: Segment.Kind, track: [TrackPoint]) {
        guard let i = legs.firstIndex(where: { $0.id == id }) else { return }
        let s = legs[i].segment
        put(i, kind, s.start, s.end, track)
    }

    /// Moves either end, as far as the neighbors allow.
    public mutating func stretch(_ id: Int, from: TimeInterval, to: TimeInterval, track: [TrackPoint]) {
        guard let i = legs.firstIndex(where: { $0.id == id }) else { return }
        let room = room(for: id), a = min(max(from, room.lowerBound), room.upperBound), b = min(max(to, room.lowerBound), room.upperBound)
        guard b - a >= Self.shortestLeg else { return }
        put(i, legs[i].segment.kind, a, b, track)
    }

    /// Cuts one in two. Nothing happens when either piece would be too short.
    public mutating func split(_ id: Int, at time: TimeInterval, track: [TrackPoint]) {
        guard let i = legs.firstIndex(where: { $0.id == id }) else { return }
        let old = legs[i], s = old.segment
        guard time - s.start >= Self.shortestLeg, s.end - time >= Self.shortestLeg else { return }
        legs.insert(old, at: i + 1)
        put(i + 1, s.kind, time, s.end, track)
        put(i, s.kind, s.start, time, track)
        renumber()
    }

    /// Joins one with the next, along with whatever was between them. It stays what the first one was.
    public mutating func join(_ id: Int, track: [TrackPoint]) {
        guard let i = legs.firstIndex(where: { $0.id == id }), i + 1 < legs.count else { return }
        let to = legs[i + 1].segment.end
        legs.remove(at: i + 1)
        put(i, legs[i].segment.kind, legs[i].segment.start, to, track)
        renumber()
    }

    public mutating func remove(_ id: Int) {
        legs.removeAll { $0.id == id }
        renumber()
    }

    /// Adds one in a gap. Returns its number, or nil when something is already there.
    @discardableResult
    public mutating func add(_ kind: Segment.Kind, from: TimeInterval, to: TimeInterval, track: [TrackPoint]) -> Int? {
        guard to - from >= Self.shortestLeg, !legs.contains(where: { $0.segment.start < to && $0.segment.end > from }) else { return nil }
        let i = legs.firstIndex { $0.segment.start >= to } ?? legs.count
        legs.insert(Leg(id: -1, segment: Detector.measure(kind, from: from, to: to, in: track), lift: nil, trails: []), at: i)
        renumber()
        return i
    }

    /// Back to what was worked out from the recording.
    public mutating func startOver(track: [TrackPoint]) {
        legs = Detector.detect(track).enumerated().map { Leg(id: $0, segment: $1, lift: nil, trails: []) }
    }

    /// Stretches with nothing in them, long enough to add something.
    public var gaps: [ClosedRange<TimeInterval>] {
        var out: [ClosedRange<TimeInterval>] = [], last = start
        for leg in legs {
            if leg.segment.start - last >= 60 { out.append(last...leg.segment.start) }
            last = max(last, leg.segment.end)
        }
        if end - last >= 60 { out.append(last...end) }
        return out
    }

    private mutating func put(_ i: Int, _ kind: Segment.Kind, _ from: TimeInterval, _ to: TimeInterval, _ track: [TrackPoint]) {
        legs[i].segment = Detector.measure(kind, from: from, to: to, in: track)
        (legs[i].lift, legs[i].trails) = (nil, [])
    }

    private mutating func renumber() { for i in legs.indices { legs[i].id = i } }
}

/// A day sent from one phone to another: the numbers, the track and who skied it.
public struct SentDay: Codable, Sendable {
    public var format = 1
    public var name: String
    public var day: SkiDay
    public var track: String

    public enum Problem: Error { case unreadable }

    public init(name: String, day: SkiDay, track: [TrackPoint]) {
        (self.name, self.day, self.track) = (name, day, DayStore.csv(track))
        // Notes are for the one who wrote them.
        self.day.notes = ""
    }

    public var points: [TrackPoint] { SlopesFile.points(Data(track.utf8)) }

    public func data() throws -> Data { try (JSONEncoder().encode(self) as NSData).compressed(using: .zlib) as Data }

    public init(_ data: Data) throws {
        guard let plain = try? (data as NSData).decompressed(using: .zlib) as Data, let read = try? JSONDecoder().decode(SentDay.self, from: plain) else { throw Problem.unreadable }
        self = read
    }
}
