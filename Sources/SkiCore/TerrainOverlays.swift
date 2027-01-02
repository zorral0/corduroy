import CoreGraphics
import Foundation

/// A way of coloring the ground. All of them are worked out from the shape of the land. None of them says
/// whether a slope is safe.
public enum TerrainLayer: Hashable, Sendable {
    /// Degrees from flat.
    case steepness
    /// Degrees, colored like trail signs.
    case resortGrades
    /// Degrees, only where it's steep enough for an avalanche to start.
    case releaseAngles
    /// The way the slope faces, in degrees clockwise from north.
    case aspect
    /// Degrees, only where you'd have to pole or unstrap.
    case flatAreas
    /// 0...1, from sustained steeps and cliff bands.
    case extremeTerrain
    /// Below zero in gullies, above zero on ridges, roughly -1...1.
    case gulliesAndRidges
    /// Below zero in shadow, otherwise how squarely the sun hits, 0...1.
    case sunlight(Date)
    /// Hour of the morning the sun arrives, on the clock in that time zone. 24 when it hasn't by 13:00.
    case firstSun(Date, TimeZone)
    /// Hours of full sun the slope takes in over the ski day. Less is better for cold snow.
    case snowPreservation(Date)
    /// Above zero where wind drops snow, below zero where it strips it, -1...1. `from` is the direction the
    /// wind blows from, in degrees, and `speed` is in meters per second.
    case windLoading(from: Double, speed: Double)
}

public struct OverlayColor: Hashable, Sendable {
    public var red, green, blue, alpha: UInt8

    public init(_ hex: UInt32, _ alpha: Double = 1) {
        red = UInt8(hex >> 16 & 255)
        green = UInt8(hex >> 8 & 255)
        blue = UInt8(hex & 255)
        self.alpha = UInt8(min(1, max(0, alpha)) * 255)
    }

    public static let clear = OverlayColor(0, 0)

    func blended(to b: OverlayColor, _ t: Float) -> OverlayColor {
        func mix(_ x: UInt8, _ y: UInt8) -> UInt8 { UInt8(Float(x) + (Float(y) - Float(x)) * min(1, max(0, t))) }
        var c = OverlayColor.clear
        c.red = mix(red, b.red); c.green = mix(green, b.green); c.blue = mix(blue, b.blue); c.alpha = mix(alpha, b.alpha)
        return c
    }

    /// The color at `x` along a list of stops.
    static func along(_ stops: [(Float, OverlayColor)], _ x: Float) -> OverlayColor {
        guard let first = stops.first, x > first.0 else { return stops.first?.1 ?? .clear }
        for (a, b) in zip(stops, stops.dropFirst()) where x <= b.0 {
            return a.1.blended(to: b.1, (x - a.0) / (b.0 - a.0))
        }
        return stops[stops.count - 1].1
    }
}

/// One value for every cell of the terrain. NaN means there's nothing to show.
public struct TerrainOverlay: Sendable {
    public let layer: TerrainLayer
    public let columns: Int
    public let rows: Int
    public let bounds: GeoBox
    public let values: [Float]
    /// The spread of values here, leaving out the odd extreme. Snow preservation ranks slopes within it.
    public let range: ClosedRange<Float>
    private let left, top, unit: Double

    init(_ layer: TerrainLayer, _ grid: HeightGrid, _ values: [Float]) {
        self.layer = layer
        self.values = values
        columns = grid.columns
        rows = grid.rows
        bounds = grid.bounds
        (left, top, unit) = (grid.left, grid.top, grid.unit)
        let some = stride(from: 0, to: values.count, by: max(1, values.count / 20_000)).map { values[$0] }
            .filter(\.isFinite).sorted()
        range = some.isEmpty ? 0...1 : some[some.count / 20]...some[min(some.count - 1, some.count * 19 / 20)]
    }

