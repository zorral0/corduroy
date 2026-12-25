import Foundation
import Testing
@testable import SkiCore

struct HeartTests {
    private func leg(_ id: Int, _ kind: Segment.Kind, _ start: Double, _ end: Double) -> SkiDay.Leg {
        SkiDay.Leg(id: id, segment: Segment(kind: kind, start: start, end: end, vertical: 400, distance: 1000, topSpeed: 10, movingTime: end - start), lift: nil, trails: [])
    }

    @Test func readsBothSizesOfNumber() {
        #expect(HeartSensor.rate(Data([0b000, 142])) == 142)
        #expect(HeartSensor.rate(Data([0b001, 142, 0])) == 142)
        #expect(HeartSensor.rate(Data([0b110, 98, 1, 2])) == 98)
    }

    @Test func ignoresAStrapThatIsNotOnAndNonsense() {
        #expect(HeartSensor.rate(Data([0b100, 142])) == nil)
        #expect(HeartSensor.rate(Data([0b000, 0])) == nil)
        #expect(HeartSensor.rate(Data([0b001, 44])) == nil)
        #expect(HeartSensor.rate(Data()) == nil)
    }

    @Test func zonesMeetWithoutGaps() {
        #expect(HeartZone.of(119, most: 200) == .resting)
        #expect(HeartZone.of(120, most: 200) == .easy)
        #expect(HeartZone.of(180, most: 200) == .allOut)
        for most in 150...215 {
            for (a, b) in zip(HeartZone.allCases, HeartZone.allCases.dropFirst()) { #expect(a.range(most: Double(most)).to! + 1 == b.range(most: Double(most)).from!) }
            for rate in 40...most {
                let r = HeartZone.of(Double(rate), most: Double(most)).range(most: Double(most))
                #expect((r.from ?? 0)...(r.to ?? 999) ~= rate)
            }
        }
    }

    @Test func aDaySplitsIntoRunsAndLifts() throws {
        // Four rounds of a five-minute run at 160 and a five-minute lift that settles to 100 within a minute.
        var readings: [HeartReading] = [], legs: [SkiDay.Leg] = []
        for i in 0..<4 {
            let t = Double(i) * 600
            legs += [leg(i * 2, .run, t, t + 300), leg(i * 2 + 1, .lift, t + 301, t + 599)]
            for s in stride(from: 0.0, to: 600, by: 5) { readings.append(.init(time: t + s, rate: s <= 300 ? 160 : s < 350 ? 130 : 100)) }
        }
        let day = try #require(HeartDay(readings, legs: legs, most: 200))
        #expect(abs(day.onRuns! - 160) < 0.5)
        #expect(day.onLifts! < 110)
        #expect(day.highest == 160)
        #expect(abs(day.recovery! - 60) < 1)
        #expect(abs(day.zones.values.reduce(0, +) - 2400) < 10)
        #expect(day.zones[.hard]! > 1200)
        #expect(day.hardestRun == 0)
    }

    @Test func aLongGapDoesNotCountAsTime() throws {
        let readings = (0..<10).map { HeartReading(time: Double($0) * 5, rate: 150) } + [HeartReading(time: 7200, rate: 90)]
        let day = try #require(HeartDay(readings, legs: [], most: 200))
        #expect(day.zones.values.reduce(0, +) < 90)
        #expect(day.recovery == nil && day.onRuns == nil)
    }

    @Test func picksReadingsBetweenTwoMoments() {
        let readings = (0..<100).map { HeartReading(time: Double($0), rate: Double($0) + 50) }
        #expect(readings.between(10, 20).map(\.time) == Array(stride(from: 10.0, through: 20, by: 1)))
        #expect(readings.between(200, 300).isEmpty && readings.between(20, 10).isEmpty)
        #expect(readings.average(10, 12) == 61)
        #expect([HeartReading]().average(0, 10) == nil)
    }
}
