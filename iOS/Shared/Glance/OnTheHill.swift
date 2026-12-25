import ActivityKit
import SkiCore

/// What the Lock Screen and the Dynamic Island show while a day is being recorded.
struct OnTheHill: ActivityAttributes {
    struct ContentState: Codable, Hashable, Sendable {
        enum Doing: String, Codable, Sendable { case skiing, lift, climbing, moving, stopped, paused }

        var doing: Doing
        /// The lift or trail, when the map knows it.
        var name: String?
        var difficulty: Difficulty?
        var runs: Int
        var vertical: Double
        var topSpeed: Double

        var title: String {
            switch doing {
            case .skiing: name ?? "Skiing"
            case .lift: name ?? "On a lift"
            case .climbing: "Climbing"
            case .moving: "Moving"
            case .stopped: "Stopped"
            case .paused: "Paused"
            }
        }
    }
}
