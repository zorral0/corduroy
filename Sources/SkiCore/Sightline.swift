import CoreGraphics
import Foundation

/// Which way to look to see something, and whether the ground is in the way.
public struct Sightline: Hashable, Sendable {
    /// Degrees clockwise from true north.
    public var bearing: Double
    /// Meters, over the ground.
    public var distance: Double
    /// Degrees above level. Below zero is downhill.
    public var angle: Double
    public var isHidden: Bool

    /// Gives back the ground's height at a latitude and longitude, or nil where it isn't known.
    public typealias Heights = (Double, Double) -> Double?

    /// - Parameters:
    ///   - altitude: how high the eye is, in meters above sea level.
    ///   - height: how high the thing itself is. A little above the ground is best, or its own slope hides it.
    public init(from eye: Coordinate, altitude: Double, to place: Coordinate, height: Double, ground: Heights) {
        bearing = Geo.bearing(eye.latitude, eye.longitude, place.latitude, place.longitude)
        distance = Geo.distance(eye.latitude, eye.longitude, place.latitude, place.longitude)
        let slope = (height - altitude - Self.drop(distance)) / max(1, distance)
        angle = atan(slope) * 180 / .pi
        isHidden = false

        // The first steps are skipped because the snow you're standing on would otherwise block everything, and
        // the last because the thing's own ground isn't in its way.
        var d = Self.near
        while d < distance - Self.near {
            let f = d / distance
            if let h = ground(eye.latitude + (place.latitude - eye.latitude) * f, eye.longitude + (place.longitude - eye.longitude) * f),
               h - altitude - Self.drop(d) > slope * d + Self.doubt {
                isHidden = true
                return
            }
            d += Self.stride
        }
    }

    public init(from eye: Coordinate, altitude: Double, to place: Coordinate, height: Double, ground: HeightGrid) {
        self.init(from: eye, altitude: altitude, to: place, height: height) { ground.height(latitude: $0, longitude: $1) }
    }

    static let near = 30.0
    static let stride = 12.0
    /// The height map can be a few meters out, so something has to stand clearly in the way before it counts.
    static let doubt = 3.0

    /// How far the Earth curves away below a level line, in meters. Air bends light back down by about 13% of it.
    public static func drop(_ distance: Double) -> Double { distance * distance / (2 * 6_371_000) * 0.87 }

    /// The best point of something long, such as a trail: near the middle of the part that can be seen.
    /// Nil when none of it can.
    public static func best(of path: [Coordinate], above: Double = 6, from eye: Coordinate, altitude: Double,
                            ground: Heights) -> (place: Coordinate, height: Double, line: Sightline)? {
        let step = max(1, path.count / 14)
        let seen = Swift.stride(from: 0, to: path.count, by: step).compactMap { i -> (place: Coordinate, height: Double, line: Sightline)? in
            guard let h = ground(path[i].latitude, path[i].longitude) else { return nil }
            let line = Sightline(from: eye, altitude: altitude, to: path[i], height: h + above, ground: ground)
            return line.isHidden ? nil : (path[i], h, line)
        }
        return seen.isEmpty ? nil : seen[seen.count / 2]
    }

    /// Height of your eyes. A phone's own idea of its height is often several meters out, so the ground decides
    /// unless you're clearly off it, as on a lift.
    public static func eye(ground: Double, reported: Double?) -> Double {
        guard let reported, reported > ground + 15, reported < ground + 250 else { return ground + 2 }
        return reported
    }
}

/// The outline of the mountains all the way around, as seen from one place.
public struct Skyline: Sendable {
    /// Degrees between one reading and the next.
    public static let step = 0.5

    /// One outline for each band of distance, nearest first. Each has an angle for every `step` of bearing from
    /// north, or NaN where nothing is known. Drawn farthest first, the near ground covers what it hides.
    public let bands: [[Double]]

    public init(from eye: Coordinate, altitude: Double, reaches: [Double] = [500, 1500, 3500, 12_000], ground: Sightline.Heights) {
        let count = Int(360 / Self.step)
        var bands = reaches.map { _ in [Double](repeating: .nan, count: count) }
        let across = Geo.metersPerDegree * cos(eye.latitude * .pi / 180)
        for i in 0..<count {
            let b = Double(i) * Self.step * .pi / 180, north = cos(b) / Geo.metersPerDegree, east = sin(b) / across
            var d = Sightline.near
            for (k, reach) in reaches.enumerated() {
                var most = -Double.infinity
                while d < reach {
                    guard let h = ground(eye.latitude + north * d, eye.longitude + east * d) else { d = .infinity; break }
                    most = max(most, (h - altitude - Sightline.drop(d)) / d)
                    d += max(Sightline.stride, d * 0.01)
                }
                if most > -.infinity { bands[k][i] = atan(most) * 180 / .pi }
            }
        }
        self.bands = bands
    }

