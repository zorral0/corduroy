import Foundation
import Testing
@testable import SkiCore

/// Builds a pretend day, one reading every 2 seconds, with GPS wobble that's the same every time.
struct PretendDay {
    var points: [TrackPoint] = []
    var time = 1_800_000_000.0
    var north = 0.0, east = 0.0, height = 1000.0
    var wobble = 1.5
    private var seed: UInt64 = 7

    private mutating func noise() -> Double {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return (Double(seed >> 33) / Double(1 << 30) - 1) * wobble
    }

    mutating func move(seconds: Double, speed: Double, rise: Double, heading: Double = 0, record: Bool = true) {
        for _ in 0..<Int(seconds / 2) {
            time += 2
            north += cos(heading * .pi / 180) * speed * 2
            east += sin(heading * .pi / 180) * speed * 2
            height += rise * 2
            guard record else { continue }
            points.append(TrackPoint(time: time, latitude: 46 + (north + noise()) / 111_195,
                                     longitude: -74 + (east + noise()) / (111_195 * cos(46 * .pi / 180)),
                                     altitude: height + noise(), speed: speed, horizontalAccuracy: 4))
        }
    }

    mutating func wait(_ seconds: Double) { move(seconds: seconds, speed: 0, rise: 0) }
    mutating func lift(_ seconds: Double = 300) { move(seconds: seconds, speed: 4, rise: 1.1) }
    mutating func ski(_ seconds: Double = 200) { move(seconds: seconds, speed: 11, rise: -1.6, heading: 180) }
}

@Suite struct DetectorTests {
    func kinds(_ day: PretendDay) -> [Segment.Kind] { Detector.detect(day.points).map(\.kind) }

    @Test func plainLaps() {
        var d = PretendDay()
        for _ in 0..<3 { d.wait(120); d.lift(); d.wait(40); d.ski() }
        #expect(kinds(d) == [.lift, .run, .lift, .run, .lift, .run])
    }

    @Test func measuresVerticalAndSpeed() throws {
        var d = PretendDay()
        d.wait(60); d.lift(300); d.wait(60); d.ski(200); d.wait(60)
        let found = Detector.detect(d.points)
        let lift = try #require(found.first), run = try #require(found.last)
        #expect(abs(lift.vertical - 330) < 15)
        #expect(abs(run.vertical - 320) < 15)
        #expect(abs(run.topSpeed - 11) < 0.1)
    }

    @Test func stoppedChairIsOneRide() {
        var d = PretendDay()
        d.wait(60); d.lift(120); d.wait(240); d.lift(180); d.wait(30); d.ski()
        #expect(kinds(d) == [.lift, .run])
    }

    @Test func twoLiftsInARowStayApart() {
        var d = PretendDay()
        d.wait(60); d.lift(200); d.wait(60)
        d.move(seconds: 60, speed: 2, rise: 0, heading: 90)
        d.wait(60)
        d.move(seconds: 200, speed: 4, rise: 1.1, heading: 60)
        d.wait(30); d.ski()
        #expect(kinds(d) == [.lift, .lift, .run])
    }

    @Test func breakPartwayDownIsStillOneRun() throws {
        var d = PretendDay()
        d.wait(60); d.lift(); d.wait(30); d.ski(100); d.wait(900); d.ski(100); d.wait(60)
        let found = Detector.detect(d.points)
        #expect(found.map(\.kind) == [.lift, .run])
        // The break mustn't drag the average speed down.
        #expect(try #require(found.last).averageSpeed > 8)
    }

    @Test func flatTrackAndSmallUphillDontSplitARun() {
        var d = PretendDay()
        d.wait(60); d.lift(); d.wait(30); d.ski(80)
        d.move(seconds: 60, speed: 5, rise: -0.05, heading: 180)
        d.move(seconds: 14, speed: 4, rise: 0.4, heading: 180)
        d.ski(80); d.wait(60)
        #expect(kinds(d) == [.lift, .run])
    }

    @Test func phoneOffDuringALiftIsNoticed() throws {
        var d = PretendDay()
        d.wait(60); d.lift(); d.wait(30); d.ski(); d.wait(60)
        d.move(seconds: 3600, speed: 0.3, rise: 0.09, record: false)
        d.ski(150); d.wait(60)
        let found = Detector.detect(d.points)
        #expect(found.map(\.kind) == [.lift, .run, .lift, .run])
        #expect(found[2].inferred)
    }

