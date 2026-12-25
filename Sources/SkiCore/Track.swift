import Foundation

/// One GPS reading. Times are seconds since 1970, distances are meters, speeds are meters per second.
public struct TrackPoint: Codable, Hashable, Sendable {
    public var time: TimeInterval
    public var latitude: Double
    public var longitude: Double
    public var altitude: Double
    /// Degrees clockwise from north. Nil when the phone didn't know.
    public var course: Double?
    /// Nil when the phone didn't know.
    public var speed: Double?
    public var horizontalAccuracy: Double
    public var verticalAccuracy: Double

    public init(time: TimeInterval, latitude: Double, longitude: Double, altitude: Double,
                course: Double? = nil, speed: Double? = nil,
                horizontalAccuracy: Double = 5, verticalAccuracy: Double = 5) {
        self.time = time
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.course = course
        self.speed = speed
        self.horizontalAccuracy = horizontalAccuracy
        self.verticalAccuracy = verticalAccuracy
    }
}

public enum Geo {
    /// The same way with GPS wobbles ironed out: each point becomes the average of its surroundings, the nearer the heavier.
    /// Both ends stay where they are.
    public static func eased(_ path: [Coordinate], reach: Double) -> [Coordinate] {
        guard path.count > 2 else { return path }
        var along = [0.0]
        for (a, b) in zip(path, path.dropFirst()) { along.append(along.last! + distance(a.latitude, a.longitude, b.latitude, b.longitude)) }
        return path.indices.map { i in
            // Nearer an end there is less to average, so the ends aren't pulled in.
            let r = min(reach, along[i], along.last! - along[i])
            guard r > 1 else { return path[i] }
            var lat = 0.0, lon = 0.0, sum = 0.0
            func add(_ j: Int) -> Bool {
                let d = abs(along[j] - along[i]) / r
                guard d < 1 else { return false }
                let w = 1 - d * d
                (lat, lon, sum) = (lat + path[j].latitude * w, lon + path[j].longitude * w, sum + w)
                return true
            }
            _ = add(i)
            var j = i - 1
            while j >= 0, add(j) { j -= 1 }
            j = i + 1
            while j < path.count, add(j) { j += 1 }
            return Coordinate(lat / sum, lon / sum)
        }
    }

    public static let metersPerDegree = 111_195.0

    /// Flat-earth distance. Good to well under 1% over the few kilometers of a resort.
    public static func distance(_ aLat: Double, _ aLon: Double, _ bLat: Double, _ bLon: Double) -> Double {
        let x = (bLon - aLon) * metersPerDegree * cos((aLat + bLat) / 2 * .pi / 180)
        let y = (bLat - aLat) * metersPerDegree
        return (x * x + y * y).squareRoot()
    }

    public static func distance(_ a: TrackPoint, _ b: TrackPoint) -> Double {
        distance(a.latitude, a.longitude, b.latitude, b.longitude)
    }

    /// Degrees clockwise from north, 0..<360.
    public static func bearing(_ aLat: Double, _ aLon: Double, _ bLat: Double, _ bLon: Double) -> Double {
        let x = (bLon - aLon) * cos((aLat + bLat) / 2 * .pi / 180)
        let degrees = atan2(x, bLat - aLat) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }

    /// The smaller angle between two bearings, 0...180.
    public static func turn(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return d > 180 ? 360 - d : d
    }
}

/// A stretch of the day: one ride up or one way down.
public struct Segment: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case lift, run, climb }

    public var kind: Kind
    public var start: TimeInterval
    public var end: TimeInterval
    /// Meters climbed on a lift, or descended on a run.
    public var vertical: Double
    public var distance: Double
    public var topSpeed: Double
    /// Seconds actually moving, so a long stop at the top doesn't make a run look slow.
    public var movingTime: TimeInterval
    /// True when the phone wasn't recording and the ride was worked out from where it woke up.
    public var inferred: Bool

    public var duration: TimeInterval { end - start }
    public var averageSpeed: Double { movingTime > 0 ? distance / movingTime : 0 }

    public init(kind: Kind, start: TimeInterval, end: TimeInterval, vertical: Double, distance: Double,
                topSpeed: Double, movingTime: TimeInterval, inferred: Bool = false) {
        self.kind = kind
        self.start = start
        self.end = end
        self.vertical = vertical
        self.distance = distance
        self.topSpeed = topSpeed
        self.movingTime = movingTime
        self.inferred = inferred
    }
}