    /// The highest ground at a bearing, or nil when none is known that way.
    public func angle(at bearing: Double) -> Double? {
        let i = Int((bearing / Self.step).rounded()) % Int(360 / Self.step)
        return bands.map { $0[i < 0 ? i + $0.count : i] }.filter { !$0.isNaN }.max()
    }
}

/// Which way the phone is pointing, as three directions given in east, north and up.
public struct Aim: Hashable, Sendable {
    public var right, up, forward: SIMD3<Double>

    public init(right: SIMD3<Double>, up: SIMD3<Double>, forward: SIMD3<Double>) {
        self.right = right
        self.up = up
        self.forward = forward
    }

    /// Held upright, looking along a bearing and this far above level.
    public init(bearing: Double, angle: Double) {
        let b = bearing * .pi / 180, a = angle * .pi / 180
        right = SIMD3(cos(b), -sin(b), 0)
        forward = SIMD3(sin(b) * cos(a), cos(b) * cos(a), sin(a))
        up = SIMD3(-sin(b) * sin(a), -cos(b) * sin(a), cos(a))
    }

    /// The same, turned to the right by some degrees. For putting a compass error straight.
    public func turned(by degrees: Double) -> Aim {
        let t = degrees * .pi / 180
        func turn(_ v: SIMD3<Double>) -> SIMD3<Double> { SIMD3(v.x * cos(t) + v.y * sin(t), v.y * cos(t) - v.x * sin(t), v.z) }
        return Aim(right: turn(right), up: turn(up), forward: turn(forward))
    }

    public var bearing: Double {
        let b = atan2(forward.x, forward.y) * 180 / .pi
        return b < 0 ? b + 360 : b
    }
    public var angle: Double { asin(min(1, max(-1, forward.z))) * 180 / .pi }

    /// Where on the screen something shows, with the middle at (0, 0) and y growing downward. Nil when it's behind you.
    /// - Parameter focal: how many points across one unit of slope is. Longer means more zoomed in.
    public func point(bearing: Double, angle: Double, focal: Double) -> CGPoint? {
        let b = bearing * .pi / 180, a = angle * .pi / 180
        let v = SIMD3(sin(b) * cos(a), cos(b) * cos(a), sin(a))
        let depth = (v * forward).sum()
        guard depth > 0.05 else { return nil }
        return CGPoint(x: (v * right).sum() / depth * focal, y: -(v * up).sum() / depth * focal)
    }
}

/// Puts names above the things they belong to without letting them cover each other.
public enum NameLayout {
    public struct Name: Hashable, Sendable {
        public var id: Int
        /// The spot being named.
        public var anchor: CGPoint
        public var size: CGSize
        /// Lower goes first and gets the better place.
        public var rank: Double

        public init(id: Int, anchor: CGPoint, size: CGSize, rank: Double) {
            self.id = id
            self.anchor = anchor
            self.size = size
            self.rank = rank
        }
    }

    /// Where each name goes. One that would have to climb too far, or off the top of `area`, is left out.
    public static func place(_ names: [Name], in area: CGRect, stem: CGFloat = 20, gap: CGFloat = 6, climb: CGFloat = 170,
                             most: Int = 12) -> [(id: Int, frame: CGRect)] {
        var placed: [(id: Int, frame: CGRect)] = []
        // Names already up, and the spots they point at, since covering either would make them useless.
        var taken: [CGRect] = []
        for n in names.sorted(by: { $0.rank != $1.rank ? $0.rank < $1.rank : $0.id < $1.id }) where placed.count < most {
            let room = area.width - n.size.width
            guard room >= 0, n.anchor.y <= area.maxY else { continue }
            var frame = CGRect(origin: CGPoint(x: min(area.minX + room, max(area.minX, n.anchor.x - n.size.width / 2)),
                                               y: n.anchor.y - stem - n.size.height), size: n.size)
            let lowest = frame.minY
            // Step up past whatever is in the way until there's room.
            while let blocker = taken.first(where: { $0.insetBy(dx: -gap, dy: -gap).intersects(frame) }) {
                frame.origin.y = blocker.minY - gap - frame.height - 0.01
            }
            if frame.minY >= area.minY, lowest - frame.minY <= climb {
                placed.append((n.id, frame))
                taken += [frame, CGRect(x: n.anchor.x - 4, y: n.anchor.y - 4, width: 8, height: 8)]
            }
        }
        return placed
    }
}
