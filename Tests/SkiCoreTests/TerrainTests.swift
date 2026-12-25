import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SkiCore

private func grid(_ size: Int = 101, cell: Double = 10, latitude: Double = 46.2, _ height: (Double, Double) -> Double) -> HeightGrid {
    HeightGrid(latitude: latitude, longitude: -74.55, columns: size, rows: size, cellSize: cell, height: height)
}

/// 2026-12-22 at an hour on the clock in eastern Canada.
private func december(_ hour: Double) -> Date { Date(timeIntervalSince1970: 1_797_897_600 + (hour + 5) * 3600) }
private let eastern = TimeZone(secondsFromGMT: -5 * 3600)!

@Suite struct HeightGridTests {
    @Test func looksUpHeights() throws {
        let g = grid { east, north in 500 + east * 0.1 + north * 0.2 }
        #expect(abs(g.cellSize - 10) < 0.01)
        let middle = try #require(g.height(latitude: 46.2, longitude: -74.55))
        #expect(abs(middle - 500) < 0.1)
        // 200 m north and 100 m east.
        let across = 111_195 * cos(46.2 * .pi / 180)
        let up = try #require(g.height(latitude: 46.2 + 200 / 111_195, longitude: -74.55 + 100 / across))
        #expect(abs(up - 550) < 0.5)
        #expect(g.height(latitude: 47, longitude: -74.55) == nil)
        #expect(g.bounds.north > 46.2 && g.bounds.south < 46.2)
        let c = g.coordinate(column: 50, row: 50)
        #expect(abs(c.latitude - 46.2) < 1e-6 && abs(c.longitude + 74.55) < 1e-6)
    }
}

@Suite struct ShapeTests {
    @Test(arguments: [(0.0, 20.0), (90, 35), (180, 45), (225, 12), (315, 62)]) func planes(_ facing: Double, _ degrees: Double) {
        // Facing means the way you'd slide, so the ground rises the other way.
        let a = facing * .pi / 180, rise = tan(degrees * .pi / 180)
        let t = Terrain(detail: grid(41) { east, north in 1000 - (east * sin(a) + north * cos(a)) * rise })
        let slope = t.overlay(.steepness).values, aspect = t.overlay(.aspect).values
        // Every cell, so the edges are checked too.
        #expect(slope.allSatisfy { abs(Double($0) - degrees) < 0.1 })
        #expect(aspect.allSatisfy { Geo.turn(Double($0), facing) < 0.5 })
        #expect(t.overlay(.gulliesAndRidges).values.allSatisfy { abs($0) < 0.02 })
    }

    @Test func cone() throws {
        let t = Terrain(detail: grid { east, north in 2000 - hypot(east, north) * tan(30 * .pi / 180) })
        let slope = t.overlay(.steepness), aspect = t.overlay(.aspect), w = 101
        for (c, r, facing) in [(80, 50, 90.0), (20, 50, 270), (50, 20, 0), (50, 80, 180), (75, 75, 135)] {
            #expect(abs(slope.values[r * w + c] - 30) < 0.3)
            #expect(Geo.turn(Double(aspect.values[r * w + c]), facing) < 1.5)
        }
    }

    @Test func gulliesAreBelowAndRidgesAbove() {
        let ridge = Terrain(detail: grid { east, _ in 1000 - abs(east) * 0.7 }).overlay(.gulliesAndRidges).values
        let gully = Terrain(detail: grid { east, _ in 1000 + abs(east) * 0.7 }).overlay(.gulliesAndRidges).values
        #expect(ridge[50 * 101 + 50] > 0.6 && gully[50 * 101 + 50] < -0.6)
        #expect(abs(ridge[50 * 101 + 80]) < 0.05)
    }

    @Test func flatsAndCliffs() {
        // Flat, then an 80 m cliff, then flat again.
        let t = Terrain(detail: grid { _, north in north > 10 ? 1080 : north < -30 ? 1000 : 1000 + (north + 30) * 2 })
        let flat = t.overlay(.flatAreas).values, extreme = t.overlay(.extremeTerrain).values, w = 101
        #expect(flat[10 * w + 50] < 0.1 && flat[51 * w + 50].isNaN)
        #expect(extreme[51 * w + 50] > 0.7 && extreme[10 * w + 50] == 0)
    }

