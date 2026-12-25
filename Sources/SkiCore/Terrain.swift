import CoreGraphics
import Foundation
import ImageIO

/// A box on the map, in degrees.
public struct GeoBox: Codable, Hashable, Sendable {
    public var south, west, north, east: Double

    public init(south: Double, west: Double, north: Double, east: Double) {
        self.south = south
        self.west = west
        self.north = north
        self.east = east
    }

    public func grown(by meters: Double) -> GeoBox {
        let up = meters / Geo.metersPerDegree
        let across = up / max(0.05, cos((south + north) / 2 * .pi / 180))
        return GeoBox(south: max(-85, south - up), west: west - across, north: min(85, north + up), east: east + across)
    }
}

/// The flat square world that web maps use: 0...1 west to east, and 0...1 north to south.
enum WebMap {
    static let around = 40_075_016.686
    static func x(_ longitude: Double) -> Double { (longitude + 180) / 360 }
    static func y(_ latitude: Double) -> Double {
        (1 - asinh(tan(latitude * .pi / 180)) / .pi) / 2
    }
    static func longitude(_ x: Double) -> Double { x * 360 - 180 }
    static func latitude(_ y: Double) -> Double { atan(sinh(.pi * (1 - 2 * y))) * 180 / .pi }
}

/// Ground heights in a north-up grid, first row northernmost. Rows and columns line up with web maps, so a
/// picture made from it can be laid straight onto one.
public struct HeightGrid: Sendable {
    public let columns: Int
    public let rows: Int
    /// Meters above sea level, row by row from the northwest corner.
    public let heights: [Float]
    /// Meters across one cell, measured at the middle of the grid.
    public let cellSize: Double
    /// The outer edges of the outermost cells.
    public let bounds: GeoBox

    // The northwest corner and cell width on the flat world.
    let left, top, unit: Double

    init(columns: Int, rows: Int, heights: [Float], left: Double, top: Double, unit: Double) {
        precondition(columns > 0 && rows > 0 && heights.count == columns * rows)
        self.columns = columns
        self.rows = rows
        self.heights = heights
        self.left = left
        self.top = top
        self.unit = unit
        bounds = GeoBox(south: WebMap.latitude(top + Double(rows) * unit), west: WebMap.longitude(left),
                        north: WebMap.latitude(top), east: WebMap.longitude(left + Double(columns) * unit))
        cellSize = unit * WebMap.around * cos(WebMap.latitude(top + Double(rows) * unit / 2) * .pi / 180)
    }

    /// A grid of square cells centered on a place, with heights worked out from meters east and north of it.
    public init(latitude: Double, longitude: Double, columns: Int, rows: Int, cellSize: Double,
                height: (_ east: Double, _ north: Double) -> Double) {
        let unit = cellSize / (WebMap.around * cos(latitude * .pi / 180))
        var all: [Float] = []
        all.reserveCapacity(columns * rows)
        for r in 0..<rows {
            for c in 0..<columns {
                all.append(Float(height((Double(c) + 0.5 - Double(columns) / 2) * cellSize,
                                        (Double(rows) / 2 - Double(r) - 0.5) * cellSize)))
            }
        }
        self.init(columns: columns, rows: rows, heights: all, left: WebMap.x(longitude) - Double(columns) / 2 * unit,
                  top: WebMap.y(latitude) - Double(rows) / 2 * unit, unit: unit)
    }

    public var center: Coordinate {
        Coordinate(WebMap.latitude(top + Double(rows) * unit / 2), WebMap.longitude(left + Double(columns) * unit / 2))
    }

    /// Height in meters, blended between the four nearest cells. Nil outside the grid.
    public func height(latitude: Double, longitude: Double) -> Double? {
        let c = (WebMap.x(longitude) - left) / unit, r = (WebMap.y(latitude) - top) / unit
        guard c >= 0, r >= 0, c <= Double(columns), r <= Double(rows) else { return nil }
        return Double(sample(c - 0.5, r - 0.5))
    }

    /// The middle of a cell.
    public func coordinate(column: Int, row: Int) -> Coordinate {
        Coordinate(WebMap.latitude(top + (Double(row) + 0.5) * unit), WebMap.longitude(left + (Double(column) + 0.5) * unit))
    }

    /// Blended height at a position counted in cells, where whole numbers are cell middles. Past the edge it
    /// gives the edge's height.
    func sample(_ column: Double, _ row: Double) -> Float {
        Self.blend(heights, columns, rows, column, row)
    }