    /// The value at a place, or nil outside the grid or where there's nothing to show.
    public func value(latitude: Double, longitude: Double) -> Float? {
        let c = Int(((WebMap.x(longitude) - left) / unit).rounded(.down)), r = Int(((WebMap.y(latitude) - top) / unit).rounded(.down))
        guard c >= 0, r >= 0, c < columns, r < rows, values[r * columns + c].isFinite else { return nil }
        return values[r * columns + c]
    }

    public func color(for value: Float) -> OverlayColor { layer.color(for: value, in: range) }

    /// Red, green, blue and alpha for every cell, already multiplied by alpha, first row northernmost.
    public func pixels() -> [UInt8] {
        var out = [UInt8](repeating: 0, count: values.count * 4)
        out.withUnsafeMutableBufferPointer { out in
            let out = Shared(out)
            values.withUnsafeBufferPointer { v in
                let v = SharedValues(v)
                DispatchQueue.concurrentPerform(iterations: rows) { r in
                    for i in (r * columns)..<((r + 1) * columns) {
                        guard v[i].isFinite else { continue }
                        let c = layer.color(for: v[i], in: range), a = UInt16(c.alpha)
                        out[i * 4] = UInt8(UInt16(c.red) * a / 255)
                        out[i * 4 + 1] = UInt8(UInt16(c.green) * a / 255)
                        out[i * 4 + 2] = UInt8(UInt16(c.blue) * a / 255)
                        out[i * 4 + 3] = c.alpha
                    }
                }
            }
        }
        return out
    }

