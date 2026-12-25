import Foundation
import SkiCore

/// What the watch tells the phone while the phone records: the heartbeats since last time, and the energy burned so far.
struct WristNews: Codable, Sendable {
    var beats: [HeartReading]
    /// Kilocalories since the watch began.
    var energy: Double
}

/// What the phone tells the watch, so a glance at the wrist is enough and the phone can stay in its pocket.
struct HillNews: Codable, Equatable, Sendable {
    var title: String
    var runs: Int
    var vertical: Double
    var topSpeed: Double
    var speed: Double
}