    static func blend(_ v: [Float], _ columns: Int, _ rows: Int, _ column: Double, _ row: Double) -> Float {
        let c = min(Double(columns - 1), max(0, column)), r = min(Double(rows - 1), max(0, row))
        let c0 = Int(c), r0 = Int(r), c1 = min(columns - 1, c0 + 1), r1 = min(rows - 1, r0 + 1)
        let fc = Float(c - Double(c0)), fr = Float(r - Double(r0))
        let upper = v[r0 * columns + c0] * (1 - fc) + v[r0 * columns + c1] * fc
        let lower = v[r1 * columns + c0] * (1 - fc) + v[r1 * columns + c1] * fc
        return upper * (1 - fr) + lower * fr
    }
}

/// One square picture of heights, where each pixel's color is a number.
struct HeightTile: Sendable {
    let size: Int
    let heights: [Float]

    /// Reads WebP, PNG or anything else ImageIO knows. Height is red × 256 + green + blue ÷ 256 − 32768.
    init?(_ data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == image.height, image.width > 0, image.width <= 4096 else { return nil }
        let n = image.width
        var pixels = [UInt8](repeating: 0, count: n * n * 4)
        // Drawn in the picture's own color space. Converting colors would change the heights.
        let space = image.colorSpace?.model == .rgb ? image.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .none
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        guard drawn else { return nil }
        size = n
        heights = pixels.withUnsafeBufferPointer { p in
            (0..<(n * n)).map { Float(p[$0 * 4]) * 256 + Float(p[$0 * 4 + 1]) + Float(p[$0 * 4 + 2]) / 256 - 32_768 }
        }
    }
}

/// Fetches ground heights from Mapterhorn and keeps them, so a place seen once works without a signal.
/// Wherever they're shown, credit "© Mapterhorn".
public struct TerrainLoader: Sendable {
    public enum Problem: Error { case unreachable, nothingThere, tooBig }

    struct Key: Hashable, Sendable { var z, x, y: Int }

    static let tileSize = 512
    static let deepest = 17
    /// Tiles that don't exist are looked for again after this long, since the maps keep improving.
    static let recheck = 30 * 86_400.0

    public let cache: URL
    private let fetch: @Sendable (URL) async throws -> (Data, Int)

    /// - Parameter fetch: gives back what's at an address and its HTTP status. Replace it for testing.
    public init(cache: URL, fetch: (@Sendable (URL) async throws -> (Data, Int))? = nil) {
        self.cache = cache
        self.fetch = fetch ?? { url in
            var request = URLRequest(url: url, timeoutInterval: 30)
            request.setValue("Corduroy/0.1", forHTTPHeaderField: "User-Agent")
            let (data, answer) = try await URLSession.shared.data(for: request)
            return (data, (answer as? HTTPURLResponse)?.statusCode ?? 0)
        }
    }

    /// Everything the overlays need: a close look at the box, and a rougher one of the 15 km around it, since
    /// a distant peak can shade a run.
    public func terrain(for box: GeoBox, resolution: Double = 10) async throws -> Terrain {
        async let near = grid(for: box, resolution: resolution)
        async let far = grid(for: box.grown(by: 15_000), resolution: 60)
        return Terrain(detail: try await near, surroundings: try await far)
    }

    /// Heights for a box, with cells no wider than `resolution` meters unless that makes more than `most` cells.
    public func grid(for box: GeoBox, resolution: Double, most: Int = 4_000_000) async throws -> HeightGrid {
        guard box.north > box.south, box.east > box.west else { throw Problem.nothingThere }
        let x0 = WebMap.x(box.west), x1 = WebMap.x(box.east), y0 = WebMap.y(box.north), y1 = WebMap.y(box.south)
        let across = WebMap.around * cos((box.south + box.north) / 2 * .pi / 180)
        var zoom = 0
        while zoom < Self.deepest, across / Double(Self.tileSize << zoom) > resolution { zoom += 1 }
        func pixels(_ z: Int) -> (left: Int, top: Int, columns: Int, rows: Int) {
            let wide = Double(Self.tileSize << z)
            let left = Int((x0 * wide).rounded(.down)), top = Int((y0 * wide).rounded(.down))
            return (left, top, max(2, Int((x1 * wide).rounded(.up)) - left), max(2, Int((y1 * wide).rounded(.up)) - top))
        }
        while zoom > 0, case let p = pixels(zoom), p.columns * p.rows > most { zoom -= 1 }
        let area = pixels(zoom), n = Self.tileSize
        guard area.columns * area.rows <= most else { throw Problem.tooBig }

        var wanted: [Key] = []
        for y in (area.top / n)...((area.top + area.rows - 1) / n) {
            for x in (area.left / n)...((area.left + area.columns - 1) / n) { wanted.append(Key(z: zoom, x: x, y: y)) }
        }
        let tiles = try await load(wanted)
        guard !tiles.isEmpty else { throw Problem.nothingThere }

        var heights = [Float](repeating: 0, count: area.columns * area.rows)
        for r in 0..<area.rows {
            for c in 0..<area.columns {
                heights[r * area.columns + c] = Self.height(area.left + c, area.top + r, zoom, tiles)
            }
        }
        let wide = Double(n << zoom)
        return HeightGrid(columns: area.columns, rows: area.rows, heights: heights,
                          left: Double(area.left) / wide, top: Double(area.top) / wide, unit: 1 / wide)
    }

