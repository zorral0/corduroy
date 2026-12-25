import Foundation

/// Meters or feet, the way the person's region writes them. For the widgets and the watch, which don't have the app's own formatting.
enum Units {
    static var metric: Bool { Locale.current.measurementSystem == .metric }

    static func height(_ meters: Double) -> String {
        metric ? "\(Int(meters.rounded()).formatted()) m" : "\(Int((meters * 3.28084).rounded()).formatted()) ft"
    }
    static func speed(_ perSecond: Double) -> String { "\(speedNumber(perSecond)) \(speedUnit)" }
    static func speedNumber(_ perSecond: Double) -> String { "\(Int((perSecond * (metric ? 3.6 : 2.23694)).rounded()))" }
    static var speedUnit: String { metric ? "km/h" : "mph" }
}

/// What's on your feet. Apple Health keeps the two apart.
enum Sport: String, Codable, CaseIterable, Sendable {
    case ski, snowboard
}
