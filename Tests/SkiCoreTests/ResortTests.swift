import Foundation
import Testing
@testable import SkiCore

@Suite struct ResortTests {
    /// Meters east and north of a point on a made-up hill, as Overpass writes places.
    private func place(_ east: Double, _ north: Double) -> [String: Double] {
        ["lat": 46 + north / 111_195, "lon": -74 + east / (111_195 * cos(46 * .pi / 180))]
    }
    private func way(_ id: Int, _ tags: [String: String], _ path: [(Double, Double)]) -> [String: Any] {
        ["type": "way", "id": id, "tags": tags, "geometry": path.map { place($0.0, $0.1) }]
    }
    private func trail(_ id: Int, _ name: String?, x: Double, more: [String: String] = [:]) -> [String: Any] {
        way(id, ["piste:type": "downhill", "piste:difficulty": "easy"].merging(more) { $1 }.merging(name.map { ["name": $0] } ?? [:]) { $1 }, [(x, 1000), (x, 500), (x, 0)])
    }
    private func land(_ id: Int, _ name: String, _ west: Double, _ east: Double) -> [String: Any] {
        way(id, ["landuse": "winter_sports", "name": name], [(west, -100), (east, -100), (east, 1100), (west, 1100), (west, -100)])
    }
    private func data(_ elements: [[String: Any]]) throws -> Data { try JSONSerialization.data(withJSONObject: ["elements": elements]) }
    private func read(_ elements: [[String: Any]], _ language: String = "en") throws -> ResortMap { try ResortMap(overpass: data(elements), language: language) }
    private func spot(_ east: Double, _ north: Double) -> Coordinate { let p = place(east, north); return Coordinate(p["lat"]!, p["lon"]!) }

    private var neighbors: [[String: Any]] {
        [land(90, "Little Club", 1900, 2300), land(91, "Big Mountain", -100, 700),
         trail(1, "One", x: 0), trail(2, "Two", x: 100), trail(3, "Three", x: 200), trail(4, "Four", x: 600), trail(5, "Members Only", x: 2000),
         way(10, ["aerialway": "chair_lift", "name": "Big Chair"], [(50, 0), (50, 1000)]),
         way(11, ["aerialway": "t-bar", "name": "Club Bar"], [(2050, 0), (2050, 1000)]),
         way(12, ["aerialway": "gondola", "name": "Town Gondola"], [(9000, 0), (9000, 1000)])]
    }

    @Test func namedForWhereMostTrailsAre() throws {
        let map = try read(neighbors)
        #expect(map.name == "Big Mountain")
        #expect(map.areas.map(\.name) == ["Big Mountain", "Little Club"])
        #expect(map.areas.map(\.trails) == [[1, 2, 3, 4], [5]])
    }

    @Test func nextDoorIsLeftOut() throws {
        let map = try read(neighbors)
        let big = map.resort(at: spot(100, 300)), club = map.resort(at: spot(2100, 1500))
        // Four is a separate corner of the same resort, so it stays.
        #expect(big.name == "Big Mountain" && big.trails.map(\.id) == [1, 2, 3, 4] && big.lifts.map(\.id) == [10])
        #expect(club.name == "Little Club" && club.trails.map(\.id) == [5] && club.lifts.map(\.id) == [11])
    }

    @Test func townGondolasAndDeadLiftsGo() throws {
        let map = try read(neighbors + [way(13, ["aerialway": "chair_lift", "name": "Old Chair", "abandoned": "yes"], [(0, 0), (0, 900)]),
                                        way(14, ["piste:type": "downhill", "name": "Speck"], [(0, 0), (1, 1)]),
                                        way(15, ["railway": "funicular", "name": "Funi"], [(100, 0), (100, 900)])])
        #expect(map.lifts.compactMap(\.name) == ["Big Chair", "Club Bar", "Funi"])
        #expect(!map.trails.contains { $0.name == "Speck" })
    }

    @Test func routesNameTheirPieces() throws {
        func route(_ id: Int, _ name: String, _ ids: [Int]) -> [String: Any] {
            ["type": "relation", "id": id, "tags": ["type": "route", "route": "piste", "piste:type": "downhill", "name": name],
             "members": ids.map { ["type": "way", "ref": $0, "role": "", "geometry": [place(5000, 0), place(5000, 400)]] }]
        }
        let map = try read([trail(1, nil, x: 0), trail(2, "Two", x: 100), trail(3, "Three", x: 200), trail(4, nil, x: 300),
                            route(50, "Long Way", [1, 99]), route(51, "The Whole South Side", [2, 3, 4])])
        #expect(map.trails.first { $0.id == 1 }?.name == "Long Way")
        // Shared with a road, so only the route says it's a trail.
        #expect(map.trails.first { $0.id == 99 }?.name == "Long Way")
        #expect(map.trails.first { $0.id == 4 }?.name == nil)
    }

