import Foundation

/// The phone gives speed across the map. On snow you also go down, so the way you really cover is longer: at 60 km/h on a black run,
/// about 2 or 3 km/h more.
enum SlopeSpeed {
    /// Seconds either side to measure the drop over. Long enough that a wobble in the height doesn't count.
    static let reach = 2.0
    /// Down per meter across. Steeper than this is a bad height and not a slope.
    static let steepest = 0.7

    /// Meters down or up each second around one reading.
    static func drop(_ p: [TrackPoint], at i: Int, reach: Double) -> Double? {
        var a = i, b = i
        while a > 0, p[i].time - p[a - 1].time <= reach { a -= 1 }
        while b < p.count - 1, p[b + 1].time - p[i].time <= reach { b += 1 }
        let seconds = p[b].time - p[a].time
        guard seconds >= 1, (a...b).allSatisfy({ p[$0].verticalAccuracy > 0 && p[$0].verticalAccuracy <= AltitudeBlend.sure }) else { return nil }
        return (p[b].altitude - p[a].altitude) / seconds
    }

    static func along(_ speed: Double, _ drop: Double) -> Double { hypot(speed, min(abs(drop), speed * steepest)) }
}

extension [TrackPoint] {
    /// The same readings with speeds measured along the slope. Only for readings as the phone gave them: done twice, the drop would count twice.
    public func alongSlope() -> [TrackPoint] {
        var out = self
        for i in indices {
            guard let v = self[i].speed, v > 1, let d = SlopeSpeed.drop(self, at: i, reach: SlopeSpeed.reach) else { continue }
            out[i].speed = SlopeSpeed.along(v, d)
        }
        return out
    }

    /// How fast the newest reading is along the slope, while nobody knows yet what comes after it.
    public var newestSpeed: Double? {
        guard let v = last?.speed else { return nil }
        let few = Array(suffix(6))
        guard v > 1, let d = SlopeSpeed.drop(few, at: few.count - 1, reach: SlopeSpeed.reach * 2) else { return v }
        return SlopeSpeed.along(v, d)
    }
}
