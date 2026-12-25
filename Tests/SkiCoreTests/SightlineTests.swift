import Foundation
import Testing
@testable import SkiCore

@Suite struct SightlineTests {
    /// Flat at 500 m with one round hill, 200 m high and 300 m wide, 1 km north of the middle.
    let hill = HeightGrid(latitude: 46, longitude: -74, columns: 500, rows: 500, cellSize: 10) { e, n in
        500 + 200 * max(0, 1 - ((e * e + (n - 1000) * (n - 1000)).squareRoot() / 300))
    }
    let middle = Coordinate(46, -74)
    func north(_ meters: Double, east: Double = 0) -> Coordinate {
        Coordinate(46 + meters / Geo.metersPerDegree, -74 + east / (Geo.metersPerDegree * cos(46 * .pi / 180)))
    }

    @Test func bearingDistanceAndAngle() {
        let s = Sightline(from: middle, altitude: 502, to: north(1000), height: 700, ground: hill)
        #expect(s.bearing < 0.1 || s.bearing > 359.9)
        #expect(abs(s.distance - 1000) < 1)
        #expect(abs(s.angle - atan(0.198) * 180 / .pi) < 0.05)
        #expect(!s.isHidden)
        let east = Sightline(from: middle, altitude: 502, to: north(0, east: 1000), height: 402, ground: hill)
        #expect(abs(east.bearing - 90) < 0.1)
        #expect(abs(east.angle + 5.71) < 0.05)
    }

    @Test func aHillHidesWhatIsBehindIt() {
        #expect(Sightline(from: middle, altitude: 502, to: north(2000), height: 510, ground: hill).isHidden)
        // Tall enough to stick out over the top.
        #expect(!Sightline(from: middle, altitude: 502, to: north(2000), height: 1000, ground: hill).isHidden)
        // Off to the side of it.
        #expect(!Sightline(from: middle, altitude: 502, to: north(2000, east: 1500), height: 510, ground: hill).isHidden)
    }

    @Test func theEarthCurves() {
        // 10 km away, about 7.8 m before the air bends light back.
        #expect(abs(Sightline.drop(10_000) - 6.83) < 0.05)
        let s = Sightline(from: middle, altitude: 100, to: north(30_000), height: 100) { _, _ in nil }
        #expect(s.angle < -0.1)
        #expect(!s.isHidden)
    }

    @Test func aTrailIsNamedWhereItShows() throws {
        // Runs from behind the hill, over its top and down the near side.
        let path = Swift.stride(from: 1400.0, through: 750, by: -50).map { north($0) }
        let best = try #require(Sightline.best(of: path, from: middle, altitude: 502) { hill.height(latitude: $0, longitude: $1) })
        #expect(best.line.distance < 1010)
        #expect(Sightline.best(of: [north(1500), north(1600)], from: middle, altitude: 502) { hill.height(latitude: $0, longitude: $1) } == nil)
    }

    @Test func eyesFollowTheGroundUnlessOnALift() {
        #expect(Sightline.eye(ground: 500, reported: 507) == 502)
        #expect(Sightline.eye(ground: 500, reported: nil) == 502)
        #expect(Sightline.eye(ground: 500, reported: 530) == 530)
        #expect(Sightline.eye(ground: 500, reported: 4000) == 502)
    }

    @Test func skylineFindsTheHill() throws {
        let s = Skyline(from: middle, altitude: 502, ground: { hill.height(latitude: $0, longitude: $1) })
        #expect(abs(try #require(s.angle(at: 0)) - 11.2) < 0.4)
        #expect(abs(try #require(s.angle(at: 360)) - 11.2) < 0.4)
        #expect(try #require(s.angle(at: 90)) < 0)
        // The nearest band stops before the hill starts.
        #expect(s.bands[0][0] < 0)
        #expect(s.bands[3].allSatisfy { $0.isNaN || $0 < 0 })
    }
}

@Suite struct AimTests {
    @Test func whatYouLookAtIsInTheMiddle() throws {
        for bearing in [0.0, 45, 200, 359] {
            let p = try #require(Aim(bearing: bearing, angle: 12).point(bearing: bearing, angle: 12, focal: 600))
            #expect(abs(p.x) < 0.001 && abs(p.y) < 0.001)
        }
    }

    @Test func rightIsRightAndUpIsUp() throws {
        let aim = Aim(bearing: 350, angle: 0)
        let right = try #require(aim.point(bearing: 5, angle: 0, focal: 600))
        #expect(abs(right.x - 600 * tan(15 * .pi / 180)) < 0.01)
        #expect(abs(right.y) < 0.001)
        #expect(try #require(aim.point(bearing: 350, angle: 10, focal: 600)).y < -100)
        #expect(aim.point(bearing: 170, angle: 0, focal: 600) == nil)
    }

    @Test func turning() {
        let a = Aim(bearing: 350, angle: 8).turned(by: 25)
        #expect(abs(a.bearing - 15) < 0.001)
        #expect(abs(a.angle - 8) < 0.001)
        #expect(abs((a.right * a.forward).sum()) < 1e-9)
    }
}

@Suite struct NameLayoutTests {
    let area = CGRect(x: 0, y: 0, width: 400, height: 800)
    func name(_ id: Int, _ x: Double, _ y: Double, rank: Double = 0, wide: Double = 120) -> NameLayout.Name {
        .init(id: id, anchor: CGPoint(x: x, y: y), size: CGSize(width: wide, height: 40), rank: rank)
    }

    @Test func namesNeverOverlap() {
        let many = (0..<40).map { name($0, Double($0 * 53 % 400), 300 + Double($0 * 31 % 120), rank: Double($0)) }
        let placed = NameLayout.place(many, in: area, most: 40)
        #expect(placed.count > 6)
        for (i, a) in placed.enumerated() {
            #expect(area.contains(a.frame))
            for b in placed[(i + 1)...] { #expect(!a.frame.intersects(b.frame)) }
        }
    }

    @Test func importantOnesGetTheBestPlace() throws {
        let placed = NameLayout.place([name(1, 200, 400, rank: 5), name(2, 205, 400, rank: 1)], in: area)
        #expect(placed.map(\.id) == [2, 1])
        #expect(placed[0].frame.maxY == 380)
        #expect(placed[1].frame.maxY < placed[0].frame.minY)
    }

    @Test func neverCoversASpotThatHasAName() throws {
        // The second belongs lower down, so its usual place would be right on top of the first one's spot.
        let placed = NameLayout.place([name(1, 200, 400, rank: 0), name(2, 210, 440, rank: 1)], in: area)
        #expect(placed.count == 2)
        #expect(!placed[1].frame.contains(CGPoint(x: 200, y: 400)))
    }

    @Test func staysOnScreen() {
        #expect(NameLayout.place([name(1, 5, 400)], in: area).first?.frame.minX == 0)
        #expect(NameLayout.place([name(1, 200, 30)], in: area).isEmpty)
        #expect(NameLayout.place([name(1, 200, 400, wide: 500)], in: area).isEmpty)
    }
}