    @Test func outlinesInSeveralPieces() throws {
        func side(_ a: (Double, Double), _ b: (Double, Double)) -> [String: Any] {
            ["type": "way", "ref": 1, "role": "outer", "geometry": [place(a.0, a.1), place(b.0, b.1)]]
        }
        let area: [String: Any] = ["type": "relation", "id": 7, "tags": ["type": "multipolygon", "landuse": "winter_sports", "name": "Pieced"],
                                   "members": [side((-50, -50), (50, -50)), side((50, 1050), (50, -50)), side((50, 1050), (-50, 1050)), side((-50, -50), (-50, 1050))]]
        #expect(try read([trail(1, "One", x: 0), trail(2, "Two", x: 100), area]).areas.first?.trails == [1])
    }

    @Test func namesInOtherLetters() throws {
        let hill = [trail(1, "ファミリーコース", x: 0, more: ["name:en": "Family"]), trail(2, "Duncan Haut", x: 50, more: ["name:en": "Upper Duncan"])]
        let english = try read(hill), japanese = try read(hill, "ja-JP")
        #expect(english.trails.map(\.name) == ["Family", "Duncan Haut"])
        #expect(english.trails.map(\.otherName) == ["ファミリーコース", "Upper Duncan"])
        #expect(japanese.trails.map(\.name) == ["ファミリーコース", "Duncan Haut"])
    }

    @Test func signsFollowTheCountry() {
        #expect(Signs(at: Coordinate(46.2, -74.6)) == .northAmerica)
        #expect(Signs(at: Coordinate(46.0, 7.7)) == .europe)
        #expect(Signs(at: Coordinate(42.9, 140.7)) == .japan)
        #expect(Signs(at: Coordinate(-45.0, 168.7)) == .northAmerica)
        #expect(Signs(at: Coordinate(-33.4, -70.3)) == .europe)
        #expect(Signs(at: Coordinate(37.6, 128.7)) == .northAmerica)
        #expect(Signs.allCases.map { $0.color(for: .easy) } == [.green, .blue, .green])
        #expect(Signs.allCases.map { $0.color(for: .intermediate) } == [.blue, .red, .red])
        #expect(Signs.europe.shape(for: .intermediate) == .disc && Signs.northAmerica.shape(for: .expert) == .doubleDiamond)
    }

    @Test func hardestOfTwoRatings() throws {
        #expect(try read([trail(1, "Mixed", x: 0, more: ["piste:difficulty": "intermediate;advanced"])]).trails[0].difficulty == .advanced)
    }

    @Test func trailsTurnToFaceDownhill() throws {
        // The hill rises to the south, so these are all drawn from the bottom up.
        let map = try read([trail(1, "One", x: 0)]).facingDownhill { lat, _ in (46.1 - lat) * 20_000 }
        #expect(map.trails[0].path.first!.latitude < map.trails[0].path.last!.latitude)
        let flat = try read([trail(1, "One", x: 0)]).facingDownhill { lat, _ in (46.1 - lat) * 100 }
        #expect(flat.trails[0].path.first!.latitude > flat.trails[0].path.last!.latitude)
    }

    @Test func tremblantAsShipped() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let map = try ResortMap(overpass: Data(contentsOf: root.appending(path: "Data/Resorts/mont-tremblant.json")), language: "en")
        #expect(map.name == "Mont Tremblant Resort" && map.signs == .northAmerica)
        #expect(map.trails.count == 168 && map.lifts.count == 17)
        #expect(map.areas.first.map { $0.trails.count > 150 } == true)
        // The signs on the hill are in French, and people look trails up by either name.
        #expect(map.trails.contains { $0.name == "Duncan Haut" && $0.otherName == "Upper Duncan" })
        // Standing at the bottom of the south side, both sides of the mountain are the same resort.
        let here = map.resort(at: Coordinate(46.2115, -74.5850))
        #expect(here.trails.count == 168 && here.lifts.count == 17 && here.name == map.name)
    }
}
