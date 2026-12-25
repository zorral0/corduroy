import Foundation
import Testing
@testable import SkiCore

@Suite struct TripTests {
    static let tremblant = Coordinate(46.21, -74.55), whistler = Coordinate(50.1, -122.95), blackcomb = Coordinate(50.11, -122.9)

    func day(_ month: Int, _ day: Int, _ resort: String = "Tremblant", year: Int = 2027, hour: Int = 14, zone: Int = 0, notes: String = "") -> SkiDay {
        let date = Calendar(identifier: .gregorian).date(from: DateComponents(timeZone: .gmt, year: year, month: month, day: day, hour: hour))!
        var d = SkiDay(resort: resort, track: [TrackPoint(time: date.timeIntervalSince1970, latitude: 46, longitude: -74, altitude: 500)], secondsFromGMT: zone)
        d.notes = notes
        return d
    }

    func trips(_ days: [SkiDay]) -> [Trip] {
        Trip.among(days) { ["Tremblant": Self.tremblant, "Whistler": Self.whistler, "Blackcomb": Self.blackcomb][$0.resort] }
    }

    @Test func aDayOffStaysInTheTrip() {
        let days = [day(1, 2), day(1, 3), day(1, 5), day(1, 8), day(2, 1)]
        let found = trips(days.shuffled())
        #expect(found.map(\.days) == [Array(days[0...2])])
    }

    @Test func resortsNearEachOtherShareATrip() {
        let found = trips([day(1, 2, "Whistler"), day(1, 3, "Blackcomb"), day(1, 4, "Whistler"), day(1, 5), day(1, 6)])
        #expect(found.map(\.resorts) == [["Tremblant"], ["Whistler", "Blackcomb"]])
    }

    @Test func twoRecordingsInOneDayArentATrip() {
        #expect(trips([day(1, 2, hour: 14), day(1, 2, hour: 18)]).isEmpty)
    }

    @Test func datesGoByTheClockThere() {
        // 03:00 GMT on the 3rd is still the evening of the 2nd in Vancouver.
        #expect(day(1, 3, hour: 3, zone: -8 * 3600).date == day(1, 2).date)
    }

    @Test func tripIdsAreSteadyAndTheirOwn() throws {
        let days = [day(1, 2), day(1, 3), day(1, 4)]
        let two = try #require(trips(Array(days.prefix(2))).first), three = try #require(trips(days).first)
        #expect(two.id == three.id)
        #expect(!days.map(\.id).contains(three.id))
    }

    @Test func searchFindsEveryWord() {
        let d = day(1, 2, "Mont-Tremblant Été", notes: "Powder with Ana")
        let english = Locale(identifier: "en_US")
        for s in ["", "tremblant", "ete", "ana powder", "january 2027", "saturday", "2026–27"] { #expect(d.matches(s, locale: english), "\(s)") }
        for s in ["whistler", "powder 2025", "february"] { #expect(!d.matches(s, locale: english), "\(s)") }
    }

    @Test func placeComesFromTheStartOfTheTrack() throws {
        let store = DayStore(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: store.folder) }
        let track = (0..<2000).map { TrackPoint(time: Double($0), latitude: 46.2 + Double($0) * 1e-5, longitude: -74.5, altitude: 500, horizontalAccuracy: $0 == 0 ? 900 : 5) }
        let d = SkiDay(resort: "Test Hill", track: track, secondsFromGMT: 0)
        try store.save(d, track: track)
        let place = try #require(store.place(of: d))
        #expect(abs(place.latitude - 46.20001) < 1e-6)
        #expect(store.place(of: day(1, 2)) == nil)
    }

    @Test func seasonsCompareToTheSameDate() throws {
        let days = [day(12, 20, year: 2025), day(2, 1, year: 2026), day(12, 21, year: 2026)]
        let now = Date(timeIntervalSince1970: day(12, 22, year: 2026).start)
        let going = try #require(SeasonSummary.before(2026, in: days, now: now, zone: .gmt))
        #expect(going.toDate && going.days == [days[0]])
        let over = try #require(SeasonSummary.before(2026, in: days, now: now.addingTimeInterval(300 * 86_400), zone: .gmt))
        #expect(!over.toDate && over.days.count == 2)
        #expect(SeasonSummary.before(2025, in: days, now: now, zone: .gmt) == nil)
    }

    @Test func searchCountsTheTrailsItFound() {
        var d = day(1, 2)
        let run = Segment(kind: .run, start: 0, end: 60, vertical: 100, distance: 500, topSpeed: 10, movingTime: 60, inferred: false)
        let trails = [TrailMatcher.Skied(name: "Ryan Bas", difficulty: .expert, share: 0.95), TrailMatcher.Skied(name: "Ryan Haut", difficulty: .expert, share: 0.05)]
        d.legs = (0..<3).map { SkiDay.Leg(id: $0, segment: run, lift: nil, trails: trails) }
        let found = d.named("ryan")
        #expect(found.map(\.name) == ["Ryan Bas"] && found.first?.count == 3)
        #expect(d.named("").isEmpty)
    }

    @Test func restLeavesOutTimeWithThePhoneOff() {
        var d = day(1, 2)
        func leg(_ id: Int, _ kind: Segment.Kind, _ start: Double, _ end: Double, off: Bool = false) -> SkiDay.Leg {
            .init(id: id, segment: Segment(kind: kind, start: start, end: end, vertical: 100, distance: 500, topSpeed: 10, movingTime: end - start, inferred: off), lift: nil, trails: [])
        }
        d.legs = [leg(0, .lift, 0, 600), leg(1, .run, 700, 1000), leg(2, .lift, 1000, 5000, off: true), leg(3, .run, 5000, 5300)]
        #expect(d.restingTime == 100)
    }
}