    @Test func steepnessBands() {
        func c(_ x: Float) -> OverlayColor { TerrainLayer.steepness.color(for: x) }
        #expect(c(10) == .clear)
        #expect(c(20).green > c(20).red && c(20).green > c(20).blue)
        #expect(c(27).red > 200 && c(27).green > 180)
        #expect(c(39).red > 180 && c(39).green < 80)
        #expect(c(59).blue > c(59).red)
        #expect(c(70).red < 20 && c(70).blue < 20)
        #expect(TerrainLayer.releaseAngles.color(for: 25) == .clear)
        #expect(TerrainLayer.releaseAngles.color(for: 38).alpha > 0)
        #expect(TerrainLayer.windLoading(from: 0, speed: 11).color(for: .nan) == .clear)
    }
}

@Suite struct SunTests {
    /// The worked example in NREL's Solar Position Algorithm report: 17 October 2003, 12:30:30, seven hours
    /// behind GMT. Zenith 50.11162°, azimuth 194.34024°.
    @Test func matchesPublishedPosition() {
        let sun = SunPosition(at: Date(timeIntervalSince1970: 1_066_419_030), latitude: 39.742476, longitude: -105.1786)
        #expect(abs(sun.elevation - (90 - 50.11162)) < 0.03)
        #expect(abs(sun.azimuth - 194.34024) < 0.03)
    }

    @Test func noonAndNight() {
        let noon = SunPosition.solarNoon(near: december(9), longitude: -74.55)
        // Tremblant is almost on its time zone's middle, and sundials run about 1.5 minutes ahead of clocks on this date.
        #expect(abs(noon.timeIntervalSince(december(11.94))) < 120)
        let high = SunPosition(at: noon, latitude: 46.2, longitude: -74.55)
        #expect(abs(high.azimuth - 180) < 0.1)
        #expect(abs(high.elevation - (90 - 46.2 - 23.43)) < 0.1)
        #expect(SunPosition(at: december(0), latitude: 46.2, longitude: -74.55).elevation < -50)
        #expect(SunPosition(at: december(9), latitude: 46.2, longitude: -74.55).azimuth < 180)
    }

    /// An east-west ridge 300 m high, with flat valleys either side.
    private var ridge: Terrain { Terrain(detail: grid(201) { _, north in 1000 + max(0, 300 - abs(north) * 1.2) }) }

    @Test func ridgeShadesTheValleyBehindIt() {
        // At noon in December the sun is 20.4° up in the south, so the 300 m crest throws a shadow 807 m long.
        let noon = SunPosition.solarNoon(near: december(12), longitude: -74.55)
        let light = ridge.overlay(.sunlight(noon)).values, w = 201
        func at(north: Double) -> Float { light[(100 - Int(north / 10)) * w + 100] }
        #expect(at(north: 100) < 0 && at(north: 500) < 0 && at(north: 780) < 0)
        #expect(at(north: 840) > 0 && at(north: -500) > 0)
        #expect(at(north: -100) > at(north: -500))
        #expect(ridge.overlay(.sunlight(december(22))).values.allSatisfy { $0 < 0 })
    }

    @Test func farMountainShadesFromOutsideTheGrid() {
        // A 2 km wall 9 km to the south, seen only by the rougher grid.
        let near = grid(101) { _, _ in 1000 }
        let far = grid(501, cell: 60) { _, north in north < -8700 && north > -9300 ? 5000 : 1000 }
        let noon = SunPosition.solarNoon(near: december(12), longitude: -74.55)
        #expect(Terrain(detail: near).overlay(.sunlight(noon)).values.allSatisfy { $0 > 0 })
        #expect(Terrain(detail: near, surroundings: far).overlay(.sunlight(noon)).values.allSatisfy { $0 < 0 })
    }

