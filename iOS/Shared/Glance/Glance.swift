import Foundation
import SkiCore

/// What the widgets show. The app writes it, the widgets only read it, and it never holds a track.
struct Glance: Codable, Hashable, Sendable {
    struct Season: Codable, Hashable, Sendable {
        var name: String
        var days: Int
        var vertical: Double
        /// When the next season starts, so an old total doesn't hang around all summer.
        var ends: Date
    }

    struct Day: Codable, Hashable, Sendable {
        struct Run: Codable, Hashable, Sendable {
            var vertical: Double
            var difficulty: Difficulty?
        }

        var id: UUID
        var resort: String
        var start: Date
        var secondsFromGMT: Int
        var vertical: Double
        var topSpeed: Double
        var runs: [Run]

        var date: String {
            var style = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day()
            style.timeZone = TimeZone(secondsFromGMT: secondsFromGMT) ?? .gmt
            return start.formatted(style)
        }
        /// Opens the day in the app.
        var link: URL { URL(string: "corduroy://day/\(id.uuidString)")! }
    }

    var season: Season?
    var last: Day?

    init(season: Season? = nil, last: Day? = nil) {
        self.season = season
        self.last = last
    }

    init(_ days: [SkiDay]) {
        guard let latest = days.max(by: { $0.start < $1.start }) else { return }
        let year = SeasonSummary.season(of: latest), all = days.filter { SeasonSummary.season(of: $0) == year }
        season = Season(name: SeasonSummary.label(year), days: all.count,
                        vertical: all.reduce(0) { $0 + $1.vertical },
                        ends: Calendar(identifier: .gregorian).date(from: DateComponents(year: year + 1, month: 7, day: 1)) ?? .distantFuture)
        last = Day(id: latest.id, resort: latest.resort, start: Date(timeIntervalSince1970: latest.start),
                   secondsFromGMT: latest.secondsFromGMT, vertical: latest.vertical, topSpeed: latest.topSpeed,
                   runs: latest.runs.map { Day.Run(vertical: $0.segment.vertical, difficulty: $0.difficulty) })
    }
}

/// The folder the app and its widgets share. Without the App Groups capability there isn't one, and the widgets just ask you to open the app.
enum Shelf {
    static let group = "group.local.corduroy"
    private static var file: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appending(path: "glance.json")
    }

    static func read() -> Glance {
        file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Glance.self, from: $0) } ?? Glance()
    }

    static func write(_ glance: Glance) {
        guard let file, let data = try? JSONEncoder().encode(glance) else { return }
        try? data.write(to: file, options: .atomic)
    }
}