    /// The height of one pixel, from its own tile or, where that's missing, blended from a rougher one.
    private static func height(_ px: Int, _ py: Int, _ zoom: Int, _ tiles: [Key: HeightTile]) -> Float {
        let n = tileSize
        func texel(_ z: Int, _ x: Int, _ y: Int) -> Float? {
            guard x >= 0, y >= 0, let tile = tiles[Key(z: z, x: x / n, y: y / n)] else { return nil }
            return tile.heights[(y % n) * n + x % n]
        }
        if let exact = texel(zoom, px, py) { return exact }
        for z in stride(from: zoom - 1, through: 0, by: -1) {
            let shrink = Double(1 << (zoom - z))
            let x = (Double(px) + 0.5) / shrink - 0.5, y = (Double(py) + 0.5) / shrink - 0.5
            let home = (x: Int((Double(px) + 0.5) / shrink), y: Int((Double(py) + 0.5) / shrink))
            guard let middle = texel(z, home.x, home.y) else { continue }
            let x0 = Int(x.rounded(.down)), y0 = Int(y.rounded(.down))
            let fx = Float(x - Double(x0)), fy = Float(y - Double(y0))
            let a = texel(z, x0, y0) ?? middle, b = texel(z, x0 + 1, y0) ?? middle
            let c = texel(z, x0, y0 + 1) ?? middle, d = texel(z, x0 + 1, y0 + 1) ?? middle
            return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
        }
        return 0
    }

    /// Loads tiles, swapping each missing one for the closest rougher one that covers it.
    private func load(_ wanted: [Key]) async throws -> [Key: HeightTile] {
        var found: [Key: HeightTile] = [:]
        var next = Set(wanted)
        while !next.isEmpty {
            var missing = Set<Key>()
            let batch = Array(next)
            try await withThrowingTaskGroup(of: (Key, HeightTile?).self) { group in
                var sent = 0
                func send() {
                    guard sent < batch.count else { return }
                    let key = batch[sent]
                    sent += 1
                    group.addTask { (key, try await tile(key)) }
                }
                for _ in 0..<8 { send() }
                while let (key, tile) = try await group.next() {
                    if let tile { found[key] = tile } else if key.z > 0 {
                        missing.insert(Key(z: key.z - 1, x: key.x / 2, y: key.y / 2))
                    }
                    send()
                }
            }
            next = missing.filter { found[$0] == nil }
        }
        return found
    }

    /// One tile, or nil when Mapterhorn has none there.
    private func tile(_ key: Key) async throws -> HeightTile? {
        let file = cache.appendingPathComponent("\(key.z)/\(key.x)/\(key.y).webp")
        let gone = file.appendingPathExtension("none")
        if let data = try? Data(contentsOf: file), let tile = HeightTile(data), tile.size == Self.tileSize { return tile }
        let noted = (try? FileManager.default.attributesOfItem(atPath: gone.path))?[.modificationDate] as? Date
        if let noted, Date().timeIntervalSince(noted) < Self.recheck { return nil }

        let data: Data, status: Int
        do {
            (data, status) = try await fetch(URL(string: "https://tiles.mapterhorn.com/\(key.z)/\(key.x)/\(key.y).webp")!)
        } catch {
            try Task.checkCancellation()
            // Offline with an old note that nothing is there: still the best answer available.
            if noted != nil { return nil }
            throw Problem.unreachable
        }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if status == 404 || status == 204 {
            try? Data().write(to: gone)
            return nil
        }
        guard status == 200, let tile = HeightTile(data), tile.size == Self.tileSize else { throw Problem.unreachable }
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.removeItem(at: gone)
        return tile
    }
}
