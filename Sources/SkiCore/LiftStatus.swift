import Foundation

/// Whether a lift or run is open right now.
public enum OpenState: String, Codable, CaseIterable, Sendable {
    case open
    /// Stopped for now, usually for wind.
    case hold
    /// Due to open later today.
    case scheduled
    case closed
    /// The source used a word we don't know. Better shown as unknown than guessed at.
    case unknown

    init(word: String) { self = OpenState(rawValue: word.lowercased()) ?? .unknown }
}

/// What a resort last said about its lifts and runs.
public struct LiftReport: Codable, Hashable, Sendable {
    public struct Item: Codable, Hashable, Identifiable, Sendable {
        public var name: String
        public var state: OpenState
        /// Nil when the source doesn't say.
        public var groomed: Bool?
        public var id: String { name }

        public init(name: String, state: OpenState, groomed: Bool? = nil) {
            self.name = name
            self.state = state
            self.groomed = groomed
        }
    }

    public var resort: String
    public var lifts: [Item]
    /// Nil when the source doesn't report runs, which isn't the same as none being open.
    public var trails: [Item]?
    /// When the source last checked with the resort, if it says.
    public var checked: Date?
    /// The resort's own time on its report, if it gives one. It can be days old while nothing changes.
    public var reported: Date?
    /// The resort's own page.
    public var link: URL?
    /// To show next to the lifts.
    public var credit: String

    public init(resort: String, lifts: [Item], trails: [Item]? = nil, checked: Date? = nil, reported: Date? = nil,
                link: URL? = nil, credit: String) {
        self.resort = resort
        self.lifts = lifts
        self.trails = trails
        self.checked = checked
        self.reported = reported
        self.link = link
        self.credit = credit
    }

    public var openLifts: Int { lifts.filter { $0.state == .open }.count }

    /// Finds a lift from the map by name, letting accents, capitals and punctuation differ. Nil when there's no match.
    public func state(ofLift name: String) -> OpenState? {
        lifts.first { Self.plain($0.name) == Self.plain(name) }?.state
    }

    private static func plain(_ name: String) -> String {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en"))
            .filter { $0.isLetter || $0.isNumber }
    }
}

/// A source asked by its own short name for a resort. To ask by name and place, use `ResortStatusClient`.
public protocol LiftStatusSource: Sendable {
    /// `resort` is the source's own short name for it, such as "tremblant".
    func report(for resort: String) async throws -> LiftReport
}

/// Stands in when there's no source. Always says so, and never shows made-up lifts.
public struct NoLiftStatus: LiftStatusSource {
    public init() {}
    public func report(for resort: String) async throws -> LiftReport { throw FeedError.noSource }
}

/// A copy of Liftie (github.com/pirxpilot/liftie, BSD-3) that someone runs themselves.
///
/// Don't point this at liftie.info. Its robots.txt closes `/api` to automated callers and a bot check turns the app
/// away, so using it needs its owner's permission first. A copy also fetches each resort's own page, so whoever runs
/// it has to check that resort's terms.
public struct LiftieServer: LiftStatusSource {
    public var server: URL
    private let load: FeedLoader

    public init(server: URL, load: @escaping FeedLoader = Feed.load) {
        self.server = server
        self.load = load
    }

    private struct Answer: Decodable {
        struct Lifts: Decodable { var status: [String: String]? }
        var name: String
        var href: String?
        var lifts: Lifts?
        /// Milliseconds since 1970 for each part of the answer. 0 means never.
        var timestamp: [String: Double]?
    }

    public func report(for resort: String) async throws -> LiftReport {
        let data = try await Feed.get(server.appending(components: "api", "resort", resort), with: load)
        let answer = try Feed.decode(Answer.self, from: data)
        // Liftie leaves the list empty when it couldn't read the resort's page.
        guard let status = answer.lifts?.status, !status.isEmpty else { throw FeedError.notPublished }
        let checked = answer.timestamp?["lifts"].flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil }
        return LiftReport(
            resort: answer.name,
            lifts: status.map { LiftReport.Item(name: $0.key, state: OpenState(word: $0.value)) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
            checked: checked, link: answer.href.flatMap(URL.init(string:)), credit: "Lift status provided by Liftie")
    }
}

/// Lift status with a saved copy. Lifts change by the minute, so the copy is dropped after an hour.
public struct LiftStatusClient: Sendable {
    private let source: any LiftStatusSource
    private let cache: FeedCache

    public init(source: any LiftStatusSource = NoLiftStatus(), cache: FeedCache = .standard) {
        self.source = source
        self.cache = cache
    }

    public func status(for resort: String, maxAge: TimeInterval = 120, now: Date = Date()) async throws -> Fetched<LiftReport> {
        // The name goes into a file name, so keep it to plain characters.
        let key = "lifts-1_" + resort.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        return try await cache.value(key, maxAge: maxAge, keepFor: 3600, now: now) {
            try await source.report(for: resort)
        }
    }
}