    @Test func earthCurvesAway() {
        // 14 km off, a wall whose top is just above the line to the sun if the earth were flat. The curve hides 15 m of it.
        let near = grid(51) { _, _ in 0 }
        let noon = SunPosition.solarNoon(near: december(12), longitude: -74.55)
        let up = tan(SunPosition(at: noon, latitude: 46.2, longitude: -74.55).elevation * .pi / 180)
        func wall(_ extra: Double) -> Terrain {
            Terrain(detail: near, surroundings: grid(501, cell: 60) { _, north in north < -13_970 && north > -14_600 ? 14_000 * up + extra : 0 })
        }
        let middle = 25 * 51 + 25
        #expect(wall(0).overlay(.sunlight(noon)).values[middle] > 0)
        #expect(wall(60).overlay(.sunlight(noon)).values[middle] < 0)
    }

    @Test func eastFacesGetSunFirst() {
        // A north-south ridge.
        let t = Terrain(detail: grid(201) { east, _ in 1000 + max(0, 300 - abs(east) * 0.8) })
        let first = t.overlay(.firstSun(december(12), eastern)).values, w = 201
        let eastFace = first[100 * w + 115], westFace = first[100 * w + 85]
        #expect(eastFace < 8.2 && westFace > 9.5 && westFace <= 13)
    }

    @Test func northFacesKeepTheirSnow() {
        let kept = ridge.overlay(.snowPreservation(december(12))), w = 201
        let north = kept.values[(100 - 12) * w + 100], south = kept.values[(100 + 12) * w + 100]
        #expect(north < 0.05 && south > 1.5)
        let good = kept.color(for: north), poor = kept.color(for: south)
        #expect(good.green > good.red && poor.red > poor.green)
    }

    @Test func afternoonSunCountsMore() {
        // Flat open ground, added up by hand: every 20 minutes until 3 hours after solar noon.
        let t = Terrain(detail: grid(5) { _, _ in 1000 })
        let noon = SunPosition.solarNoon(near: december(12), longitude: -74.55)
        var even = 0.0, weighted = 0.0
        for k in -30...9 {
            let sun = SunPosition(at: noon.addingTimeInterval(Double(k) * 1200), latitude: 46.2, longitude: -74.55)
            guard sun.elevation >= 3 else { continue }
            let hit = sin(sun.elevation * .pi / 180) * SunPosition.clearSky(sun.elevation) / 3
            even += hit
            weighted += hit * (k > 0 ? 1.25 : 1)
        }
        let got = Double(t.overlay(.snowPreservation(december(12))).values[12])
        #expect(abs(got - weighted) < 0.01 && got > even * 1.05)
    }
}

@Suite struct WindTests {
    @Test func leeSideLoadsAndWindwardIsStripped() {
        // An east-west ridge with 35° sides, and wind from the north.
        let t = Terrain(detail: grid(121) { _, north in 1000 + max(0, 280 - abs(north) * 0.7) }), w = 121
        let v = t.overlay(.windLoading(from: 0, speed: 11)).values
        func at(north: Double) -> Float { v[(60 - Int(north / 10)) * w + 60] }
        #expect(at(north: -60) > 0.6)
        #expect(at(north: 60) < -0.4)
        // Deepest just past the crest.
        #expect(at(north: -40) >= at(north: -300))
        // The other way round when the wind turns.
        let turned = t.overlay(.windLoading(from: 180, speed: 11)).values
        #expect(turned[(60 - 6) * w + 60] > 0.6 && turned[(60 + 6) * w + 60] < -0.4)
        // Too gentle to move snow, and nothing on the flat.
        #expect(t.overlay(.windLoading(from: 0, speed: 3)).values.allSatisfy { $0.isNaN || $0 == 0 })
        #expect(at(north: 550).isNaN)
    }

    @Test func strongerWindMovesMore() {
        let t = Terrain(detail: grid(121) { _, north in 1000 + max(0, 200 - abs(north) * 0.5) })
        let i = (60 + 10) * 121 + 60
        #expect(t.overlay(.windLoading(from: 0, speed: 11)).values[i] > t.overlay(.windLoading(from: 0, speed: 7)).values[i])
    }
}

