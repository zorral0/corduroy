import Foundation

/// How the ground rises and falls along a line.
public struct Profile: Sendable {
    public struct Step: Hashable, Sendable {
        /// Meters from the start, and above sea level.
        public var distance, height: Double
        /// Degrees along the line. Downhill is above zero.
        public var grade: Double
    }

    public let steps: [Step]
    public let climb: Double
    public let drop: Double

    public var length: Double { steps.last?.distance ?? 0 }
    /// Degrees, from one end to the other.
    public var average: Double { length > 0 ? atan((steps[0].height - steps.last!.height) / length) * 180 / .pi : 0 }
    public var steepest: Double { steps.map { abs($0.grade) }.max() ?? 0 }

    /// Nil when the line has no length or leaves the ground that's known.
    public init?(_ path: [Coordinate], spacing: Double = 10, height: (Double, Double) -> Double?) {
        var at: [(distance: Double, height: Double)] = []
        var gone = 0.0
        for (a, b) in zip(path, path.dropFirst()) {
            let d = Geo.distance(a.latitude, a.longitude, b.latitude, b.longitude)
            guard d > 0 else { continue }
            for i in 0..<max(1, Int((d / spacing).rounded())) {
                let f = Double(i) / Double(max(1, Int((d / spacing).rounded())))
                guard let h = height(a.latitude + (b.latitude - a.latitude) * f, a.longitude + (b.longitude - a.longitude) * f) else { return nil }
                at.append((gone + d * f, h))
            }
            gone += d
        }
        guard let end = path.last, let h = height(end.latitude, end.longitude), at.count > 1 else { return nil }
        at.append((gone, h))

        // Measured over about 40 m, so one bumpy reading doesn't look like a cliff.
        let reach = max(1, Int((20 / spacing).rounded()))
        steps = at.indices.map { i in
            let a = at[max(0, i - reach)], b = at[min(at.count - 1, i + reach)]
            return Step(distance: at[i].distance, height: at[i].height, grade: atan((a.height - b.height) / max(1, b.distance - a.distance)) * 180 / .pi)
        }
        // Small ups and downs only count once they add up to 3 m, or noise would pile up into a mountain.
        var turned = at[0].height, up = 0.0, down = 0.0
        for p in at where abs(p.height - turned) >= 3 {
            if p.height > turned { up += p.height - turned } else { down += turned - p.height }
            turned = p.height
        }
        climb = up
        drop = down
    }
}

extension ResortMap {
    /// Every piece of a trail, joined top to bottom where they meet. Side branches are left out.
    public func line(of name: String, height: (Double, Double) -> Double?) -> [Coordinate] {
        var pieces = trails.filter { $0.name == name && !$0.isArea && $0.path.count > 1 }.map(\.path)
        func top(_ c: Coordinate) -> Double { height(c.latitude, c.longitude) ?? 0 }
        guard let first = pieces.indices.max(by: { top(pieces[$0][0]) < top(pieces[$1][0]) }) else { return [] }
        var line = pieces.remove(at: first)
        while let end = line.last {
            let next = pieces.indices
                .filter { Geo.distance(end.latitude, end.longitude, pieces[$0][0].latitude, pieces[$0][0].longitude) < 30 }
                .max { pieces[$0].count < pieces[$1].count }
            guard let next else { break }
            line += pieces.remove(at: next).dropFirst()
        }
        return line
    }
}
