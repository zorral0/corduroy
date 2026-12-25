import Foundation

/// What covers the ground, at 10 m: where the forest is, and the lakes.
/// From ESA WorldCover 2021 (CC BY 4.0). Wherever it's shown, credit "© ESA WorldCover".
public struct LandCover: Sendable {
    public enum Kind: Sendable { case open, forest, water, built }

    let columns, rows: Int
    /// The top left corner, and degrees per cell.
    let north, west, step: Double
    let classes: [UInt8]

    public func kind(latitude: Double, longitude: Double) -> Kind {
        switch at(Int(((longitude - west) / step).rounded(.down)), Int(((north - latitude) / step).rounded(.down))) {
        case 10: .forest
        case 80: .water
        case 50: .built
        default: .open
        }
    }

    /// How wooded a place is, 0...1, blended between cells so the edge of a forest isn't a staircase.
    public func forest(latitude: Double, longitude: Double) -> Double {
        let x = (longitude - west) / step - 0.5, y = (north - latitude) / step - 0.5
        let c = Int(x.rounded(.down)), r = Int(y.rounded(.down)), fx = x - Double(c), fy = y - Double(r)
        func tree(_ c: Int, _ r: Int) -> Double { at(c, r) == 10 ? 1 : 0 }
        return (tree(c, r) * (1 - fx) + tree(c + 1, r) * fx) * (1 - fy) + (tree(c, r + 1) * (1 - fx) + tree(c + 1, r + 1) * fx) * fy
    }

    private func at(_ c: Int, _ r: Int) -> UInt8 {
        guard c >= 0, r >= 0, c < columns, r < rows else { return 0 }
        return classes[r * columns + c]
    }
}

/// Reads just the squares it needs out of WorldCover's very large pictures, and keeps them.
public struct LandCoverLoader: Sendable {
    public enum Problem: Error {
        case unreachable, unreadable, tooBig
        /// There's no picture there, which is how the open sea is left out.
        case nothingThere
    }
    public typealias Fetch = @Sendable (URL, Range<Int>) async throws -> Data

    static let cell = 1.0 / 12_000
    static let side = 36_000
    static let tile = 1024

    public let cache: URL
    private let fetch: Fetch

    public init(cache: URL, fetch: Fetch? = nil) {
        self.cache = cache
        self.fetch = fetch ?? { url, bytes in
            var request = URLRequest(url: url, timeoutInterval: 30)
            request.setValue("Corduroy/0.1", forHTTPHeaderField: "User-Agent")
            request.setValue("bytes=\(bytes.lowerBound)-\(bytes.upperBound - 1)", forHTTPHeaderField: "Range")
            let (data, answer) = try await URLSession.shared.data(for: request)
            switch (answer as? HTTPURLResponse)?.statusCode {
            case 206: return data
            case 403, 404: throw Problem.nothingThere
            default: throw Problem.unreachable
            }
        }
    }

    public func cover(for box: GeoBox) async throws -> LandCover {
        // Counted in cells from the northwest corner of the world.
        let left = Int(((box.west + 180) / Self.cell).rounded(.down)), right = Int(((box.east + 180) / Self.cell).rounded(.up))
        let top = Int(((90 - box.north) / Self.cell).rounded(.down)), bottom = Int(((90 - box.south) / Self.cell).rounded(.up))
        let columns = right - left, rows = bottom - top
        guard columns > 0, rows > 0, columns * rows <= 16_000_000 else { throw Problem.tooBig }
        var classes = [UInt8](repeating: 0, count: columns * rows)
        // Each picture covers three degrees, and is cut into squares of its own.
        for py in (top / Self.side)...((bottom - 1) / Self.side) {
            for px in (left / Self.side)...((right - 1) / Self.side) {
                let x0 = max(left, px * Self.side) - px * Self.side, x1 = min(right, (px + 1) * Self.side) - px * Self.side
                let y0 = max(top, py * Self.side) - py * Self.side, y1 = min(bottom, (py + 1) * Self.side) - py * Self.side
                for ty in (y0 / Self.tile)...((y1 - 1) / Self.tile) {
                    for tx in (x0 / Self.tile)...((x1 - 1) / Self.tile) {
                        guard let square = try await square(picture: (px, py), tx, ty) else { continue }
                        for y in max(y0, ty * Self.tile)..<min(y1, (ty + 1) * Self.tile) {
                            let out = (y + py * Self.side - top) * columns - left + px * Self.side
                            for x in max(x0, tx * Self.tile)..<min(x1, (tx + 1) * Self.tile) {
                                classes[out + x] = square[(y - ty * Self.tile) * Self.tile + x - tx * Self.tile]
                            }
                        }
                    }
                }
            }
        }
        return LandCover(columns: columns, rows: rows, north: 90 - Double(top) * Self.cell, west: Double(left) * Self.cell - 180, step: Self.cell, classes: classes)
    }

    static func name(_ px: Int, _ py: Int) -> String {
        let south = 90 - (py + 1) * 3, west = px * 3 - 180
        return (south < 0 ? "S" : "N") + String(format: "%02d", abs(south)) + (west < 0 ? "W" : "E") + String(format: "%03d", abs(west))
    }

    private func square(picture: (Int, Int), _ tx: Int, _ ty: Int) async throws -> [UInt8]? {
        let name = Self.name(picture.0, picture.1), file = cache.appending(path: "\(name)-\(tx)-\(ty)")
        let packed: Data
        if let kept = try? Data(contentsOf: file) { packed = kept } else {
            let url = URL(string: "https://esa-worldcover.s3.eu-central-1.amazonaws.com/v200/2021/map/ESA_WorldCover_10m_2021_v200_\(name)_Map.tif")!
            let index = cache.appending(path: "\(name)-index")
            let head: Data
            if let kept = try? Data(contentsOf: index) { head = kept } else {
                do { head = try await fetch(url, 0..<65_536) } catch Problem.nothingThere { return nil }
                try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
                try? head.write(to: index, options: .atomic)
            }
            guard let range = Self.find(tx + ty * ((Self.side + Self.tile - 1) / Self.tile), in: head) else { throw Problem.unreadable }
            guard !range.isEmpty else { return nil }
            packed = try await fetch(url, range)
            try? packed.write(to: file, options: .atomic)
        }
        // Two bytes of zlib header come before the part Apple's reader wants.
        guard packed.count > 6, let open = try? (packed.dropFirst(2) as NSData).decompressed(using: .zlib), open.length == Self.tile * Self.tile else {
            throw Problem.unreadable
        }
        return [UInt8](open as Data)
    }

    /// Where a square sits in the file, from the TIFF's own list.
    static func find(_ square: Int, in head: Data) -> Range<Int>? {
        let b = [UInt8](head)
        func number(_ at: Int, _ bytes: Int) -> Int? {
            guard at >= 0, at + bytes <= b.count else { return nil }
            return (0..<bytes).reduce(0) { $0 | Int(b[at + $1]) << (8 * $1) }
        }
        guard b.count > 8, b[0] == 0x49, b[1] == 0x49, number(2, 2) == 42, let list = number(4, 4), let count = number(list, 2) else { return nil }
        var offsets: Int?, lengths: Int?
        for i in 0..<count {
            let entry = list + 2 + i * 12
            guard let tag = number(entry, 2), let kind = number(entry + 2, 2), let value = number(entry + 8, 4) else { return nil }
            if tag == 324, kind == 4 { offsets = value }
            if tag == 325, kind == 4 { lengths = value }
        }
        guard let offsets, let lengths, let start = number(offsets + square * 4, 4), let length = number(lengths + square * 4, 4) else { return nil }
        return start..<(start + length)
    }
}
