import Foundation
import Testing
@testable import SkiCore

/// Real answers from December 22, 2026, cut down to the parts we read. The map names are OpenStreetMap's from that day.
private func sample(_ name: String, file: String = #filePath) throws -> Data {
    try Data(contentsOf: URL(filePath: file).deletingLastPathComponent().appending(path: "Samples/status-\(name).json"))
}

private func moment(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

private func emptyFolder() -> URL { FileManager.default.temporaryDirectory.appending(path: "status-\(UUID().uuidString)") }

/// Answers from a list instead of the network, and remembers what was asked.
private actor PretendWeb {
    var asked: [String] = []
    let answers: [String: Data]
    var isOffline: Bool

    init(_ answers: [String: Data] = [:], isOffline: Bool = false) {
        self.answers = answers
        self.isOffline = isOffline
    }

    func goOffline() { isOffline = true }

    func answer(_ url: URL) throws -> (data: Data, status: Int) {
        asked.append(url.absoluteString)
        if isOffline { throw FeedError.offline }
        guard let data = answers.first(where: { url.absoluteString.hasSuffix($0.key) || url.absoluteString.contains($0.key + "?") })?.value
        else { return (Data(), 404) }
        return (data, 200)
    }

    nonisolated var load: FeedLoader { { try await self.answer($0) } }

    static func everything() throws -> PretendWeb {
        PretendWeb([
            "/json/index.json": try sample("liftradar-index"), "/json/at/hintertux.json": try sample("liftradar-resort"),
            "/json/at/hintertux.details.json": try sample("liftradar-lifts"), "/geodata/getnearest": try sample("fnugg"),
            "/resorts": try sample("open-piste-resorts"), "/resorts/val-thorens": try sample("open-piste"),
        ])
    }
}

private func client(_ web: PretendWeb) -> ResortStatusClient {
    ResortStatusClient(load: web.load, cache: FeedCache(folder: emptyFolder()))
}

private func report(_ answer: StatusAnswer) throws -> LiftReport {
    guard case .report(let fetched) = answer else { throw FeedError.noSource }
    return fetched.value
}

private struct MapNames: Decodable {
    struct Resort: Decodable { var trails, lifts: [String] }
    var hintertux, trysil, valthorens: Resort
}

private let hintertux = Coordinate(47.06, 11.66), trysil = Coordinate(61.31, 12.25), valThorens = Coordinate(45.298, 6.58)
private let tremblant = Coordinate(46.21, -74.585)

@Suite struct ResortStatusTests {
    @Test func tremblantIsNotCoveredAndNobodyIsAsked() async throws {
        let web = PretendWeb(isOffline: true)
        guard case .notCovered = try await client(web).status(of: "Mont Tremblant Resort", at: tremblant) else {
            Issue.record("Tremblant came back with a report")
            return
        }
        #expect(await web.asked.isEmpty)
    }

    @Test func readsLiftRadar() async throws {
        let answer = try report(try await client(try .everything()).status(of: "Hintertux", at: hintertux))
        #expect(answer.resort == "Hintertuxer Gletscher" && answer.lifts.count == 22 && answer.openLifts == 19)
        #expect(answer.trails?.count == 32 && answer.trails?.filter { $0.state == .open }.count == 20)
        #expect(answer.trails?.first { $0.name == "17a Tuxerjoch" }?.state == .closed)
        #expect(answer.checked == moment("2026-12-22T12:41:47Z") && answer.reported == moment("2026-12-22T11:29:35Z"))
        #expect(answer.credit == "LiftRadar (liftradar.eu), CC BY 4.0, from www.intermaps.com")
    }

    @Test func readsFnuggAndAgreesWithItsOwnCount() async throws {
        let web = try PretendWeb.everything()
        let answer = try report(try await client(web).status(of: "Trysil", at: trysil))
        #expect(answer.resort == "SkiStar Trysil" && answer.lifts.count == 40 && answer.openLifts == 22)
        #expect(answer.trails?.count == 70 && answer.trails?.filter { $0.state == .open }.count == 28)
        #expect(answer.checked == moment("2026-12-22T17:10:06Z") && answer.reported == nil && answer.credit.contains("fnugg.no"))
        #expect(await web.asked.count == 1)
    }

    @Test func readsOpenPisteWithGrooming() async throws {
        let answer = try report(try await client(try .everything()).status(of: "Val Thorens", at: valThorens))
        // Read at 10 pm, when everything is set to open in the morning.
        #expect(answer.lifts.count == 29 && answer.lifts.allSatisfy { $0.state == .scheduled })
        let trail = try #require(answer.trails?.first { $0.name == "Combe de Caron" })
        #expect(trail.state == .scheduled && trail.groomed == true)
        #expect(answer.trails?.first { $0.name == "Armoise" }?.groomed == nil)
    }

    @Test func aNameOnTheOtherSideOfTheWorldIsAnotherResort() async throws {
        guard case .notCovered = try await client(try .everything()).status(of: "Val Thorens", at: Coordinate(47.3, 13.4)) else {
            Issue.record("Found Val Thorens in Austria")
            return
        }
    }

    @Test func keepsTheLastReportWithoutSignal() async throws {
        let web = try PretendWeb.everything()
        let client = client(web)
        let start = moment("2026-12-22T18:00:00Z")
        _ = try await client.status(of: "Trysil", at: trysil, now: start)
        await web.goOffline()
        guard case .report(let kept) = try await client.status(of: "Trysil", at: trysil, now: start + 2 * 3600) else {
            Issue.record("Lost the report")
            return
        }
        #expect(kept.problem == .offline && kept.value.openLifts == 22)
        // Being out of reach isn't the same as not being covered.
        await #expect(throws: FeedError.offline) { try await client.status(of: "Trysil", at: trysil, now: start + 4 * 3600) }
    }
}

@Suite struct TrailMatchTests {
    /// Lines of each real report that found their trail or lift on the map. The rest are missing from the map, spelled
    /// too differently, or can't be told apart by name.
    @Test func matchesRealReportsToTheMap() async throws {
        let names = try JSONDecoder().decode(MapNames.self, from: try sample("map-names"))
        for (name, place, map, trails, lifts) in [
            ("Hintertux", hintertux, names.hintertux, 17, 21), ("Trysil", trysil, names.trysil, 62, 31),
            ("Val Thorens", valThorens, names.valthorens, 66, 24),
        ] {
            let answer = try report(try await client(try .everything()).status(of: name, at: place))
            let status = MountainStatus(trails: map.trails, lifts: map.lifts, report: answer)
            #expect(answer.trails!.count - status.trailsNotOnMap.count == trails, "\(name)")
            #expect(answer.lifts.count - status.liftsNotOnMap.count == lifts, "\(name)")
        }
    }

    @Test func readsMapsThatOnlyGiveNumbers() async throws {
        let answer = try report(try await client(try .everything()).status(of: "Trysil", at: trysil))
        let status = MountainStatus(trails: ["13", "1", "99"], lifts: ["Liekspressen"], report: answer)
        #expect(status.trails["13"]?.state == answer.trails?.first { $0.name == "13 - Turistsenteret" }?.state)
        #expect(status.trails["1"]?.state == answer.trails?.first { $0.name == "1 - Skihytta" }?.state)
        #expect(status.trails["99"] == nil && status.lifts["Liekspressen"]?.state == .closed)
    }

    @Test func neverGuessesBetweenLinesThatDisagree() async throws {
        let answer = try report(try await client(try .everything()).status(of: "Hintertux", at: hintertux))
        let status = MountainStatus(trails: ["Tuxerjoch", "Schlegeis", "Olperer", "Olperer 1", "Olperer 2"], lifts: [], report: answer)
        // 17 Tuxerjoch is open and 17a is closed. There are two lines for 6 Schlegeis, one of each.
        #expect(status.trails["Tuxerjoch"] == nil && status.trails["Schlegeis"] == nil && status.trails["Olperer"] == nil)
        #expect(status.trails["Olperer 1"]?.state == .open && status.trails["Olperer 2"]?.state == .closed)
    }

    /// Tremblant's map names against spellings made up for this test. Its real report can't be used.
    @Test(arguments: [
        ("Lower Ryan", "Ryan Bas"), ("Nansen Upper", "Nansen Haut"), ("LA CRETE", "La Crête"), ("P’tit Bonheur", "P'tit Bonheur"),
        ("Biere en bas", "Bière-en-Bas"), ("CBC", "C.B.C."), ("The Algonquin", "L'Algonquin"), ("St-Bernard", "Saint-Bernard"),
    ])
    func readsTremblantSpellings(theirs: String, ours: String) throws {
        let map = try tremblantMap()
        let status = MountainStatus(map: map, report: LiftReport(
            resort: "Test", lifts: [], trails: [.init(name: theirs, state: .closed)], credit: ""))
        #expect(status.trails.keys.sorted() == [ours])
    }

    @Test func readsTremblantLiftSpellings() throws {
        let status = MountainStatus(map: try tremblantMap(), report: LiftReport(resort: "Test", lifts: [
            .init(name: "Express Gondola", state: .open), .init(name: "Flying Mile", state: .hold), .init(name: "Équilibre 2", state: .closed),
        ], credit: ""))
        #expect(status.lifts["Télécabine Express"]?.state == .open && status.lifts["Flying Mile Express"]?.state == .hold)
        #expect(status.lifts["Équilibre II"]?.state == .closed && status.lifts["Équilibre I"] == nil && status.lifts.count == 3)
    }

    @Test func keepsTremblantsNamesApart() throws {
        let map = try tremblantMap()
        let names = Set(map.trails.compactMap(\.name))
        #expect(Set(names.map { TrailName($0).words }).count == names.count)
        #expect(names.count > 100)
    }

    private func tremblantMap(file: String = #filePath) throws -> ResortMap {
        let project = URL(filePath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try ResortMap(overpass: Data(contentsOf: project.appending(path: "Data/Resorts/mont-tremblant.json")))
    }
}

@Suite struct TrailMarkTests {
    private let zone = TimeZone(identifier: "America/Toronto")!

    @Test func marksLastUntilMidnightAtTheResort() throws {
        let folder = emptyFolder()
        let morning = moment("2026-12-22T14:00:00Z")
        var marks = TrailMarks(resort: "Mont Tremblant", zone: zone, folder: folder)
        try marks.mark("Nansen", as: .closed, now: morning)
        try marks.mark("Ryan Bas", as: .closed, now: morning)
        try marks.mark("Ryan Bas", as: .open, now: morning + 3600)

        let read = TrailMarks(resort: "Mont Tremblant", zone: zone, folder: folder)
        // 11:59 pm in Tremblant is already the next day in London.
        #expect(read.current(at: moment("2026-12-23T04:59:00Z")).map(\.state) == [.closed, .open])
        #expect(read.current(at: moment("2026-12-23T05:00:00Z")).isEmpty)
        #expect(read.current(at: morning - 60).isEmpty)
        #expect(TrailMarks(resort: "Stowe", zone: zone, folder: folder).current(at: morning + 7200).isEmpty)

        try marks.mark("Nansen", as: nil, now: morning + 7200)
        #expect(marks.current(at: morning + 7200).map(\.trail) == ["Ryan Bas"])
    }

    @Test func aLiftAndATrailCanShareAName() throws {
        let folder = emptyFolder(), now = moment("2026-12-22T14:00:00Z")
        var marks = TrailMarks(resort: "Test", zone: zone, folder: folder)
        try marks.mark(trails: ["Edge", "Nansen"], as: .closed, now: now)
        try marks.mark(lifts: ["Edge"], as: .open, now: now)
        let read = TrailMarks(resort: "Test", zone: zone, folder: folder).current(at: now)
        let status = MountainStatus(trails: ["Edge", "Nansen", "Taiga"], lifts: ["Edge", "TGV"], report: nil, marks: read)
        #expect(status.trails["Edge"]?.state == .closed && status.lifts["Edge"]?.state == .open)
        #expect(status.trails["Taiga"] == nil && status.lifts["TGV"] == nil)

        try marks.mark(trails: ["Edge", "Nansen"], as: nil, now: now)
        #expect(marks.current(at: now).map(\.id) == ["lift Edge"])
        // Marks saved before lifts could be marked are still read.
        let old = try JSONDecoder().decode(TrailMark.self, from: Data(#"{"trail":"Nansen","state":"open","marked":0}"#.utf8))
        #expect(old.isLift == nil && old.id == "Nansen")
    }

    @Test func aMarkBeatsTheReport() {
        let report = LiftReport(resort: "Test", lifts: [], trails: [.init(name: "Nansen", state: .open), .init(name: "Ryan Bas", state: .open)], credit: "")
        let mark = TrailMark(trail: "Nansen", state: .closed, marked: moment("2026-12-22T14:00:00Z"))
        let status = MountainStatus(trails: ["Nansen", "Ryan Bas", "Taiga"], lifts: [], report: report, marks: [mark])
        #expect(status.trails["Nansen"] == .init(state: .closed, when: mark.marked, byHand: true))
        #expect(status.trails["Ryan Bas"]?.state == .open && status.trails["Taiga"] == nil)
        #expect(MountainStatus(trails: ["Nansen"], lifts: [], report: nil, marks: [mark]).trails["Nansen"]?.state == .closed)
    }
}
