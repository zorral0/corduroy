import Foundation
import SkiCore

/// One day's files on the watch: about.json, track.csv and heart.csv in a folder of their own.
final class Recording {
    struct About: Codable {
        var id: UUID
        var sport: Sport
        var secondsFromGMT: Int
        var finished: Bool
    }

    static let folder = URL.documentsDirectory.appending(path: "Recordings")

    private(set) var about: About
    let place: URL
    private var trackFile: FileHandle?
    private var heartFile: FileHandle?

    var id: UUID { about.id }

    init(sport: Sport) throws {
        about = About(id: UUID(), sport: sport, secondsFromGMT: TimeZone.current.secondsFromGMT(), finished: false)
        place = Self.folder.appending(path: about.id.uuidString)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try Data().write(to: place.appending(path: "track.csv"))
        try Data().write(to: place.appending(path: "heart.csv"))
        try save()
        try open()
    }

    private init(at place: URL) throws {
        self.place = place
        about = try JSONDecoder().decode(About.self, from: Data(contentsOf: place.appending(path: "about.json")))
        if !about.finished { try open() }
    }

    static func all() -> [Recording] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).compactMap { try? Recording(at: $0) }
    }

    static func unfinished() -> Recording? { all().filter { !$0.about.finished }.max { $0.started < $1.started } }

    private var started: Date { (try? FileManager.default.attributesOfItem(atPath: place.path)[.creationDate] as? Date) ?? .distantPast }

    func add(_ p: TrackPoint) { try? trackFile?.write(contentsOf: Data((SlopesFile.line(p) + "\n").utf8)) }
    func add(_ r: HeartReading) { try? heartFile?.write(contentsOf: Data((HeartFile.line(r) + "\n").utf8)) }

    func track() -> [TrackPoint] { (try? Data(contentsOf: place.appending(path: "track.csv"))).map(SlopesFile.points) ?? [] }

    func finish() {
        try? trackFile?.close()
        try? heartFile?.close()
        trackFile = nil
        heartFile = nil
        about.finished = true
        try? save()
    }

    /// Everything in one squeezed file, ready to send.
    func packed() throws -> URL {
        let file = place.appending(path: "packed")
        if !FileManager.default.fileExists(atPath: file.path) {
            let day = WatchDay(id: id, sport: about.sport, secondsFromGMT: about.secondsFromGMT, track: track(),
                               heart: HeartFile.read(place.appending(path: "heart.csv")))
            try day.packed().write(to: file, options: .atomic)
        }
        return file
    }

    private func save() throws { try JSONEncoder().encode(about).write(to: place.appending(path: "about.json"), options: .atomic) }

    private func open() throws {
        trackFile = try FileHandle(forWritingTo: place.appending(path: "track.csv"))
        heartFile = try FileHandle(forWritingTo: place.appending(path: "heart.csv"))
        try trackFile?.seekToEnd()
        try heartFile?.seekToEnd()
    }
}
