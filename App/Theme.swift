import SkiCore
import SwiftUI

extension Color {
    /// A color that follows light and dark mode.
    init(_ light: UInt32, _ dark: UInt32) {
        func part(_ hex: UInt32, _ shift: UInt32) -> CGFloat { CGFloat(hex >> shift & 255) / 255 }
        self.init(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: part(hex, 16), green: part(hex, 8), blue: part(hex, 0), alpha: 1)
        })
    }
}

/// Green, blue and black only ever mean how hard a trail is. The accent color is for things you can tap.
extension Optional where Wrapped == Difficulty {
    var color: Color {
        switch self {
        case .novice, .easy: Color(0x17803D, 0x3CC46C)
        case .intermediate: Color(0x1D5FD1, 0x5C9BFF)
        case .advanced, .expert, .freeride: Color(0x16161A, 0xF2F2F5)
        case nil: Color(0x6B7280, 0x9AA0AB)
        }
    }

    var label: String {
        switch self {
        case .novice: "Beginner"
        case .easy: "Easy"
        case .intermediate: "Intermediate"
        case .advanced: "Advanced"
        case .expert: "Expert"
        case .freeride: "Off-piste"
        case nil: "Unrated"
        }
    }

    var isBlack: Bool { self == .advanced || self == .expert || self == .freeride }

    /// The North American trail signs. Shape as well as color, so it reads without color vision.
    @ViewBuilder var sign: some View {
        switch self {
        case .novice, .easy: Image(systemName: "circle.fill")
        case .intermediate: Image(systemName: "square.fill")
        case .advanced: BlackDiamond()
        case .expert, .freeride:
            HStack(spacing: -1) { BlackDiamond(); BlackDiamond() }.imageScale(.small)
        case nil: Image(systemName: "circle.dashed")
        }
    }
}

/// Black in dark mode too, with the color around it as its edge.
private struct BlackDiamond: View {
    var body: some View {
        Image(systemName: "diamond.fill").overlay { Image(systemName: "diamond.fill").scaleEffect(0.68).foregroundStyle(Color(0x16161A, 0x0A0B0D)) }
    }
}

enum Show {
    static var metric: Bool { Locale.current.measurementSystem == .metric }

    static func height(_ meters: Double) -> String {
        metric ? "\(Int(meters.rounded()).formatted()) m" : "\(Int((meters * 3.28084).rounded()).formatted()) ft"
    }
    static func runs(_ n: Int) -> String { "\(n.formatted()) \(n == 1 ? "run" : "runs")" }
    static func distance(_ meters: Double) -> String {
        let x = metric ? meters / 1000 : meters / 1609.344
        return x.formatted(.number.precision(.fractionLength(1))) + (metric ? " km" : " mi")
    }
    static func speed(_ perSecond: Double) -> String {
        metric ? "\(Int((perSecond * 3.6).rounded())) km/h" : "\(Int((perSecond * 2.23694).rounded())) mph"
    }
    /// To a tenth, for a run's own numbers.
    static func fine(_ perSecond: Double) -> String {
        (metric ? perSecond * 3.6 : perSecond * 2.23694).formatted(.number.precision(.fractionLength(1))) + (metric ? " km/h" : " mph")
    }
    static func span(_ seconds: TimeInterval) -> String {
        let m = Int((seconds / 60).rounded())
        return m >= 60 ? "\(m / 60)h \(m % 60)min" : "\(m)min"
    }
    /// Such as "7min 26s", for one run.
    static func lap(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds).rounded())
        return s >= 3600 ? span(seconds) : s >= 60 ? "\(s / 60)min \(s % 60)s" : "\(s)s"
    }
    /// Such as "7:26", for tables and clocks.
    static func minutes(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds).rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
    /// With seconds, for a replay's clock.
    static func exact(_ t: TimeInterval, _ zone: TimeZone) -> String {
        var style = Date.FormatStyle.dateTime.hour().minute().second()
        style.timeZone = zone
        return Date(timeIntervalSince1970: t).formatted(style)
    }
    static func time(_ t: TimeInterval, _ zone: TimeZone) -> String {
        var style = Date.FormatStyle.dateTime.hour().minute()
        style.timeZone = zone
        return Date(timeIntervalSince1970: t).formatted(style)
    }
    /// With the year, for anything that leaves the app.
    static func fullDate(_ day: SkiDay) -> String {
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day().year()
        style.timeZone = day.timeZone
        return Date(timeIntervalSince1970: day.start).formatted(style)
    }
    static func shortDate(_ day: SkiDay) -> String {
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day()
        style.timeZone = day.timeZone
        return Date(timeIntervalSince1970: day.start).formatted(style)
    }
    static func date(_ day: SkiDay) -> String {
        var style = Date.FormatStyle.dateTime.weekday(.wide).month(.wide).day()
        style.timeZone = day.timeZone
        return Date(timeIntervalSince1970: day.start).formatted(style)
    }
}

extension SkiDay.Leg {
    var title: String {
        switch segment.kind {
        case .lift: lift ?? (segment.inferred ? "Lift while the phone was off" : "Lift")
        case .run: mainTrail?.name ?? "Run"
        case .climb: "Climb"
        }
    }
}

extension Gear {
    var label: String {
        switch self {
        case .skis: "Skis"
        case .snowboard: "Snowboard"
        case .telemark: "Telemark Skis"
        case .monoski: "Monoski"
        case .sitski: "Sit-ski"
        case .snowbike: "Snowbike"
        case .other: "Something Else"
        case .touring: "Touring Skis"
        case .splitboard: "Splitboard"
        case .snowshoes: "Snowshoes"
        }
    }
    var symbol: String {
        switch self {
        case .snowboard, .splitboard: "figure.snowboarding"
        case .snowbike: "bicycle"
        case .sitski: "figure.seated.side"
        case .touring: "figure.skiing.crosscountry"
        case .snowshoes: "figure.hiking"
        case .other: "snowflake"
        default: "figure.skiing.downhill"
        }
    }

    static let downhill: [Gear] = [.skis, .snowboard, .telemark, .monoski, .sitski, .snowbike, .other]
    static let uphill: [Gear] = [.touring, .splitboard, .snowshoes]

    /// The one used last, for the next recording.
    static var chosen: Gear {
        get { UserDefaults.standard.string(forKey: "gear").flatMap(Gear.init) ?? .skis }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "gear") }
    }
}