@Suite struct TileTests {
    /// Writes heights the way Mapterhorn does, as a PNG.
    static func tile(_ size: Int, _ height: (Int, Int) -> Double) -> Data {
        var pixels = [UInt8](repeating: 255, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let v = Int(((height(x, y) + 32_768) * 256).rounded()), i = (y * size + x) * 4
                pixels[i] = UInt8(v >> 16 & 255); pixels[i + 1] = UInt8(v >> 8 & 255); pixels[i + 2] = UInt8(v & 255)
            }
        }
        let image = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                            provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let out = NSMutableData()
        let file = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(file, image, nil)
        CGImageDestinationFinalize(file)
        return out as Data
    }

    @Test func decodesHeights() throws {
        let t = try #require(HeightTile(Self.tile(8) { x, y in Double(x) * 100 - 50 + Double(y) / 4 }))
        #expect(t.size == 8)
        #expect(t.heights[0] == -50 && t.heights[7] == 650 && t.heights[2 * 8 + 3] == 250.5)
        #expect(HeightTile(Data("not a picture".utf8)) == nil)
    }

    /// Pretend tiles where height depends only on the place, at zoom 13 and rougher except one missing tile.
    actor Server {
        var asked = 0
        var online = true
        func off() { online = false }
        func get(_ url: URL) throws -> (Data, Int) {
            guard online else { throw URLError(.notConnectedToInternet) }
            asked += 1
            let parts = url.deletingPathExtension().pathComponents.compactMap(Int.init)
            let (z, x, y) = (parts[0], parts[1], parts[2])
            if z == 13, x % 2 == 0 { return (Data(), 404) }
            let wide = Double(512 << z)
            return (TileTests.tile(512) { px, py in
                // 1 m every 10 pixels of zoom 13, both ways.
                let east = (Double(x * 512 + px) + 0.5) / wide - 0.29, south = (Double(y * 512 + py) + 0.5) / wide - 0.35
                return (east + south) * 512 * 8192 / 10
            }, 200)
        }
    }

    @Test func stitchesFallsBackAndWorksOffline() async throws {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: cache) }
        let server = Server()
        let loader = TerrainLoader(cache: cache) { try await server.get($0) }
        // About 7 km wide, so it takes in tiles that exist and tiles that don't.
        let box = GeoBox(south: 46.19, west: -74.62, north: 46.22, east: -74.53)
        let g = try await loader.grid(for: box, resolution: 7)
        #expect(g.cellSize <= 7 && g.cellSize > 3)
        #expect(g.bounds.south <= box.south && g.bounds.north >= box.north && g.bounds.west <= box.west && g.bounds.east >= box.east)
        var worst = 0.0
        for r in stride(from: 0, to: g.rows, by: 7) {
            for c in 0..<g.columns {
                let x = g.left + (Double(c) + 0.5) * g.unit - 0.29, y = g.top + (Double(r) + 0.5) * g.unit - 0.35
                let real = (x + y) * 512 * 8192 / 10
                worst = max(worst, abs(Double(g.heights[r * g.columns + c]) - real))
            }
        }
        #expect(worst < 0.15)

        let before = await server.asked
        await server.off()
        let again = try await loader.grid(for: box, resolution: 7)
        #expect(again.heights == g.heights)
        #expect(await server.asked == before)
        await #expect(throws: TerrainLoader.Problem.self) {
            try await loader.grid(for: GeoBox(south: 10, west: 10, north: 10.05, east: 10.05), resolution: 7)
        }
    }
}

@Suite struct OverlayImageTests {
    @Test func drawsNorthUp() throws {
        // Steep in the northwest corner only.
        let t = Terrain(detail: grid(40) { east, north in east < 0 && north > 0 ? north * 1.5 : 0 })
        let o = t.overlay(.steepness), pixels = o.pixels()
        func alpha(_ c: Int, _ r: Int) -> UInt8 { pixels[(r * 40 + c) * 4 + 3] }
        #expect(alpha(5, 5) > 0 && alpha(35, 5) == 0 && alpha(5, 35) == 0)
        let image = try #require(o.image())
        #expect(image.width == 40 && image.height == 40)
        let steep = t.detail.coordinate(column: 5, row: 5)
        let value = try #require(o.value(latitude: steep.latitude, longitude: steep.longitude))
        #expect(value > 50)
        #expect(o.value(latitude: 0, longitude: 0) == nil)
    }
}
