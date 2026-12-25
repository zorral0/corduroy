import Foundation

/// Two trips down the same way, lined up by where they were on the hill rather than by the clock.
public struct RunRace: Sendable {
    public struct Mark: Hashable, Sendable {
        /// Meters down the first run.
        public var distance: Double
        /// Seconds the second run is behind here. Negative means it's ahead.
        public var gap: Double
    }

    public let marks: [Mark]
    /// How much of the first run the second one followed, 0...1.
    public let shared: Double

    static let spacing = 20.0
    static let sameLine = 45.0

    /// Nil when the two runs took different ways down.
    public init?(_ first: [TrackPoint], _ second: [TrackPoint]) {
        guard first.count > 5, second.count > 5 else { return nil }
        var along = [0.0]
        for (a, b) in zip(first, first.dropFirst()) { along.append(along.last! + Geo.distance(a, b)) }
        guard let length = along.last, length > 100 else { return nil }

        // Place every reading of the second run somewhere along the first, never going backward.
        var placed: [(distance: Double, time: Double)] = []
        var at = 0
        for p in second {
            // Looking only a little way ahead keeps a run that doubles back from skipping a loop.
            let reach = along[at] + 250
            var best = (Double.infinity, at, 0.0)
            var i = at
            while i + 1 < first.count, along[i] <= reach {
                let (away, part) = Self.near(p, first[i], first[i + 1])
                if away < best.0 { best = (away, i, part) }
                i += 1
            }
            guard best.0 < Self.sameLine else { continue }
            let d = along[best.1] + (along[best.1 + 1] - along[best.1]) * best.2
            if let last = placed.last, d <= last.distance { continue }
            placed.append((d, p.time))
            at = best.1
        }
        guard let start = placed.first, let end = placed.last else { return nil }
        shared = (end.distance - start.distance) / length
        guard shared > 0.7 else { return nil }

        // Both clocks start where the shared stretch does.
        let firstTimes = zip(along, first).map { (distance: $0, time: $1.time) }
        let begin = Self.time(at: start.distance, in: firstTimes)
        marks = stride(from: start.distance, through: end.distance, by: Self.spacing).map { d in
            Mark(distance: d, gap: (Self.time(at: d, in: placed) - start.time) - (Self.time(at: d, in: firstTimes) - begin))
        }
    }

    /// Seconds between them at the end.
    public var finish: Double { marks.last?.gap ?? 0 }

    private static func near(_ p: TrackPoint, _ a: TrackPoint, _ b: TrackPoint) -> (away: Double, part: Double) {
        let across = cos(p.latitude * .pi / 180)
        let ax = (a.longitude - p.longitude) * across, ay = a.latitude - p.latitude
        let vx = (b.longitude - a.longitude) * across, vy = b.latitude - a.latitude
        let length = vx * vx + vy * vy
        let t = length == 0 ? 0 : min(1, max(0, -(ax * vx + ay * vy) / length))
        let x = ax + t * vx, y = ay + t * vy
        return ((x * x + y * y).squareRoot() * Geo.metersPerDegree, t)
    }

    private static func time(at d: Double, in run: [(distance: Double, time: Double)]) -> Double {
        guard let i = run.firstIndex(where: { $0.distance >= d }) else { return run.last?.time ?? 0 }
        guard i > 0 else { return run[0].time }
        let a = run[i - 1], b = run[i]
        return b.distance > a.distance ? a.time + (b.time - a.time) * (d - a.distance) / (b.distance - a.distance) : b.time
    }
}
