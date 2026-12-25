import Foundation
import Testing
@testable import SkiCore

/// Real answers from December 22, 2026, cut down to a few zones and days.
private func sample(_ name: String, file: String = #filePath) throws -> Data {
    try Data(contentsOf: URL(filePath: file).deletingLastPathComponent().appending(path: "Samples/\(name).json"))
}

private func moment(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

private func emptyCache() -> FeedCache {
    FeedCache(folder: FileManager.default.temporaryDirectory.appending(path: "feeds-\(UUID().uuidString)"))
}

/// Answers from a list instead of the network, and remembers what was asked.
private actor PretendWeb {
    var asked: [URL] = []
    var answers: [String: (Data, Int)]
    var isOffline = false

    init(_ answers: [String: (Data, Int)] = [:]) { self.answers = answers }

    func goOffline() { isOffline = true }

    func answer(_ url: URL) throws -> (data: Data, status: Int) {
        asked.append(url)
        if isOffline { throw FeedError.offline }
        let (data, status) = answers.first { url.absoluteString.contains($0.key) }?.value ?? (Data(), 404)
        return (data, status)
    }

    nonisolated var load: FeedLoader { { try await self.answer($0) } }
}

/// An hourly forecast in Open-Meteo's shape, the same at both heights.
private struct PretendWeather {
    var first: Date
    var hours: Int
    var zone = "America/Toronto"
    var snow: (Date) -> Double? = { _ in 0 }
    var temperature: (Date) -> Double = { _ in -5 }
    var gust: (Date) -> Double = { _ in 3 }

    var data: Data {
        let times = (0..<hours).map { first + Double($0) * 3600 }
        func column(_ value: (Date) -> Double?) -> [Any] { times.map { value($0).map { $0 as Any } ?? NSNull() } }
        let hourly: [String: [Any]] = [
            "time": times.map { Int($0.timeIntervalSince1970) }, "snowfall": column(snow),
            "temperature_2m": column(temperature), "wind_gusts_10m": column(gust),
            "wind_speed_10m": column { _ in 2 }, "wind_direction_10m": column { _ in 270 },
            "freezing_level_height": column { _ in 0 },
        ]
        let places = [230.0, 875.0].map { ["elevation": $0, "timezone": zone, "hourly": hourly] as [String: Any] }
        return try! JSONSerialization.data(withJSONObject: places)
    }
}

@Suite struct ForecastTests {
    @Test func snowAfterTheLiftsCloseIsTomorrows() throws {
        // A centimeter fell in the hour before 4 pm, and two in the hour after.
        let weather = PretendWeather(first: moment("2026-12-20T05:00:00Z"), hours: 96, snow: {
            switch $0 {
            case moment("2026-12-21T21:00:00Z"): 1
            case moment("2026-12-21T22:00:00Z"): 2
            default: 0
            }
        })
        let days = try SnowForecastClient.build(main: weather.data, range: nil).summit.days
        #expect(days.map(\.day) == ["2026-12-21", "2026-12-22", "2026-12-23"])
        #expect(days[0].whileLiftsRun?.expected == 0.01 && days[0].overnight?.expected == 0)
        #expect(days[1].overnight?.expected == 0.02 && days[1].whileLiftsRun?.expected == 0)
        #expect(days[1].start == moment("2026-12-21T21:00:00Z") && days[1].end == moment("2026-12-22T21:00:00Z"))
    }

    @Test func theNightTheClocksChangeIsAnHourShort() throws {
        // Clocks go forward in Quebec on March 14, 2027.
        let weather = PretendWeather(first: moment("2027-03-12T05:00:00Z"), hours: 96, snow: { _ in 1 })
        let days = try SnowForecastClient.build(main: weather.data, range: nil).base.days
        #expect(days.map(\.day) == ["2027-03-13", "2027-03-14", "2027-03-15"])
        #expect(days.map { Int((($0.overnight?.expected ?? 0) * 100).rounded()) } == [17, 16, 17])
        #expect(days.map { Int((($0.whileLiftsRun?.expected ?? 0) * 100).rounded()) } == [7, 7, 7])
    }

    @Test func aMissingHourLeavesTheAmountBlank() throws {
        let gap = moment("2026-12-21T08:00:00Z")
        let weather = PretendWeather(first: moment("2026-12-20T05:00:00Z"), hours: 72, snow: { $0 == gap ? nil : 1 })
        let day = try #require(try SnowForecastClient.build(main: weather.data, range: nil).base.days.first)
        #expect(day.overnight == nil && day.total == nil)
        #expect(day.whileLiftsRun != nil)
    }

    @Test func callsOutFreezeThawAndGusts() throws {
        // Slush on the 21st, hard frozen by the morning of the 22nd, windy on the 23rd, plain cold on the 24th.
        let weather = PretendWeather(
            first: moment("2026-12-20T05:00:00Z"), hours: 120,
            temperature: { $0 > moment("2026-12-21T15:00:00Z") && $0 < moment("2026-12-21T21:00:00Z") ? 4 : -6 },
            gust: { $0 > moment("2026-12-23T15:00:00Z") && $0 < moment("2026-12-23T18:00:00Z") ? 20 : 5 })
        let days = try SnowForecastClient.build(main: weather.data, range: nil).summit.days
        #expect(days.map(\.callouts) == [[.daytimeThaw], [.overnightFreeze], [.strongGusts], []])
        #expect(days[0].warmest == 4 && days[2].gust == 20 && days[2].windFrom == 270)
    }

    @Test func readsTodaysRealAnswer() throws {
        let forecast = try SnowForecastClient.build(main: sample("forecast"), range: sample("forecast-range"))
        #expect(forecast.timeZone == "America/Toronto" && forecast.hasRange)
        #expect(forecast.base.elevation == 230 && forecast.summit.elevation == 875)
        let evening = moment("2026-12-22T22:00:00Z")
        #expect(forecast.summit.current(at: evening)?.day == "2026-12-23")
        #expect(forecast.summit.upcoming(at: evening).map(\.day) == ["2026-12-23", "2026-12-24", "2026-12-25"])
        #expect(forecast.summit.past(at: moment("2026-12-24T22:00:00Z")).map(\.day) == ["2026-12-23", "2026-12-24"])
        for day in forecast.base.days + forecast.summit.days {
            let night = try #require(day.overnight), low = try #require(night.low), high = try #require(night.high)
            #expect(low <= night.expected && night.expected <= high)
            #expect((0...1).contains(try #require(night.chance)))
        }
    }

    @Test func rangeAndChanceComeFromTheManyForecasts() throws {
        let weather = PretendWeather(first: moment("2026-12-20T05:00:00Z"), hours: 72)
        // Twenty runs: a quarter of them bring 24 cm over the day, the rest nothing.
        var places = try #require(try JSONSerialization.jsonObject(with: weather.data) as? [[String: Any]])
        for index in places.indices {
            let time = try #require((places[index]["hourly"] as? [String: Any])?["time"])
            var hourly: [String: Any] = ["time": time]
            for run in 0..<20 { hourly["snowfall_member\(run)"] = Array(repeating: run < 5 ? 1.0 : 0.0, count: 72) }
            places[index]["hourly"] = hourly
        }
        let range = try JSONSerialization.data(withJSONObject: places)
        let total = try #require(try SnowForecastClient.build(main: weather.data, range: range).base.days.first?.total)
        #expect(total.expected == 0 && total.low == 0 && total.chance == 0.25)
        #expect(abs((total.high ?? 0) - 0.24) < 1e-9)
    }

    @Test func sendsOnlyARoundedPlaceAndStandsWithoutTheRange() async throws {
        let web = PretendWeb(["api.open-meteo.com/v1/forecast": (try sample("forecast"), 200),
                              "ensemble-api": (Data(), 503)])
        let client = SnowForecastClient(cache: emptyCache(), load: web.load)
        let result = try await client.forecast(latitude: 46.213696, longitude: -74.584641,
                                               baseElevation: 230.4, summitElevation: 875)
        #expect(!result.value.hasRange && result.value.summit.days.first?.total?.low == nil)
        let asked = await web.asked
        #expect(asked.count == 2)
        for url in asked {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(items.first { $0.name == "latitude" }?.value == "46.21,46.21")
            #expect(items.first { $0.name == "longitude" }?.value == "-74.58,-74.58")
            #expect(items.first { $0.name == "elevation" }?.value == "230,875")
        }
        #expect(Feed.userAgent == "Corduroy/0.1")
    }
}

@Suite struct FeedCacheTests {
    private func ask(_ cache: FeedCache, at now: Date, _ answer: Result<Int, FeedError>) async throws -> Fetched<Int> {
        try await cache.value("number", maxAge: 60, keepFor: 3600, now: now) { try answer.get() }
    }

    @Test func keepsACopyAndSaysHowOldItIs() async throws {
        let cache = emptyCache(), start = moment("2026-12-22T12:00:00Z")
        #expect(try await ask(cache, at: start, .success(1)).value == 1)
        // Young enough to use as it is.
        #expect(try await ask(cache, at: start + 30, .success(2)).value == 1)
        // Old, and there's no signal: the copy comes back with its age and the reason.
        let old = try await ask(cache, at: start + 600, .failure(.offline))
        #expect(old.value == 1 && old.problem == .offline && old.age(at: start + 600) == 600)
        // Too old to be any use.
        await #expect(throws: FeedError.offline) { try await ask(cache, at: start + 7200, .failure(.offline)) }
        let new = try await ask(cache, at: start + 600, .success(3))
        #expect(new.value == 3 && new.problem == nil)
    }

    @Test func doesNotTrustACopyFromTheFuture() async throws {
        let cache = emptyCache(), start = moment("2026-12-22T12:00:00Z")
        _ = try await ask(cache, at: start, .success(1))
        #expect(try await ask(cache, at: start - 86_400, .success(2)).value == 2)
    }

    @Test(arguments: [(403, FeedError.blocked), (404, .notPublished), (429, .tooManyRequests), (500, .refused(status: 500))])
    func namesWhatWentWrong(status: Int, error: FeedError) async {
        let web = PretendWeb(["example": (Data("<html>Just a moment...</html>".utf8), status)])
        await #expect(throws: error) { try await Feed.get(URL(string: "https://example.com")!, with: web.load) }
    }
}

@Suite struct AvalancheTests {
    @Test func readsTheAmericanFeed() throws {
        let zones = try AvalancheClient.american(sample("avalanche-us"))
        let turnagain = try #require(zones.first { $0.name == "Turnagain Pass and Girdwood" })
        // Its times carry no zone, and are UTC.
        #expect(turnagain.issued == moment("2026-12-22T16:00:00Z") && turnagain.expires == moment("2026-12-23T16:00:00Z"))
        #expect(turnagain.rating(at: moment("2026-12-23T15:59:00Z")) == .high)
        #expect(turnagain.link != nil && turnagain.centerLink != nil && turnagain.advice != nil)
        let unrated = try #require(zones.first { $0.name == "Presidential Range" })
        #expect(unrated.rating(at: moment("2026-12-23T00:00:00Z")) == nil)
        #expect(!unrated.isExpired(at: moment("2026-12-23T00:00:00Z")))
    }

    @Test func anOldForecastHasNoRating() throws {
        let zones = try AvalancheClient.american(sample("avalanche-us"))
            + AvalancheClient.canadian(products: sample("avalanche-ca"), areas: sample("avalanche-ca-areas"))
        for zone in zones {
            let expires = try #require(zone.expires)
            #expect(zone.isExpired(at: expires) && zone.rating(at: expires) == nil)
        }
        var endless = try #require(zones.first { $0.name == "Glacier" })
        endless.expires = nil
        #expect(endless.rating(at: moment("2026-12-23T12:00:00Z")) == nil)
    }

    @Test func readsTheCanadianFeed() throws {
        let zones = try AvalancheClient.canadian(products: sample("avalanche-ca"), areas: sample("avalanche-ca-areas"))
        let glacier = try #require(zones.first { $0.name == "Glacier" })
        #expect(glacier.center == "Parks Canada" && glacier.days.count == 3)
        // The evening it came out, and the day it's about.
        for time in ["2026-12-23T01:00:00Z", "2026-12-23T18:00:00Z"] {
            let today = try #require(glacier.today(at: moment(time)))
            #expect(today.day == "2026-12-23")
            #expect(today.bands.map(\.name) == ["Alpine", "Treeline", "Below Treeline"])
            #expect(today.bands.map(\.rating) == [.considerable, .considerable, .moderate])
        }
        let problem = try #require(glacier.problems.first)
        #expect(problem.name == "Persistent Slab" && problem.aspects.count == 8 && problem.aspects.contains("NW"))
        #expect(problem.smallest == 2 && problem.largest == 3.5 && problem.likelihood == "possible")
        #expect(problem.detail?.contains("<") == false && problem.detail?.contains("&nbsp;") == false)

        let chicChocs = try #require(zones.first { $0.name == "Chic-Chocs" })
        let day = try #require(chicChocs.today(at: moment("2026-12-23T15:00:00Z")))
        #expect(day.day == "2026-12-23" && day.highest == .low)
        #expect(day.bands[1].rating == nil && day.bands[1].stated == "Early Season")
        // Good until the end of January, but its last rated day was in November.
        let newfoundland = try #require(zones.first { $0.name.hasPrefix("Corner Brook") })
        #expect(!newfoundland.isExpired(at: moment("2026-12-23T12:00:00Z")))
        #expect(newfoundland.today(at: moment("2026-12-23T12:00:00Z")) == nil)
    }

    @Test func readsTheEuropeanFeed() throws {
        let noon = moment("2026-12-23T12:00:00Z")
        let zones = try AvalancheClient.european(bulletins: [sample("avalanche-eu")],
                                                 outlines: sample("avalanche-eu-outlines"), now: noon)
        // The bulletins also name two Carinthian regions, which aren't in Tyrol's outlines.
        #expect(zones.map(\.id) == ["eu-AT-07-24", "eu-AT-07-25", "eu-AT-07-29-01", "eu-AT-07-29-02"])
        #expect(zones[0].today(at: noon)?.bands.map(\.name) == ["Above treeline", "Below treeline"])
        #expect(zones[2].today(at: noon)?.bands.map(\.name) == ["Above 1800 m", "Below 1800 m"])
        #expect(zones[0].rating(at: noon) == .considerable && zones[0].problems.first?.name == "Persistent weak layers")
        #expect(zones[0].rating(at: moment("2026-12-23T16:00:00Z")) == nil)
        // Out already, but not in force yet.
        #expect(try AvalancheClient.european(bulletins: [sample("avalanche-eu")], outlines: sample("avalanche-eu-outlines"),
                                             now: moment("2026-12-22T15:00:00Z")).isEmpty)
    }

    @Test func aHoleInAZoneIsOutsideIt() throws {
        func square(_ edge: Double) -> [Coordinate] {
            [Coordinate(-edge, -edge), Coordinate(-edge, edge), Coordinate(edge, edge), Coordinate(edge, -edge)]
        }
        var zone = try #require(try AvalancheClient.american(sample("avalanche-us")).first)
        zone.polygons = [[square(10), square(2)]]
        #expect(zone.contains(Coordinate(5, 5)))
        #expect(!zone.contains(Coordinate(0, 0)) && !zone.contains(Coordinate(11, 0)))
    }

    @Test func tellsNoCoverageFromNoAnswer() async throws {
        let web = PretendWeb(["api.avalanche.org": (try sample("avalanche-us"), 200),
                              "en/products": (try sample("avalanche-ca"), 200),
                              "en/areas": (try sample("avalanche-ca-areas"), 200)])
        let tremblant = Coordinate(46.22, -74.55), now = moment("2026-12-23T12:00:00Z")
        #expect(AvalancheFeed.covering(tremblant) == [.unitedStates, .canada])
        #expect(try await AvalancheClient(cache: emptyCache(), load: web.load).zone(at: tremblant, now: now) == nil)
        #expect(await web.asked.allSatisfy { !$0.absoluteString.contains("46.") })
        await web.goOffline()
        await #expect(throws: FeedError.offline) {
            _ = try await AvalancheClient(cache: emptyCache(), load: web.load).zone(at: tremblant, now: now)
        }
    }

    @Test func readsDatesAndNotes() {
        #expect(AvalancheClient.date("2026-12-22T19:15:02.700Z") != nil)
        #expect(AvalancheClient.date("2026-12-22T16:00:00+01:00") == moment("2026-12-22T15:00:00Z"))
        #expect(AvalancheClient.date("soon") == nil)
        #expect(AvalancheClient.plain("<p>Wind&nbsp;&amp; snow</p><p></p><p>Take care</p>") == "Wind & snow\nTake care")
        #expect(AvalancheClient.plain("<p>&nbsp;</p>") == nil)
    }
}

