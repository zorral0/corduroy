import Compression
import Foundation

/// A day exported from the Slopes app with Export As > Slopes File.
/// It's a zip holding Metadata.xml, GPS.csv (tidied) and RawGPS.csv (as recorded).
public struct SlopesFile: Sendable {
    public var resort: String
    public var raw: [TrackPoint]
    public var tidied: [TrackPoint]
    /// Seconds ahead of GMT where the day was skied.
    public var secondsFromGMT: Int
    /// The lifts and runs Slopes worked out for itself.
    public var segments: [Segment]

    public enum Problem: Error { case notASlopesFile, damaged }

    public init(contentsOf url: URL) throws {
        try self.init(data: Data(contentsOf: url))
    }

    public init(data: Data) throws {
        let files = try Zip.read(data)
        guard let meta = files["Metadata.xml"], let rawCSV = files["RawGPS.csv"] ?? files["GPS.csv"] else {
            throw Problem.notASlopesFile
        }
        let reader = MetadataReader()
        let parser = XMLParser(data: meta)
        parser.delegate = reader
        guard parser.parse() else { throw Problem.damaged }
        resort = reader.resort
        secondsFromGMT = reader.secondsFromGMT
        segments = reader.segments
        raw = Self.points(rawCSV)
        tidied = files["GPS.csv"].map(Self.points) ?? raw
    }

    /// time, latitude, longitude, altitude, course, speed, horizontal accuracy, vertical accuracy.
    /// Slopes writes -1 where the phone didn't know the course or speed.
    public static func points(_ csv: Data) -> [TrackPoint] {
        String(decoding: csv, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { line in
            let v = line.split(separator: ",", omittingEmptySubsequences: false).map { Double($0) }
            guard v.count >= 8, let t = v[0], let lat = v[1], let lon = v[2], let alt = v[3] else { return nil }
            func known(_ x: Double?) -> Double? { x.flatMap { $0 < 0 ? nil : $0 } }
            return TrackPoint(time: t, latitude: lat, longitude: lon, altitude: alt, course: known(v[4]),
                              speed: known(v[5]), horizontalAccuracy: v[6] ?? -1, verticalAccuracy: v[7] ?? -1)
        }
    }
}

extension SlopesFile {
    /// One reading as a line of track.csv, in the same columns Slopes uses.
    public static func line(_ p: TrackPoint) -> String {
        [p.time, p.latitude, p.longitude, p.altitude, p.course ?? -1, p.speed ?? -1,
         p.horizontalAccuracy, p.verticalAccuracy].map { String($0) }.joined(separator: ",")
    }
}

private final class MetadataReader: NSObject, XMLParserDelegate {
    var resort = ""
    var secondsFromGMT = 0
    var segments: [Segment] = []

    private let dates: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return f
    }()

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes a: [String: String]) {
        if name == "Activity" {
            resort = a["locationName"] ?? ""
            secondsFromGMT = Int((a["timeZoneOffset"].flatMap(Double.init) ?? 0) * 3600)
        }
        guard name == "Action", let start = a["start"].flatMap(dates.date), let end = a["end"].flatMap(dates.date),
              let kind: Segment.Kind = a["type"] == "Lift" ? .lift : a["type"] == "Run" ? .run : nil else { return }
        func number(_ key: String) -> Double { a[key].flatMap(Double.init) ?? 0 }
        segments.append(Segment(kind: kind, start: start.timeIntervalSince1970, end: end.timeIntervalSince1970,
                                vertical: number("vertical"), distance: number("distance"),
                                topSpeed: number("topSpeed"), movingTime: number("duration")))
    }
}

/// Just enough of the zip format to open a Slopes file.
enum Zip {
    static let largest = 200_000_000

    static func read(_ data: Data) throws -> [String: Data] {
        let b = [UInt8](data)
        func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }

        // The table of contents is found from a marker near the end of the file.
        guard b.count >= 22,
              let end = stride(from: b.count - 22, through: max(0, b.count - 65_557), by: -1)
                .first(where: { u32($0) == 0x0605_4b50 }) else { throw SlopesFile.Problem.notASlopesFile }

        var files: [String: Data] = [:]
        var at = u32(end + 16)
        for _ in 0..<u16(end + 10) {
            guard at + 46 <= b.count, u32(at) == 0x0201_4b50 else { throw SlopesFile.Problem.damaged }
            let method = u16(at + 10), packed = u32(at + 20), size = u32(at + 24)
            let nameLength = u16(at + 28), local = u32(at + 42)
            guard at + 46 + nameLength <= b.count, local + 30 <= b.count, size <= largest else {
                throw SlopesFile.Problem.damaged
            }
            let name = String(decoding: b[(at + 46)..<(at + 46 + nameLength)], as: UTF8.self)
            let from = local + 30 + u16(local + 26) + u16(local + 28)
            guard from + packed <= b.count else { throw SlopesFile.Problem.damaged }
            let body = Array(b[from..<(from + packed)])
            switch method {
            case 0: files[name] = Data(body)
            case 8: files[name] = try inflate(body, size)
            default: throw SlopesFile.Problem.damaged
            }
            at += 46 + nameLength + u16(at + 30) + u16(at + 32)
        }
        return files
    }

    static func inflate(_ packed: [UInt8], _ size: Int) throws -> Data {
        guard size > 0 else { return Data() }
        var out = [UInt8](repeating: 0, count: size)
        let written = compression_decode_buffer(&out, size, packed, packed.count, nil, COMPRESSION_ZLIB)
        guard written == size else { throw SlopesFile.Problem.damaged }
        return Data(out)
    }
}
