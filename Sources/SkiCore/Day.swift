import Foundation

/// A day on the mountain, without its track. Tracks are big, so they're kept beside it and read when needed.
public struct SkiDay: Codable, Hashable, Identifiable, Sendable {
    /// One lift ride, run or climb, with the names from the resort map.
    public struct Leg: Codable, Hashable, Identifiable, Sendable {
        public var id: Int
        public var segment: Segment
        public var lift: String?
        public var trails: [TrailMatcher.Skied]

        /// The trail that took up most of the run.
        public var mainTrail: TrailMatcher.Skied? { trails.max { $0.share < $1.share } }
        /// What the sign beside the run's name should show: that trail's own difficulty.
        public var sign: Difficulty? { mainTrail.map(\.difficulty) ?? difficulty }
        /// The hardest trail on the way down.
        public var difficulty: Difficulty? {
            trails.compactMap(\.difficulty).max { Difficulty.allCases.firstIndex(of: $0)! < Difficulty.allCases.firstIndex(of: $1)! }
        }
    }

    public var id: UUID
    public var resort: String
    public var start: TimeInterval
    public var end: TimeInterval
    /// Where it was skied, so times read the way the clock did that day.
    public var secondsFromGMT: Int
    public var legs: [Leg]
    public var notes: String
    /// Set once the resort map has been used to name everything.
    public var isNamed: Bool
    /// What was ridden. Days saved before this was asked don't have one.
    public var gear: Gear?

    public init(id: UUID = UUID(), resort: String, track: [TrackPoint], secondsFromGMT: Int, map: ResortMap? = nil) {
        self.id = id
        self.resort = resort
        start = track.first?.time ?? 0
        end = track.last?.time ?? 0
        self.secondsFromGMT = secondsFromGMT
        notes = ""
        legs = Detector.detect(track).enumerated().map { Leg(id: $0, segment: $1, lift: nil, trails: []) }
        isNamed = false
        if let map { name(from: map, track: track) }
    }

    public mutating func name(from map: ResortMap, track: [TrackPoint]) {
        let matcher = TrailMatcher(map)
        for i in legs.indices {
            switch legs[i].segment.kind {
            case .lift: legs[i].lift = matcher.lift(for: legs[i].segment, in: track)?.name
            case .run: legs[i].trails = matcher.trails(for: legs[i].segment, in: track)
            case .climb: break
            }
        }
        isNamed = true
    }

    public var timeZone: TimeZone { TimeZone(secondsFromGMT: secondsFromGMT) ?? .gmt }
    public var runs: [Leg] { legs.filter { $0.segment.kind == .run } }
    public var lifts: [Leg] { legs.filter { $0.segment.kind == .lift } }
    public var vertical: Double { runs.reduce(0) { $0 + $1.segment.vertical } }
    public var distance: Double { runs.reduce(0) { $0 + $1.segment.distance } }
    public var topSpeed: Double { runs.map(\.segment.topSpeed).max() ?? 0 }
    public var skiingTime: TimeInterval { runs.reduce(0) { $0 + $1.segment.movingTime } }
    /// Rides worked out from a phone that was off have no real length, so they're left out.
    public var liftTime: TimeInterval { lifts.filter { !$0.segment.inferred }.reduce(0) { $0 + $1.segment.duration } }
}

/// Days on disk: one folder each, holding day.json and track.csv.
public struct DayStore: Sendable {
    public let folder: URL

    public init(folder: URL) { self.folder = folder }

    public func all() -> [SkiDay] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { try? JSONDecoder().decode(SkiDay.self, from: Data(contentsOf: $0.appendingPathComponent("day.json"))) }
            .sorted { $0.start > $1.start }
    }

    public func save(_ day: SkiDay, track: [TrackPoint]? = nil) throws {
        let place = folder.appendingPathComponent(day.id.uuidString)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        // The track goes first, so a day never appears without one.
        if let track { try Data(Self.csv(track).utf8).write(to: place.appendingPathComponent("track.csv"), options: .atomic) }
        try JSONEncoder().encode(day).write(to: place.appendingPathComponent("day.json"), options: .atomic)
    }

    public func track(for day: SkiDay) -> [TrackPoint] {
        let file = folder.appendingPathComponent(day.id.uuidString).appendingPathComponent("track.csv")
        return (try? Data(contentsOf: file)).map(SlopesFile.points) ?? []
    }

    public func delete(_ day: SkiDay) throws {
        try FileManager.default.removeItem(at: folder.appendingPathComponent(day.id.uuidString))
    }

    static func csv(_ track: [TrackPoint]) -> String {
        track.map(SlopesFile.line).joined(separator: "\n")
    }
}

/// What someone rides down on.
public enum Gear: String, Codable, CaseIterable, Sendable { case skis, snowboard, telemark, monoski, sitski, snowbike, other, touring, splitboard, snowshoes }