@Suite struct LiftStatusTests {
    /// Written by hand from Liftie's source code, since its public server turned the app away.
    private let answer = Data("""
        {"id":"tremblant","name":"Mont Tremblant","href":"https://www.tremblant.ca/mountain-village/mountain-report",
         "ll":[-74.58,46.21],"timestamp":{"lifts":1798000000000,"weather":0},
         "lifts":{"status":{"TGV":"open","Edge":"closed","Télécabine Express":"hold","Duncan Express":"scheduled",
         "Le Soleil":"on fire"},"stats":{"open":1}}}
        """.utf8)
    private let server = URL(string: "http://localhost:3000")!

    @Test func readsALiftieServer() async throws {
        let web = PretendWeb(["/api/resort/tremblant": (answer, 200)])
        let client = LiftStatusClient(source: LiftieServer(server: server, load: web.load), cache: emptyCache())
        let report = try await client.status(for: "tremblant").value
        #expect(report.resort == "Mont Tremblant" && report.lifts.count == 5 && report.openLifts == 1)
        #expect(report.state(ofLift: "telecabine express") == .hold && report.state(ofLift: "Edge") == .closed)
        #expect(report.state(ofLift: "Le Soleil") == .unknown && report.state(ofLift: "Nowhere") == nil)
        #expect(report.trails == nil && report.checked == Date(timeIntervalSince1970: 1_798_000_000))
        #expect(await web.asked.map(\.absoluteString) == ["http://localhost:3000/api/resort/tremblant"])
    }

    @Test func neverMakesLiftsUp() async {
        await #expect(throws: FeedError.noSource) { try await LiftStatusClient(cache: emptyCache()).status(for: "tremblant") }
        let blocked = PretendWeb(["/api": (Data("<html>Just a moment...</html>".utf8), 403)])
        await #expect(throws: FeedError.blocked) {
            try await LiftieServer(server: server, load: blocked.load).report(for: "tremblant")
        }
        let empty = PretendWeb(["/api": (Data(#"{"name":"Mont Tremblant","lifts":{"status":{}}}"#.utf8), 200)])
        await #expect(throws: FeedError.notPublished) {
            try await LiftieServer(server: server, load: empty.load).report(for: "tremblant")
        }
    }
}
