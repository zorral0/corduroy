import Foundation
import Testing
@testable import SkiCore

@Suite struct EditTests {
    private func made() -> (SkiDay, [TrackPoint]) {
        var d = PretendDay()
        d.wait(60); d.lift(); d.wait(60); d.ski(); d.wait(300); d.lift(); d.ski(); d.wait(200)
        return (SkiDay(resort: "Test", track: d.points, secondsFromGMT: 0), d.points)
    }

    @Test func measuringAgainGivesTheSameRun() {
        let (day, track) = made()
        for leg in day.legs {
            let s = leg.segment, again = Detector.measure(s.kind, from: s.start, to: s.end, in: track)
            #expect(abs(again.vertical - s.vertical) < 8)
            #expect(abs(again.distance - s.distance) < s.distance * 0.03)
            #expect(abs(again.topSpeed - s.topSpeed) < 0.5)
        }
    }

    @Test func splittingAndJoining() throws {
        var (day, track) = made()
        let before = day, run = try #require(day.runs.first), middle = (run.segment.start + run.segment.end) / 2
        day.split(run.id, at: middle, track: track)
        #expect(day.runs.count == before.runs.count + 1)
        #expect(day.legs.map(\.id) == Array(day.legs.indices))
        #expect(abs(day.vertical - before.vertical) < 12)
        day.join(run.id, track: track)
        #expect(day.runs.count == before.runs.count)
        #expect(day.legs[run.id].segment.start == run.segment.start && day.legs[run.id].segment.end == run.segment.end)
        // Too close to the end to cut.
        day.split(run.id, at: run.segment.start + 3, track: track)
        #expect(day.runs.count == before.runs.count)
    }

    @Test func stretchingStopsAtTheNeighbors() throws {
        var (day, track) = made()
        let run = try #require(day.runs.first), next = day.legs[run.id + 1]
        day.stretch(run.id, from: run.segment.start, to: next.segment.end, track: track)
        #expect(day.legs[run.id].segment.end == next.segment.start)
        day.stretch(run.id, from: run.segment.start, to: run.segment.start + 2, track: track)
        #expect(day.legs[run.id].segment.end == next.segment.start)
    }

    @Test func removingAndAddingBack() throws {
        var (day, track) = made()
        let before = day, run = try #require(day.runs.first)
        day.remove(run.id)
        #expect(day.runs.count == before.runs.count - 1)
        #expect(day.gaps.contains { $0.contains(run.segment.start + 1) && $0.contains(run.segment.end - 1) })
        #expect(day.add(.run, from: run.segment.start, to: run.segment.end, track: track) == run.id)
        #expect(abs(day.vertical - before.vertical) < 8)
        #expect(day.add(.lift, from: run.segment.start + 20, to: run.segment.end, track: track) == nil)
        day.change(run.id, to: .climb, track: track)
        #expect(day.runs.count == before.runs.count - 1)
        day.startOver(track: track)
        #expect(day.legs == before.legs)
    }

    @Test func sendingADay() throws {
        var (day, track) = made()
        day.notes = "Just for me"
        let back = try SentDay(SentDay(name: "Ana", day: day, track: track).data())
        #expect(back.name == "Ana" && back.day.id == day.id && back.day.notes.isEmpty)
        #expect(back.points.count == track.count)
        #expect(throws: SentDay.Problem.self) { try SentDay(Data("no".utf8)) }
    }

    @Test func geoJSONThereAndBack() throws {
        var pin = SavedItem(name: "Hut", notes: "Bring cash", shape: .place, path: [Coordinate(46.21, -74.55)], collection: "Food")
        pin.color = "red"
        let items = [pin, SavedItem(name: "Line", shape: .route, path: [Coordinate(46, -74), Coordinate(46.1, -74.1)]),
                     SavedItem(name: "Bowl", shape: .area, path: [Coordinate(46, -74), Coordinate(46.1, -74), Coordinate(46.1, -74.1)])]
        let back = try MapFile.read(MapFile.geoJSON(items)).items
        #expect(back.map(\.name) == ["Hut", "Line", "Bowl"])
        #expect(back.map(\.shape) == [.place, .route, .area])
        #expect(back[0].color == "red" && back[0].collection == "Food" && back[0].notes == "Bring cash")
        #expect(back[2].path.count == 4)
        #expect(throws: MapFile.Problem.self) { try MapFile.read(Data("{\"type\":\"FeatureCollection\",\"features\":[]}".utf8)) }
    }

    @Test func partOfALine() {
        let line = [Coordinate(46, -74), Coordinate(46.01, -74), Coordinate(46.02, -74)]
        let long = SavedItem(name: "", shape: .route, path: line).length
        let half = SavedItem.part(of: line, from: long * 0.25, to: long * 0.75)
        #expect(half.count == 3)
        #expect(abs(SavedItem(name: "", shape: .route, path: half).length - long / 2) < 1)
        #expect(SavedItem.part(of: line, from: 0, to: long).count == 3)
    }

    @Test func smoothingKeepsTheEnds() {
        var d = PretendDay()
        d.wobble = 6; d.ski()
        let raw = d.points.map { Coordinate($0.latitude, $0.longitude) }, eased = Geo.eased(raw, reach: 14)
        func length(_ p: [Coordinate]) -> Double { SavedItem(name: "", shape: .route, path: p).length }
        #expect(length(eased) < length(raw))
        #expect(Geo.distance(raw[0].latitude, raw[0].longitude, eased[0].latitude, eased[0].longitude) < 15)
        #expect(Geo.eased([], reach: 14).isEmpty)
    }
}

@Suite struct SurfaceTests {
    private func day(_ n: Int, night: Double = 0, day: Double = 0, warm: Double = -5) -> SnowDay {
        let start = Date(timeIntervalSince1970: Double(n) * 86_400)
        return SnowDay(day: "\(n)", start: start, liftsOpen: start.addingTimeInterval(61_200), end: start.addingTimeInterval(86_400),
                       overnight: SnowAmount(expected: night), whileLiftsRun: SnowAmount(expected: day), total: SnowAmount(expected: night + day),
                       coldest: -10, warmest: warm, callouts: warm >= 1 ? [.daytimeThaw] : [])
    }

    @Test func aThawLeavesIceUntilItSnows() {
        let s = SnowSurface.over([day(0), day(1, warm: 6), day(2), day(3, night: 0.1, day: 0.05), day(4, night: 0.15)])
        #expect(s[0].kind == .firm && s[0].thaw == nil)
        #expect(s[1].kind == .wet)
        #expect(s[2].kind == .icy && s[2].thaw?.day == "1")
        #expect(s[3].place > s[2].place)
        #expect(s[4].place > s[3].place && s[4].kind == .soft)
        #expect(abs(s[4].since - 0.3) < 1e-9)
    }

    @Test func freshSnowIsSoft() {
        #expect(SnowSurface.over([day(0, night: 0.02), day(1, night: 0.12)])[1].kind == .soft)
        #expect(SnowSurface.over([]).isEmpty)
    }
}
