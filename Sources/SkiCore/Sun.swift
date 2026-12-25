import Foundation

/// Where the sun is in the sky, using the formulas NOAA publishes. Good to a few hundredths of a degree.
public struct SunPosition: Hashable, Sendable {
    /// Degrees clockwise from north.
    public var azimuth: Double
    /// Degrees above a flat horizon, including how much the air bends the light. Negative at night.
    public var elevation: Double

    public init(azimuth: Double, elevation: Double) {
        self.azimuth = azimuth
        self.elevation = elevation
    }

    public init(at date: Date, latitude: Double, longitude: Double) {
        let sun = Self.orbit(date)
        let seconds = date.timeIntervalSince1970
        let minutes = (seconds / 86_400 - (seconds / 86_400).rounded(.down)) * 1440
        // How far the earth has turned past solar noon.
        let hour = (minutes + sun.clockError + 4 * longitude) / 4 - 180
        let h = hour * .pi / 180, lat = latitude * .pi / 180, dec = sun.declination * .pi / 180
        let up = asin(min(1, max(-1, sin(lat) * sin(dec) + cos(lat) * cos(dec) * cos(h))))
        let east = -cos(dec) * sin(h)
        let north = sin(dec) * cos(lat) - cos(dec) * sin(lat) * cos(h)
        let bearing = atan2(east, north) * 180 / .pi
        azimuth = bearing < 0 ? bearing + 360 : bearing
        elevation = up * 180 / .pi + Self.bend(up * 180 / .pi)
    }

    /// When the sun is highest on the UTC day nearest to local noon of `date`.
    public static func solarNoon(near date: Date, longitude: Double) -> Date {
        let turn = longitude / 360 * 86_400
        let day = ((date.timeIntervalSince1970 + turn) / 86_400).rounded(.down)
        let middle = Date(timeIntervalSince1970: day * 86_400 + 43_200 - turn)
        return middle.addingTimeInterval(-orbit(middle).clockError * 60)
    }

    /// The sun's declination in degrees, and how many minutes a sundial runs ahead of a clock.
    private static func orbit(_ date: Date) -> (declination: Double, clockError: Double) {
        let r = Double.pi / 180
        let t = (date.timeIntervalSince1970 / 86_400 + 2_440_587.5 - 2_451_545) / 36_525
        let meanLongitude = (280.46646 + t * (36_000.76983 + t * 0.0003032)).truncatingRemainder(dividingBy: 360)
        let anomaly = 357.52911 + t * (35_999.05029 - 0.0001537 * t)
        let eccentricity = 0.016708634 - t * (0.000042037 + 0.0000001267 * t)
        let center = sin(anomaly * r) * (1.914602 - t * (0.004817 + 0.000014 * t))
            + sin(2 * anomaly * r) * (0.019993 - 0.000101 * t) + sin(3 * anomaly * r) * 0.000289
        let node = (125.04 - 1934.136 * t) * r
        let longitude = (meanLongitude + center - 0.00569 - 0.00478 * sin(node)) * r
        let tilt = (23 + (26 + (21.448 - t * (46.815 + t * (0.00059 - t * 0.001813))) / 60) / 60 + 0.00256 * cos(node)) * r
        let y = pow(tan(tilt / 2), 2), l = meanLongitude * r, m = anomaly * r, e = eccentricity
        let error = y * sin(2 * l) - 2 * e * sin(m) + 4 * e * y * sin(m) * cos(2 * l)
            - 0.5 * y * y * sin(4 * l) - 1.25 * e * e * sin(2 * m)
        return (asin(sin(tilt) * sin(longitude)) / r, 4 * error / r)
    }

    /// Degrees the air lifts the sun's image.
    private static func bend(_ elevation: Double) -> Double {
        guard elevation < 85 else { return 0 }
        let t = tan(elevation * .pi / 180)
        let seconds: Double
        if elevation > 5 { seconds = 58.1 / t - 0.07 / pow(t, 3) + 0.000086 / pow(t, 5) }
        else if elevation > -0.575 {
            seconds = 1735 + elevation * (-518.2 + elevation * (103.4 + elevation * (-12.79 + elevation * 0.711)))
        } else { seconds = -20.774 / t }
        return seconds / 3600
    }

    /// Share of the sun's strength that makes it through clear air, 0...1. Low sun crosses more of it.
    static func clearSky(_ elevation: Double) -> Double {
        guard elevation > 0 else { return 0 }
        let air = 1 / (sin(elevation * .pi / 180) + 0.50572 * pow(elevation + 6.07995, -1.6364))
        return pow(0.7, pow(air, 0.678))
    }
}