    /// A picture that covers exactly `bounds`, ready to lay on a map.
    public func image() -> CGImage? {
        guard let data = CGDataProvider(data: Data(pixels()) as CFData) else { return nil }
        return CGImage(width: columns, height: rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: columns * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

extension TerrainLayer {
    public func color(for x: Float, in range: ClosedRange<Float> = 0...1) -> OverlayColor {
        guard x.isFinite else { return .clear }
        switch self {
        case .steepness:
            if x < 15 { return .clear }
            if x < 25 {
                let stops: [(Float, OverlayColor)] = [(15.0, OverlayColor(0xA9DD8B, 0.55)), (25.0, OverlayColor(0x3F9B45, 0.65))]
                return .along(stops, x)
            }
            if x < 30 { return OverlayColor(0xF5D83B, 0.7) }
            if x < 40 {
                let stops: [(Float, OverlayColor)] = [(30.0, OverlayColor(0xF39A2B, 0.75)), (40.0, OverlayColor(0xCF2A20, 0.8))]
                return .along(stops, x)
            }
            if x < 60 {
                let stops: [(Float, OverlayColor)] = [(40.0, OverlayColor(0xC4308F, 0.8)), (60.0, OverlayColor(0x2E3FA8, 0.85))]
                return .along(stops, x)
            }
            return OverlayColor(0x0B0B0D, 0.9)
        case .resortGrades:
            if x < 5 { return .clear }
            if x < 14 { return OverlayColor(0x1E9E4C, 0.5) }
            if x < 22 { return OverlayColor(0x2269E0, 0.55) }
            if x < 35 { return OverlayColor(0x101014, 0.55) }
            return OverlayColor(0x101014, 0.88)
        case .releaseAngles:
            if x < 30 || x > 60 { return .clear }
            if x < 35 { return OverlayColor(0xF39A2B, 0.75) }
            if x <= 45 { return OverlayColor(0xCF2A20, 0.8) }
            return OverlayColor(0x8E2A8B, 0.75)
        case .aspect:
            let a = 0.6
            let stops: [(Float, OverlayColor)] = [
                (0.0, OverlayColor(0x2E5FC9, a)), (45.0, OverlayColor(0x2BA3B5, a)), (90.0, OverlayColor(0x55B25A, a)),
                (135.0, OverlayColor(0xE3CB3C, a)), (180.0, OverlayColor(0xE0522F, a)), (225.0, OverlayColor(0xC93A78, a)),
                (270.0, OverlayColor(0x9A4BC0, a)), (315.0, OverlayColor(0x5C55C9, a)), (360.0, OverlayColor(0x2E5FC9, a)),
            ]
            return .along(stops, x)
        case .flatAreas:
            let stops: [(Float, OverlayColor)] = [(0.0, OverlayColor(0xE0683C, 0.75)), (3.0, OverlayColor(0xF0A83E, 0.65)), (6.0, OverlayColor(0xF6D77A, 0))]
            return .along(stops, x)
        case .extremeTerrain:
            let stops: [(Float, OverlayColor)] = [(0.25, OverlayColor(0xE0522F, 0)), (0.6, OverlayColor(0xB3202A, 0.7)), (1.0, OverlayColor(0x2A0A14, 0.9))]
            return .along(stops, x)
        case .gulliesAndRidges:
            let stops: [(Float, OverlayColor)] = [
                (-1.0, OverlayColor(0x1F4FC4, 0.8)), (-0.15, OverlayColor(0x7FB2EE, 0)),
                (0.15, OverlayColor(0xF0A08A, 0)), (1.0, OverlayColor(0xC7301F, 0.8)),
            ]
            return .along(stops, x)
        case .sunlight:
            if x < 0 { return OverlayColor(0x14204A, 0.55) }
            let stops: [(Float, OverlayColor)] = [(0.0, OverlayColor(0xF7C948, 0.1)), (1.0, OverlayColor(0xFFB020, 0.55))]
            return .along(stops, x)
        case .firstSun:
            if x > 13 { return OverlayColor(0x26305E, 0.6) }
            let stops: [(Float, OverlayColor)] = [
                (7.0, OverlayColor(0xFFE27A, 0.65)), (9.0, OverlayColor(0xF7A23B, 0.65)), (11.0, OverlayColor(0xD9527A, 0.65)),
                (13.0, OverlayColor(0x6A4BB0, 0.65)),
            ]
            return .along(stops, x)
        case .snowPreservation:
            let spread = max(0.01, range.upperBound - range.lowerBound)
            let stops: [(Float, OverlayColor)] = [
                (0.0, OverlayColor(0x23935A, 0.7)), (0.35, OverlayColor(0x9CCB5E, 0.6)), (0.55, OverlayColor(0xF3D250, 0.6)),
                (0.8, OverlayColor(0xEB8437, 0.65)), (1.0, OverlayColor(0xCB2B25, 0.7)),
            ]
            return .along(stops, (x - range.lowerBound) / spread)
        case .windLoading:
            let stops: [(Float, OverlayColor)] = [
                (-1.0, OverlayColor(0x9E1B1B, 0.8)), (-0.4, OverlayColor(0xEE7B66, 0.6)), (-0.1, OverlayColor(0xF6B3A4, 0)),
                (0.1, OverlayColor(0xA9CDF5, 0)), (0.4, OverlayColor(0x4C8FE6, 0.6)), (1.0, OverlayColor(0x12308F, 0.85)),
            ]
            return .along(stops, x)
        }
    }
}

/// The ground to color, and the land around it that can shade it.
public struct Terrain: Sendable {
    public let detail: HeightGrid
    public let surroundings: HeightGrid?

    public init(detail: HeightGrid, surroundings: HeightGrid? = nil) {
        self.detail = detail
        self.surroundings = surroundings
    }

    public func overlay(_ layer: TerrainLayer) -> TerrainOverlay {
        let values: [Float]
        switch layer {
        case .steepness, .resortGrades, .releaseAngles: values = Surface(detail).slope
        case .aspect: values = aspect()
        case .flatAreas: values = flatAreas()
        case .extremeTerrain: values = extremeTerrain()
        case .gulliesAndRidges: values = gulliesAndRidges()
        case .sunlight(let date): values = sunlight(date)
        case .firstSun(let day, let zone): values = firstSun(day, zone)
        case .snowPreservation(let day): values = snowPreservation(day)
        case .windLoading(let from, let speed): values = windLoading(from: from, speed: speed)
        }
        return TerrainOverlay(layer, detail, values)
    }

    // MARK: Shape

    /// How each cell is tilted, from its eight neighbors (Horn's method).
    struct Surface {
        /// Degrees from flat.
        var slope: [Float]
        /// The direction straight out of the ground: east, north, up.
        var east, north, up: [Float]

        init(_ g: HeightGrid) {
            let n = g.columns * g.rows, w = g.columns, cell = Float(g.cellSize)
            slope = [Float](repeating: 0, count: n)
            east = slope; north = slope; up = slope
            slope.withUnsafeMutableBufferPointer { s in east.withUnsafeMutableBufferPointer { e in
                north.withUnsafeMutableBufferPointer { o in up.withUnsafeMutableBufferPointer { u in
                    g.heights.withUnsafeBufferPointer { h in
                        let (s, e, o, u, h) = (Shared(s), Shared(e), Shared(o), Shared(u), SharedValues(h))
                        DispatchQueue.concurrentPerform(iterations: g.rows) { r in
                            let a = max(0, r - 1) * w, b = r * w, c = min(g.rows - 1, r + 1) * w
                            let tall = Float(max(1, (c - a) / w)) * cell * 4
                            for x in 0..<w {
                                let l = max(0, x - 1), m = min(w - 1, x + 1), wide = Float(max(1, m - l)) * cell * 4
                                let toEast = ((h[a + m] - h[a + l]) + 2 * (h[b + m] - h[b + l]) + (h[c + m] - h[c + l])) / wide
                                let toNorth = ((h[a + l] - h[c + l]) + 2 * (h[a + x] - h[c + x]) + (h[a + m] - h[c + m])) / tall
                                let rise = toEast * toEast + toNorth * toNorth, length = (rise + 1).squareRoot()
                                s[b + x] = atan(rise.squareRoot()) * 180 / .pi
                                e[b + x] = -toEast / length
                                o[b + x] = -toNorth / length
                                u[b + x] = 1 / length
                            }
                        }
                    }
                } }
            } }
        }
    }

    private func aspect() -> [Float] {
        let s = Surface(detail)
        return s.slope.indices.map { i in
            // On nearly flat ground the direction is only noise.
            guard s.slope[i] >= 5 else { return .nan }
            let a = atan2(s.east[i], s.north[i]) * 180 / .pi
            return a < 0 ? a + 360 : a
        }
    }

    private func flatAreas() -> [Float] {
        // Averaged over about a bus length either side, so one bump doesn't hide a flat stretch.
        let smooth = Self.average(Surface(detail).slope, detail.columns, detail.rows, reach: cells(15))
        return smooth.map { $0 < 6 ? $0 : .nan }
    }

    private func extremeTerrain() -> [Float] {
        let slope = Surface(detail).slope
        let around = Self.average(slope, detail.columns, detail.rows, reach: cells(30))
        return slope.indices.map { i in max(Self.ramp(around[i], 38, 50), Self.ramp(slope[i], 50, 65)) }
    }

    private func gulliesAndRidges() -> [Float] {
        Self.stand(detail.heights, detail.columns, detail.rows, cells(30), cells(90), Float(detail.cellSize))
    }

    /// How far each cell stands above (+) or below (-) the ground near it, at two sizes, as roughly -1...1.
    private static func stand(_ h: [Float], _ columns: Int, _ rows: Int, _ small: Int, _ large: Int, _ cell: Float) -> [Float] {
        let near = average(h, columns, rows, reach: small), wide = average(h, columns, rows, reach: large)
        let a = Float(small) * cell * 0.12, b = Float(large) * cell * 0.12
        return h.indices.map { i in tanh(((h[i] - near[i]) / a + (h[i] - wide[i]) / b) / 2) }
    }

    private func cells(_ meters: Double) -> Int { max(1, Int((meters / detail.cellSize).rounded())) }

    /// 0 below `low`, 1 above `high`, and smooth in between.
    static func ramp(_ x: Float, _ low: Float, _ high: Float) -> Float {
        let t = min(1, max(0, (x - low) / (high - low)))
        return t * t * (3 - 2 * t)
    }

    /// The average over a square around each cell. Near an edge the square shrinks evenly on both sides, so an
    /// even slope doesn't look like a bump there.
    static func average(_ v: [Float], _ columns: Int, _ rows: Int, reach: Int) -> [Float] {
        // Sums are taken from a nearby height, not sea level, so they keep their precision.
        let base = Double(v.first ?? 0), w = columns + 1
        var sums = [Double](repeating: 0, count: w * (rows + 1))
        for r in 0..<rows {
            var line = 0.0
            for c in 0..<columns {
                line += Double(v[r * columns + c]) - base
                sums[(r + 1) * w + c + 1] = sums[r * w + c + 1] + line
            }
        }
        var out = [Float](repeating: 0, count: v.count)
        for r in 0..<rows {
            let tall = min(reach, r, rows - 1 - r), a = (r - tall) * w, b = (r + tall + 1) * w
            for c in 0..<columns {
                let wide = min(reach, c, columns - 1 - c), l = c - wide, m = c + wide + 1
                let sum = sums[b + m] - sums[b + l] - sums[a + m] + sums[a + l]
                out[r * columns + c] = Float(base + sum / Double((2 * tall + 1) * (2 * wide + 1)))
            }
        }
        return out
    }

    // MARK: Sun

    private func sunlight(_ date: Date) -> [Float] {
        let light = Light(self), sun = light.sun(at: date), surface = Surface(detail)
        guard sun.elevation > 0 else { return [Float](repeating: -1, count: detail.heights.count) }
        var out = [Float](repeating: 0, count: detail.heights.count)
        light.shine(sun, surface) { i, strength in out[i] = strength > 0 ? strength : -1 }
        return out
    }

    /// Whether the sun reaches each place at each moment. The outer list goes by moment. Nil for places off the grid.
    public func sun(on places: [Coordinate], at times: [Date]) -> [[Bool?]] {
        let light = Light(self), surface = Surface(detail)
        return times.map { time in
            let sun = light.sun(at: time)
            var lit = [Float](repeating: -1, count: detail.heights.count)
            if sun.elevation > 0 { light.shine(sun, surface) { i, strength in lit[i] = strength > 0 ? 1 : -1 } }
            let whole = TerrainOverlay(.sunlight(time), detail, lit)
            return places.map { p in whole.value(latitude: p.latitude, longitude: p.longitude).map { $0 > 0 } }
        }
    }

    private func firstSun(_ day: Date, _ zone: TimeZone) -> [Float] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let morning = calendar.date(bySettingHour: 7, minute: 0, second: 0, of: day) ?? day
        let light = Light(self), surface = Surface(detail)
        let times = (0...36).map { morning.addingTimeInterval(Double($0) * 600) }
        return gather(times.count, start: 24, light: { k, out in
            let sun = light.sun(at: times[k])
            guard sun.elevation > 0 else { return }
            let hour = 7 + Float(k) / 6
            light.shine(sun, surface) { i, strength in if strength > 0, hour < out[i] { out[i] = hour } }
        }, join: { min($0, $1) })
    }

    private func snowPreservation(_ day: Date) -> [Float] {
        let light = Light(self), surface = Surface(detail)
        let noon = SunPosition.solarNoon(near: day, longitude: detail.center.longitude)
        // Every 20 minutes, from before the earliest sunrise until lifts close, about 3 hours after solar noon.
        let steps = (-36...9).map { ($0, light.sun(at: noon.addingTimeInterval(Double($0) * 1200))) }.filter { $0.1.elevation >= 3 }
        return gather(steps.count, start: 0, light: { k, out in
            let (step, sun) = steps[k]
            // The air has warmed up by the afternoon, so the same sun does more harm.
            let weight = Float(SunPosition.clearSky(sun.elevation) * (step > 0 ? 1.25 : 1) / 3)
            light.shine(sun, surface) { i, strength in if strength > 0 { out[i] += strength * weight } }
        }, join: +)
    }

    /// Shares a list of moments between the processor's cores, then puts their results together.
    private func gather(_ count: Int, start: Float, light: @Sendable (Int, inout [Float]) -> Void,
                        join: (Float, Float) -> Float) -> [Float] {
        let n = detail.heights.count, teams = max(1, min(count, ProcessInfo.processInfo.activeProcessorCount))
        var parts = [[Float]](repeating: [], count: teams)
        parts.withUnsafeMutableBufferPointer { parts in
            let parts = Shared(parts)
            DispatchQueue.concurrentPerform(iterations: teams) { t in
                var mine = [Float](repeating: start, count: n)
                for k in stride(from: t, to: count, by: teams) { light(k, &mine) }
                parts[t] = mine
            }
        }
        var out = parts[0]
        for part in parts.dropFirst() { for i in 0..<n { out[i] = join(out[i], part[i]) } }
        return out
    }

    /// Works out what the sun reaches. For each position it sweeps away from the sun once, carrying along the
    /// height of the shadow's edge, which costs the same however far the shadows fall.
    struct Light: Sendable {
        let near: HeightGrid
        let far: HeightGrid?
        /// Heights lowered by how much the earth curves away from the middle of the grid.
        let nearHeights, farHeights: [Float]

        init(_ terrain: Terrain) {
            near = terrain.detail
            far = terrain.surroundings
            let x = near.left + Double(near.columns) * near.unit / 2, y = near.top + Double(near.rows) * near.unit / 2
            nearHeights = Self.curved(near, x, y)
            farHeights = far.map { Self.curved($0, x, y) } ?? []
        }

        func sun(at date: Date) -> SunPosition {
            SunPosition(at: date, latitude: near.center.latitude, longitude: near.center.longitude)
        }

        private static func curved(_ g: HeightGrid, _ x: Double, _ y: Double) -> [Float] {
            let meters = g.cellSize / g.unit
            return g.heights.indices.map { i in
                let e = (g.left + (Double(i % g.columns) + 0.5) * g.unit - x) * meters
                let s = (g.top + (Double(i / g.columns) + 0.5) * g.unit - y) * meters
                return g.heights[i] - Float((e * e + s * s) / (2 * 6_371_000))
            }
        }

        /// Calls back for every cell with how squarely the sun hits it, or 0 in shadow.
        func shine(_ sun: SunPosition, _ surface: Surface, _ cell: (Int, Float) -> Void) {
            let azimuth = sun.azimuth * .pi / 180, elevation = sun.elevation * .pi / 180
            let toward = (east: sin(azimuth), south: -cos(azimuth)), fall = tan(elevation)
            // Shadow edges over the rougher land around, to start the close-up from.
            var outside: [Float] = []
            if let far { outside = Self.sweep(farHeights, far.columns, far.rows, far.cellSize, toward, fall) { _, _ in -1e6 }
                for i in outside.indices { outside[i] = max(outside[i], farHeights[i]) }
            }
            let shadow = Self.sweep(nearHeights, near.columns, near.rows, near.cellSize, toward, fall) { c, r in
                guard let far else { return -1e6 }
                // Start a little way out, so the rougher grid can't shade a cell with its own hillside.
                let out = far.cellSize * 1.5, step = out / (near.cellSize / near.unit)
                let x = near.left + (Double(c) + 0.5) * near.unit + toward.east * step
                let y = near.top + (Double(r) + 0.5) * near.unit + toward.south * step
                return HeightGrid.blend(outside, far.columns, far.rows, (x - far.left) / far.unit - 0.5, (y - far.top) / far.unit - 0.5)
                    - Float(out * fall)
            }
            let e = Float(sin(azimuth) * cos(elevation)), n = Float(cos(azimuth) * cos(elevation)), u = Float(sin(elevation))
            surface.east.withUnsafeBufferPointer { se in surface.north.withUnsafeBufferPointer { sn in
                surface.up.withUnsafeBufferPointer { su in nearHeights.withUnsafeBufferPointer { h in
                    shadow.withUnsafeBufferPointer { s in
                        for i in 0..<h.count { cell(i, h[i] >= s[i] ? max(0, se[i] * e + sn[i] * n + su[i] * u) : 0) }
                    }
                } }
            } }
        }

        /// The height of the shadow's edge above every cell. A cell below it is in shadow.
        private static func sweep(_ h: [Float], _ columns: Int, _ rows: Int, _ cell: Double,
                                  _ toward: (east: Double, south: Double), _ fall: Double,
                                  _ edge: (Int, Int) -> Float) -> [Float] {
            // Go line by line along whichever direction the sun is closer to.
            let sideways = abs(toward.east) >= abs(toward.south)
            let main = sideways ? toward.east : toward.south, other = sideways ? toward.south : toward.east
            let lines = sideways ? columns : rows, length = sideways ? rows : columns
            let lineStep = sideways ? 1 : columns, cellStep = sideways ? columns : 1
            let shift = other / abs(main), drop = Float(cell * (1 + shift * shift).squareRoot() * fall)
            let low = Int(shift.rounded(.down)), part = Float(shift - Double(low))
            let back = main > 0 ? 1 : -1
            return [Float](unsafeUninitializedCapacity: h.count) { s, count in
                count = h.count
                h.withUnsafeBufferPointer { h in
                    for k in 0..<lines {
                        let line = main > 0 ? lines - 1 - k : k
                        for m in 0..<length {
                            let i = line * lineStep + m * cellStep, a = m + low, b = part > 0 ? a + 1 : a
                            if k == 0 || a < 0 || b >= length {
                                s[i] = sideways ? edge(line, m) : edge(m, line)
                            } else {
                                let before = (line + back) * lineStep
                                let p = before + a * cellStep, q = before + b * cellStep
                                let first = max(h[p], s[p])
                                s[i] = first + (max(h[q], s[q]) - first) * part - drop
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Wind

    /// Where wind from one direction would leave snow, and where it would take it away.
    private func windLoading(from: Double, speed: Double) -> [Float] {
        let g = detail, reachMeters = 300.0, cell = g.cellSize
        // A border, so shelter just outside the grid still counts.
        let border = Int((reachMeters / cell).rounded(.up)) + 1
        let w = g.columns + border * 2, tall = g.rows + border * 2
        var land = [Float](repeating: 0, count: w * tall)
        for r in 0..<tall {
            for c in 0..<w {
                let x = c - border, y = r - border
                if x >= 0, y >= 0, x < g.columns, y < g.rows { land[r * w + c] = g.heights[y * g.columns + x] }
                else if let far = surroundings {
                    land[r * w + c] = far.sample((g.left + (Double(x) + 0.5) * g.unit - far.left) / far.unit - 0.5,
                                                 (g.top + (Double(y) + 0.5) * g.unit - far.top) / far.unit - 0.5)
                } else { land[r * w + c] = g.sample(Double(x), Double(y)) }
            }
        }
        // Rocks and small rolls are beyond what this can judge.
        land = Self.average(land, w, tall, reach: cells(15))
        let stand = Self.stand(land, w, tall, cells(30), cells(90), Float(cell))
        let slope = Surface(g).slope

        // Shelter is the steepest look upwind, averaged over a narrow fan because wind is never perfectly steady.
        struct Look { var steps: [(offset: Int, far: Float)] }
        let looks = [-15.0, -7.5, 0, 7.5, 15].map { turn -> Look in
            let a = (from + turn) * .pi / 180
            var steps: [(Int, Float)] = [], d = cell
            while d <= reachMeters {
                let c = Int((sin(a) * d / cell).rounded()), r = Int((-cos(a) * d / cell).rounded())
                steps.append((r * w + c, Float((Double(c * c + r * r)).squareRoot() * cell)))
                // Close by matters most, so look less often farther out.
                d += max(cell, d * 0.08)
            }
            return Look(steps: steps)
        }
        let across = (from + 90) * .pi / 180, side = 40 / cell
        let sideStep = (c: Int((sin(across) * side).rounded()), r: Int((-cos(across) * side).rounded()))
        let sideOffset = sideStep.r * w + sideStep.c
        let sideMeters = Float(Double(sideStep.c * sideStep.c + sideStep.r * sideStep.r).squareRoot() * cell)
        // Below about 4 m/s snow stays put. The effect is full at 11 m/s (40 km/h) and grows a little after.
        let strength = Float(min(1.4, max(0, (speed - 4) / 7)))

        var out = [Float](repeating: 0, count: g.heights.count)
        out.withUnsafeMutableBufferPointer { out in
            land.withUnsafeBufferPointer { h in
                let (out, h) = (Shared(out), SharedValues(h))
                DispatchQueue.concurrentPerform(iterations: g.rows) { r in
                    for c in 0..<g.columns {
                        let i = r * g.columns + c, at = (r + border) * w + c + border, here = h[at], tilt = slope[i]
                        guard tilt >= 8 else { out[i] = .nan; continue }
                        var shelter: Float = 0, crest: Float = 0
                        for look in looks {
                            var steepest = -Float.infinity, distance: Float = 0
                            for s in look.steps {
                                let t = (h[at + s.offset] - here) / s.far
                                if t > steepest { steepest = t; distance = s.far }
                            }
                            shelter += atan(steepest) * 180 / .pi
                            crest += distance
                        }
                        shelter /= Float(looks.count)
                        crest /= Float(looks.count)
                        var load: Float
                        if shelter > 0 {
                            load = Self.ramp(shelter, 2, 30)
                            // Just past a crest the wind lets go of the ground and drops what it carries.
                            load += 0.45 * Self.ramp(shelter, 8, 25) * exp(-crest / 70)
                        } else {
                            load = -Self.ramp(-shelter, 1, 18)
                        }
                        // A gully along the wind fills from its sides.
                        let bowl = ((h[at + sideOffset] + h[at - sideOffset]) / 2 - here) / sideMeters
                        load += 0.35 * Self.ramp(bowl, 0.05, 0.35)
                        // Hollows hold snow and bumps shed it.
                        load -= 0.3 * stand[at]
                        // Slabs build mostly on 25 to 45 degrees. Stripping only needs a slope the wind can reach.
                        let fit = load > 0 ? (0.25 + 0.75 * Self.ramp(tilt, 12, 25)) * (1 - 0.7 * Self.ramp(tilt, 45, 60))
                            : Self.ramp(tilt, 6, 14)
                        out[i] = min(1, max(-1, load * fit * strength))
                    }
                }
            }
        }
        return out
    }
}

/// Lets several cores write to different parts of one array at once.
private struct Shared<T>: @unchecked Sendable {
    let base: UnsafeMutablePointer<T>
    init(_ b: UnsafeMutableBufferPointer<T>) { base = b.baseAddress! }
    subscript(i: Int) -> T {
        get { base[i] }
        nonmutating set { base[i] = newValue }
    }
}

private struct SharedValues<T>: @unchecked Sendable {
    let base: UnsafePointer<T>
    init(_ b: UnsafeBufferPointer<T>) { base = b.baseAddress! }
    subscript(i: Int) -> T { base[i] }
}