    @Test func lunchWithThePhoneOffIsntALift() {
        var d = PretendDay()
        d.wait(60); d.lift(); d.wait(30); d.ski(); d.wait(60)
        d.move(seconds: 3600, speed: 0, rise: 0, record: false)
        d.wait(60)
        #expect(kinds(d) == [.lift, .run])
    }

    @Test func gpsJumpsAreIgnored() throws {
        var d = PretendDay()
        d.wait(60); d.lift(); d.wait(30); d.ski(); d.wait(60)
        for i in stride(from: 40, to: d.points.count, by: 60) { d.points[i].latitude += 0.05 }
        let found = Detector.detect(d.points)
        #expect(found.map(\.kind) == [.lift, .run])
        #expect(try #require(found.last).distance < 2600)
    }

    @Test func oneFastReadingIsntTopSpeed() throws {
        var d = PretendDay()
        d.wait(60); d.lift(); d.wait(30); d.ski(); d.wait(60)
        d.points[d.points.count - 60].speed = 45
        #expect(try #require(Detector.detect(d.points).last).topSpeed < 12)
    }

    @Test func aroundTownIsNothing() {
        var d = PretendDay()
        d.wait(600)
        d.move(seconds: 900, speed: 1.3, rise: 0.01, heading: 40)
        d.wait(600)
        #expect(kinds(d).isEmpty)
    }

    @Test func emptyAndTinyTracks() {
        #expect(Detector.detect([]).isEmpty)
        var d = PretendDay()
        d.wait(6)
        #expect(Detector.detect(d.points).isEmpty)
    }
}

/// Checks against real days, where the folder has any. They're private, so they aren't part of the project.
@Suite struct RealDayTests {
    static let days: [URL] = {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Ski days")
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.pathExtension == "slopes" }
    }()

    @Test(arguments: days) func findsEverythingSlopesFound(_ url: URL) throws {
        let day = try SlopesFile(contentsOf: url)
        #expect(!day.raw.isEmpty && !day.segments.isEmpty)
        let ours = Detector.detect(day.raw)
        for theirs in day.segments {
            func shared(_ s: Segment) -> Double { min(s.end, theirs.end) - max(s.start, theirs.start) }
            let match = try #require(ours.filter { $0.kind == theirs.kind }.max { shared($0) < shared($1) })
            // When a run "starts" is a matter of taste: Slopes counts some of the standing around at the
            // top. How far down, how fast and when it ended aren't.
            #expect(shared(match) > theirs.duration * 0.7, "\(theirs.kind) at \(theirs.start)")
            #expect(abs(match.end - theirs.end) < 20)
            #expect(abs(match.vertical - theirs.vertical) < 10)
            #expect(abs(match.topSpeed - theirs.topSpeed) < 1.2)
        }
        #expect(ours.filter { $0.kind == .run }.count == day.segments.filter { $0.kind == .run }.count)
    }

    @Test func rejectsOtherFiles() {
        #expect(throws: SlopesFile.Problem.self) { try SlopesFile(data: Data("not a zip".utf8)) }
        #expect(throws: SlopesFile.Problem.self) { try SlopesFile(data: Data(repeating: 0, count: 500)) }
    }
}

@Suite struct AltitudeBlendTests {
    @Test func aGoodHeightIsKept() {
        var blend = AltitudeBlend()
        // In the cold the sensor reads too much and comes late. Neither should show.
        for i in 0..<300 {
            let real = 800 - Double(i)
            #expect(blend.altitude(gps: real, accuracy: 4.7, relative: -1.04 * Double(max(0, i - 5))) == real)
        }
    }

    @Test func theSensorFillsAGap() {
        var blend = AltitudeBlend(), worst = 0.0
        for i in 0..<600 {
            let real = 300 + Double(i), lost = (200..<500).contains(i)
            let got = blend.altitude(gps: lost ? 300 : real, accuracy: lost ? 40 : 5, relative: 1.05 * Double(i))
            worst = max(worst, abs(got - real))
        }
        // Without learning that the sensor reads 5% too much, it would be 15 m out by the end of the gap.
        #expect(worst < 1)
    }

