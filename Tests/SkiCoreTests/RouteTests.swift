import Foundation
import Testing
@testable import SkiCore

@Suite struct RouteTests {
    /// Meters east and north on a hill that rises to the north, 1 meter for every 5.
    private func spot(_ east: Double, _ north: Double) -> Coordinate { Coordinate(46 + north / 111_195, -74 + east / (111_195 * cos(46 * .pi / 180))) }
    private func height(_ lat: Double, _ lon: Double) -> Double? { (lat - 46) * 111_195 / 5 }
    private func trail(_ id: Int, _ name: String, _ difficulty: Difficulty, _ path: [Coordinate]) -> Trail {
        Trail(id: id, name: name, difficulty: difficulty, path: path, isArea: false, gladed: false, lit: false)
    }

    /// A lift in the middle, a black trail straight down, and a green one going around it.
    private var map: ResortMap {
        get throws {
            func place(_ c: Coordinate) -> [String: Double] { ["lat": c.latitude, "lon": c.longitude] }
            func way(_ id: Int, _ tags: [String: String], _ path: [Coordinate]) -> [String: Any] { ["type": "way", "id": id, "tags": tags, "geometry": path.map(place)] }
            let all: [[String: Any]] = [
                way(1, ["piste:type": "downhill", "piste:difficulty": "advanced", "name": "Straight"], [spot(0, 1000), spot(0, 0)]),
                way(2, ["piste:type": "downhill", "piste:difficulty": "easy", "name": "Around"], [spot(0, 1000), spot(300, 800), spot(300, 200), spot(0, 0)]),
                way(3, ["aerialway": "chair_lift", "name": "Chair"], [spot(-60, 0), spot(-60, 1000)]),
            ]
            return try ResortMap(overpass: JSONSerialization.data(withJSONObject: ["elements": all]), language: "en")
        }
    }
    private func long(_ path: [Coordinate]) -> Double { SavedItem(name: "", shape: .route, path: path).length }
    private func east(_ c: Coordinate) -> Double { (c.longitude + 74) * 111_195 * cos(46 * .pi / 180) }

    @Test func downTheTrailAndUpTheLift() throws {
        let router = TrailRouter(map: try map, height: height)
        let down = try #require(router.way(from: spot(5, 990), to: spot(5, 10)))
        #expect(abs(long(down) - 980) < 40)
        let up = try #require(router.way(from: spot(5, 10), to: spot(5, 990)))
        // By the chair, which is 60 meters to the west, and not on foot.
        #expect(up.contains { abs(east($0) + 60) < 2 })
    }

    @Test func saysWhatItFollows() throws {
        let map = try map, router = TrailRouter(map: map, height: height)
        let lap = try #require(router.way(from: spot(5, 10), to: spot(5, 990))) + #require(router.way(from: spot(5, 990), to: spot(5, 10), avoidingBlack: true))
        #expect(router.stretches(of: lap) == [.lift(3), .trail(2)])
    }

    @Test func staysOffBlackTrailsWhenAsked() throws {
        let router = TrailRouter(map: try map, height: height)
        let easy = try #require(router.way(from: spot(5, 990), to: spot(5, 10), avoidingBlack: true))
        #expect(easy.contains { east($0) > 250 })
    }

    @Test func nothingFarFromTrails() throws {
        let router = TrailRouter(map: try map, height: height)
        #expect(router.way(from: spot(3000, 3000), to: spot(0, 0)) == nil)
        #expect(router.snapped(spot(40, 500)).map { abs(east($0)) < 1 } == true)
        #expect(router.snapped(spot(3000, 500)) == nil)
    }

    @Test func movingAPointChangesOnlyItsNeighbors() {
        var d = RouteDraft()
        [spot(0, 0), spot(100, 0), spot(200, 0), spot(300, 0)].forEach { d.add($0) }
        #expect(abs(long(d.path) - 300) < 0.5)
        d.move(1, to: spot(100, 50))
        #expect(d.points.count == 4 && d.path.count == 4 && d.path[1] == spot(100, 50))
        d.remove(1)
        #expect(d.path == [spot(0, 0), spot(200, 0), spot(300, 0)])
        d.remove(0)
        #expect(d.path == [spot(200, 0), spot(300, 0)])
        d.remove(1)
        #expect(d.path == [spot(200, 0)])
    }

    @Test func thereAndBackAndAround() {
        var d = RouteDraft()
        [spot(0, 0), spot(100, 0), spot(100, 100)].forEach { d.add($0) }
        var loop = d
        loop.close()
        #expect(loop.path.first == loop.path.last && loop.points.count == 4)
        d.returnTheSameWay()
        #expect(abs(long(d.path) - 400) < 0.5 && d.path.first == d.path.last)
        d.reverse()
        #expect(abs(d.distance(to: 2) - 200) < 0.5)
    }

    @Test func splittingKeepsTheLine() {
        var d = RouteDraft()
        [spot(0, 0), spot(100, 0)].forEach { d.add($0) }
        let i = d.split(after: 0)
        #expect(i == 1 && d.points.count == 3 && abs(long(d.path) - 100) < 0.5 && abs(d.distance(to: 1) - 50) < 0.5)
    }

    @Test func aFinishedLineKeepsItsShape() {
        // A gentle curve recorded in many small steps.
        let path = (0...100).map { spot(Double($0) * 5, sin(Double($0) / 100 * .pi) * 120) }
        let d = RouteDraft(path: path)
        #expect(d.path == path)
        #expect((3...8).contains(d.points.count))
    }
}
