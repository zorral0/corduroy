import Foundation
import SkiCore

/// A day recorded on the watch, as it's sent to the phone.
struct WatchDay: Codable, Sendable {
    /// Also the ID of the workout the watch saves to Apple Health, so the phone knows not to save it twice.
    var id: UUID
    var sport: Sport
    var secondsFromGMT: Int
    var track: [TrackPoint]
    var heart: [HeartReading]

    /// A full day is a few megabytes and mostly repeats itself, so it's squeezed before it goes over Bluetooth.
    func packed() throws -> Data {
        let coder = PropertyListEncoder()
        coder.outputFormat = .binary
        return try (coder.encode(self) as NSData).compressed(using: .lzfse) as Data
    }

    init(packed: Data) throws {
        self = try PropertyListDecoder().decode(Self.self, from: (packed as NSData).decompressed(using: .lzfse) as Data)
    }

    init(id: UUID, sport: Sport, secondsFromGMT: Int, track: [TrackPoint], heart: [HeartReading]) {
        self.id = id
        self.sport = sport
        self.secondsFromGMT = secondsFromGMT
        self.track = track
        self.heart = heart
    }
}

/// Words the watch and the phone use with each other.
enum Wire {
    static let id = "id"
    /// Sent by the phone once a day is safely in its logbook. Only then does the watch let go of its copy.
    static let saved = "saved"
}

/// Heart rate, one "time,rate" per line, kept beside a day's track.
enum HeartFile {
    static func line(_ r: HeartReading) -> String { "\(r.time),\(r.rate)" }

    static func read(_ file: URL) -> [HeartReading] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            let v = line.split(separator: ",").compactMap { Double($0) }
            return v.count == 2 ? HeartReading(time: v[0], rate: v[1]) : nil
        }
    }

    static func write(_ readings: [HeartReading], to file: URL) throws {
        try Data(readings.map(line).joined(separator: "\n").utf8).write(to: file, options: .atomic)
    }
}
