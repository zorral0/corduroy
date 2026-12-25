import Foundation
import Testing
@testable import SkiCore

/// Pretends to be WorldCover's server, with pictures made of plain squares.
private final class PretendPictures: @unchecked Sendable {
    /// What fills each square, by picture and position. A square that isn't here is empty in the file's own list.
    var squares: [String: [Int: UInt8]] = [:]
    var asked: [String] = []
    private let lock = NSLock()

    private func body(_ fill: UInt8) -> Data {
        let plain = Data(repeating: fill, count: LandCoverLoader.tile * LandCoverLoader.tile)
        return Data([0x78, 0x9C]) + ((try? (plain as NSData).compressed(using: .zlib) as Data) ?? Data())
    }

    private func file(_ name: String) -> Data {
        func number(_ n: Int, _ bytes: Int) -> Data { Data((0..<bytes).map { UInt8(n >> (8 * $0) & 255) }) }
        let count = 36 * 36, lists = 100
        var offsets = [Int](repeating: 0, count: count), lengths = offsets, bodies = Data()
        for (at, fill) in (squares[name] ?? [:]).sorted(by: { $0.key < $1.key }) {
            let b = body(fill)
            (offsets[at], lengths[at]) = (65_536 + bodies.count, b.count)
            bodies += b
        }
        var head = Data([0x49, 0x49, 42, 0]) + number(8, 4) + number(2, 2)
        head += number(324, 2) + number(4, 2) + number(count, 4) + number(lists, 4)
        head += number(325, 2) + number(4, 2) + number(count, 4) + number(lists + count * 4, 4)
        head += Data(count: lists - head.count)
        for n in offsets + lengths { head += number(n, 4) }
        return head + Data(count: 65_536 - head.count) + bodies
    }

    func loader() -> LandCoverLoader {
        LandCoverLoader(cache: .temporaryDirectory.appending(path: "cover-\(UUID())")) { [self] url, bytes in
            let name = String(url.lastPathComponent.dropFirst("ESA_WorldCover_10m_2021_v200_".count).prefix(7))
            lock.withLock { asked.append("\(name) \(bytes.lowerBound)") }
            guard squares[name] != nil else { throw LandCoverLoader.Problem.nothingThere }
            return file(name).subdata(in: bytes)
        }
    }
}

@Suite struct LandCoverTests {
    // 46.5 north is row 18,000 of both pictures, in the 18th row of squares. 72 west is where they meet.
    let across = GeoBox(south: 46.499, west: -72.002, north: 46.501, east: -71.998)
    let row = 17 * 36

    @Test func picturesAreNamedByTheirSouthwestCorner() {
        #expect(LandCoverLoader.name(35, 14) == "N45W075")
        #expect(LandCoverLoader.name(108, 41) == "S36E144")
    }

    @Test func boxAcrossTwoPictures() async throws {
        let pictures = PretendPictures()
        pictures.squares = ["N45W075": [row + 35: 10], "N45W072": [row: 80]]
        let cover = try await pictures.loader().cover(for: across)
        #expect(cover.kind(latitude: 46.5, longitude: -72.001) == .forest)
        #expect(cover.kind(latitude: 46.5, longitude: -71.999) == .water)
        #expect(cover.forest(latitude: 46.5, longitude: -72.001) == 1)
        #expect(cover.forest(latitude: 46.5, longitude: -71.999) == 0)
        #expect(abs(cover.forest(latitude: 46.5, longitude: -72) - 0.5) < 0.01)
        // Outside what was asked for, there's nothing to say.
        #expect(cover.kind(latitude: 46.6, longitude: -72.001) == .open)
    }

    @Test func missingSquareAndMissingPictureAreOpenGround() async throws {
        let pictures = PretendPictures()
        pictures.squares = ["N45W075": [:]]
        let cover = try await pictures.loader().cover(for: across)
        #expect(cover.kind(latitude: 46.5, longitude: -72.001) == .open)
        #expect(cover.kind(latitude: 46.5, longitude: -71.999) == .open)
    }

    @Test func keepsWhatItFetched() async throws {
        let pictures = PretendPictures()
        pictures.squares = ["N45W075": [row + 35: 10], "N45W072": [row: 80]]
        let loader = pictures.loader()
        _ = try await loader.cover(for: across)
        #expect(pictures.asked.count == 4)
        _ = try await loader.cover(for: across)
        #expect(pictures.asked.count == 4)
    }

    @Test func otherFilesAndHugeBoxesAreRefused() async {
        let junk = LandCoverLoader(cache: .temporaryDirectory.appending(path: "cover-\(UUID())")) { _, bytes in Data(count: bytes.count) }
        await #expect(throws: LandCoverLoader.Problem.unreadable) { try await junk.cover(for: across) }
        await #expect(throws: LandCoverLoader.Problem.tooBig) { try await junk.cover(for: GeoBox(south: 45, west: -74, north: 46, east: -72)) }
    }
}
