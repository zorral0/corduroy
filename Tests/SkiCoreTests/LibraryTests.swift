import Foundation
import Testing
@testable import SkiCore

@Suite struct LibraryTests {
    @Test func gpxThereAndBack() throws {
        let items = [
            SavedItem(name: "Hut & <view>", notes: "Bring cash", shape: .place, path: [Coordinate(46.21, -74.55)]),
            SavedItem(name: "Tree line", shape: .route, path: [Coordinate(46.21, -74.55), Coordinate(46.22, -74.56), Coordinate(46.23, -74.56)]),
        ]
        let back = try MapFile.read(Data(MapFile.gpx(items).utf8)).items
        #expect(back.map(\.name) == items.map(\.name))
        #expect(back.map(\.path) == items.map(\.path))
        #expect(back.map(\.shape) == [.place, .route])
        #expect(back[0].notes == "Bring cash")
    }

    @Test func recordingThereAndBack() throws {
        var d = PretendDay()
        d.wait(60); d.lift(); d.wait(30); d.ski(); d.wait(60)
        let read = try MapFile.read(Data(MapFile.gpx(track: d.points, name: "Test").utf8))
        let track = try #require(read.recordings.first).track
        #expect(read.items.isEmpty)
        #expect(track.count == d.points.count)
        #expect(Detector.detect(track).map(\.kind) == [.lift, .run])
    }

    @Test func kmlFoldersPlacesAndAreas() throws {
        let kml = """
        <?xml version="1.0"?><kml xmlns="http://www.opengis.net/kml/2.2"><Document><name>My map</name>
        <Folder><name>Glades</name>
        <Placemark><name>Drop in</name><Point><coordinates>-74.55,46.21,800</coordinates></Point></Placemark>
        <Placemark><name>The gully</name><description>Steep</description><LineString><coordinates>
          -74.55,46.21,800 -74.56,46.22,700
          -74.57,46.23,600</coordinates></LineString></Placemark>
        <Placemark><name>Bowl</name><Polygon><outerBoundaryIs><LinearRing><coordinates>-74,46 -74.1,46 -74.1,46.1 -74,46</coordinates></LinearRing></outerBoundaryIs>
          <innerBoundaryIs><LinearRing><coordinates>-74.05,46.05 -74.06,46.05 -74.05,46.06</coordinates></LinearRing></innerBoundaryIs></Polygon></Placemark>
        </Folder></Document></kml>
        """
        let items = try MapFile.read(Data(kml.utf8)).items
        #expect(items.map(\.name) == ["Drop in", "The gully", "Bowl"])
        #expect(items.map(\.shape) == [.place, .route, .area])
        #expect(items.map(\.path.count) == [1, 3, 4])
        #expect(items.allSatisfy { $0.collection == "Glades" })
        #expect(items[1].path[0] == Coordinate(46.21, -74.55))
    }

    @Test func longDecimalsInTimes() throws {
        let points = (0..<20).map { "<trkpt lat=\"46.\($0 + 10)\" lon=\"-74\"><ele>500</ele><time>2026-12-22T14:00:\(String(format: "%02d", $0)).123456Z</time></trkpt>" }
        let gpx = "<gpx><trk><trkseg>\(points.joined())</trkseg></trk></gpx>"
        #expect(try MapFile.read(Data(gpx.utf8)).recordings.first?.track.count == 20)
    }

    @Test func otherFilesAreRefused() {
        #expect(throws: MapFile.Problem.self) { try MapFile.read(Data("hello".utf8)) }
        #expect(throws: MapFile.Problem.self) { try MapFile.read(Data("<html><p>hi</p></html>".utf8)) }
        #expect(throws: MapFile.Problem.self) { try MapFile.read(Data("<gpx></gpx>".utf8)) }
    }
}

@Suite struct ProfileTests {
    // A plane that drops 0.2 m for every meter south.
    let plane = { (lat: Double, _: Double) -> Double? in lat > 45 ? (lat - 46) * 111_195 * 0.2 + 500 : nil }

    @Test func evenSlope() throws {
        let p = try #require(Profile([Coordinate(46.01, -74), Coordinate(46, -74)], height: plane))
        #expect(abs(p.length - 1112) < 5)
        #expect(abs(p.drop - 222) < 4)
        #expect(p.climb == 0)
        #expect(abs(p.average - 11.3) < 0.2)
        #expect(abs(p.steepest - 11.3) < 0.5)
    }

    @Test func offTheKnownGround() {
        #expect(Profile([Coordinate(46, -74), Coordinate(44.9, -74)], height: plane) == nil)
        #expect(Profile([Coordinate(46, -74)], height: plane) == nil)
    }

    @Test func piecesJoinTopToBottom() {
        func piece(_ id: Int, _ a: Double, _ b: Double) -> Trail {
            Trail(id: id, name: "Long One", difficulty: .easy, path: [Coordinate(a, -74), Coordinate(b, -74)], isArea: false, gladed: false, lit: false, groomed: nil)
        }
        let map = ResortMap(trails: [piece(1, 46.01, 46.0), piece(2, 46.03, 46.02), piece(3, 46.02, 46.01)], lifts: [])
        #expect(map.line(of: "Long One", height: plane).map(\.latitude) == [46.03, 46.02, 46.01, 46.0])
    }
}