    @Test func noSensorMeansGPS() {
        var blend = AltitudeBlend()
        #expect(blend.altitude(gps: 512, accuracy: 5, relative: nil) == 512)
    }
}

@Suite struct SlopeSpeedTests {
    /// Going 12 m/s across the map while dropping 5 m/s is 13 m/s on the snow.
    @Test func speedCountsTheDrop() {
        let points = (0..<60).map { TrackPoint(time: Double($0), latitude: 46, longitude: -74 + Double($0) * 0.0001, altitude: 800 - Double($0) * 5, speed: 12) }
        #expect(points.alongSlope().dropFirst(3).dropLast(3).allSatisfy { abs($0.speed! - 13) < 0.01 })
    }

    @Test func aBadHeightAddsNothing() {
        var points = (0..<60).map { TrackPoint(time: Double($0), latitude: 46, longitude: -74 + Double($0) * 0.0001, altitude: 800, speed: 12, verticalAccuracy: 4) }
        // A jump nobody could ski, and a stretch where the height is a guess.
        for i in 20..<60 { points[i].altitude = 700 }
        let steepest = 12 * (1 + SlopeSpeed.steepest * SlopeSpeed.steepest).squareRoot()
        #expect(points.alongSlope().allSatisfy { $0.speed! <= steepest + 0.01 })
        for i in points.indices { points[i].altitude = 800 - Double(i) * 5; points[i].verticalAccuracy = 40 }
        #expect(points.alongSlope() == points)
        #expect([TrackPoint]().alongSlope().isEmpty)
    }
}

@Suite struct DayStoreTests {
    @Test func savesAndReadsBack() throws {
        let store = DayStore(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: store.folder) }
        var d = PretendDay()
        d.wait(60); d.lift(); d.wait(30); d.ski(); d.wait(60)
        let day = SkiDay(resort: "Test Hill", track: d.points, secondsFromGMT: -18_000)
        try store.save(day, track: d.points)
        #expect(store.all() == [day])
        #expect(store.track(for: day) == d.points)
        try store.delete(day)
        #expect(store.all().isEmpty)
    }
}

@Suite struct ResortMapTests {
    @Test func readsTremblant() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let map = try ResortMap(overpass: Data(contentsOf: root.appendingPathComponent("Data/Resorts/mont-tremblant.json")))
        #expect(map.name == "Mont Tremblant Resort")
        #expect(map.trails.count > 150 && map.lifts.count > 10)
        #expect(map.lifts.contains { $0.name == "Duncan Express" && $0.kind == .chair })
    }
}

@Suite struct RunRaceTests {
    func run(speed: Double, heading: Double = 180, wobble: Double = 1.5) -> [TrackPoint] {
        var d = PretendDay()
        d.wobble = wobble
        d.move(seconds: 1600 / speed, speed: speed, rise: -speed * 0.15, heading: heading)
        return d.points
    }

    @Test func fasterRunFinishesAhead() throws {
        // 1,600 m at 10 m/s takes 160 s, and at 12.5 m/s takes 128 s.
        let race = try #require(RunRace(run(speed: 10), run(speed: 12.5)))
        #expect(race.shared > 0.9)
        #expect(abs(race.finish + 32) < 4)
    }

    @Test func sameRunIsLevel() throws {
        let one = run(speed: 10)
        #expect(abs(try #require(RunRace(one, one)).finish) < 0.5)
    }

    @Test func differentWaysDontRace() {
        #expect(RunRace(run(speed: 10), run(speed: 10, heading: 120)) == nil)
    }
}

@Suite struct SeasonTests {
    @Test func seasonsRunOverNewYear() {
        func day(_ year: Int, _ month: Int) -> SkiDay {
            let date = Calendar(identifier: .gregorian).date(from: DateComponents(timeZone: .gmt, year: year, month: month, day: 10))!
            return SkiDay(resort: "Test Hill", track: [TrackPoint(time: date.timeIntervalSince1970, latitude: 46, longitude: -74, altitude: 500)], secondsFromGMT: 0)
        }
        #expect(SeasonSummary.season(of: day(2026, 12)) == 2026)
        #expect(SeasonSummary.season(of: day(2027, 3)) == 2026)
        #expect(SeasonSummary.season(of: day(2027, 11)) == 2027)
        #expect(SeasonSummary.label(2099) == "2099–00")
    }
}
