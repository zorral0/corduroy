import ActivityKit
import SkiCore
import SwiftUI
import WidgetKit

@main struct CorduroyWidgets: WidgetBundle {
    var body: some Widget {
        SeasonWidget()
        LastDayWidget()
        OnTheHillActivity()
    }
}

// MARK: What they show

struct GlanceEntry: TimelineEntry {
    var date: Date
    var glance: Glance
}

struct GlanceProvider: TimelineProvider {
    /// Made-up numbers for the widget gallery, before there's a real day.
    static let sample = Glance(
        season: .init(name: "2026–27", days: 12, vertical: 58_400, ends: .distantFuture),
        last: .init(id: UUID(), resort: "Your Mountain", start: .now, secondsFromGMT: TimeZone.current.secondsFromGMT(),
                    vertical: 4_820, topSpeed: 16, runs: [
                        .init(vertical: 330, difficulty: .easy), .init(vertical: 260, difficulty: .intermediate),
                        .init(vertical: 260, difficulty: .advanced), .init(vertical: 510, difficulty: .intermediate),
                        .init(vertical: 330, difficulty: .easy), .init(vertical: 620, difficulty: .intermediate),
                    ]))

    func placeholder(in context: Context) -> GlanceEntry { GlanceEntry(date: .now, glance: Self.sample) }

    func getSnapshot(in context: Context, completion: @escaping (GlanceEntry) -> Void) {
        let real = Shelf.read()
        completion(GlanceEntry(date: .now, glance: context.isPreview && real.last == nil ? Self.sample : real))
    }

    /// The app asks for a refresh when the logbook changes. The only thing time changes is the season ending.
    func getTimeline(in context: Context, completion: @escaping (Timeline<GlanceEntry>) -> Void) {
        let now = GlanceEntry(date: .now, glance: Shelf.read())
        var entries = [now]
        if let ends = now.glance.season?.ends {
            var over = now
            over.date = max(ends, .now)
            over.glance.season = nil
            if ends > .now { entries.append(over) } else { entries = [over] }
        }
        completion(Timeline(entries: entries, policy: .never))
    }
}

// MARK: Season

struct SeasonWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Season", provider: GlanceProvider()) { SeasonView(season: $0.glance.season).containerBackground(Color.card, for: .widget) }
            .configurationDisplayName("Season")
            .description("Days and vertical so far this season.")
            .supportedFamilies([.systemSmall, .accessoryRectangular, .accessoryInline, .accessoryCircular])
    }
}

private struct SeasonView: View {
    @Environment(\.widgetFamily) private var family
    let season: Glance.Season?

    var body: some View {
        switch family {
        case .accessoryInline:
            if let season { Text("^[\(season.days) day](inflect: true), \(Units.height(season.vertical))") } else { Text("No ski days yet") }
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Text("\(season?.days ?? 0)").font(.title2.weight(.semibold)).monospacedDigit()
                    Text(season?.days == 1 ? "day" : "days").font(.caption2)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("^[\(season?.days ?? 0) ski day](inflect: true) this season")
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text(season.map { "Season \($0.name)" } ?? "This season").font(.headline).widgetAccentable()
                if let season {
                    Text("^[\(season.days) day](inflect: true)")
                    Text("\(Units.height(season.vertical)) down").monospacedDigit()
                } else {
                    Text("No ski days yet")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            VStack(alignment: .leading, spacing: 0) {
                Text(season?.name ?? "This season").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if let season {
                    Figure(value: Units.height(season.vertical), name: "vertical", symbol: "arrow.down", style: .title2)
                    Figure(value: "\(season.days)", name: season.days == 1 ? "day" : "days", symbol: "calendar", style: .title2).padding(.top, 10)
                } else {
                    Text("Your first day starts the count.").font(.subheadline)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}

// MARK: Last day

struct LastDayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LastDay", provider: GlanceProvider()) {
            LastDayView(day: $0.glance.last).containerBackground(Color.card, for: .widget).widgetURL($0.glance.last?.link)
        }
        .configurationDisplayName("Last Day")
        .description("Your most recent day, run by run.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

private struct LastDayView: View {
    @Environment(\.widgetFamily) private var family
    let day: Glance.Day?

    var body: some View {
        if let day {
            switch family {
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 3) {
                    Text(day.resort).font(.headline).lineLimit(1).widgetAccentable()
                    RunBars(runs: day.runs).frame(height: 18)
                    Text("^[\(day.runs.count) run](inflect: true), \(Units.height(day.vertical))").font(.caption).monospacedDigit().lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            case .systemMedium:
                VStack(alignment: .leading, spacing: 0) {
                    heading(day)
                    Spacer(minLength: 8)
                    RunBars(runs: day.runs).frame(height: 38)
                    Spacer(minLength: 8)
                    Strip(runs: day.runs.count, vertical: day.vertical, topSpeed: day.topSpeed)
                }
            default:
                VStack(alignment: .leading, spacing: 0) {
                    heading(day)
                    Spacer(minLength: 6)
                    RunBars(runs: day.runs).frame(height: 32)
                    Spacer(minLength: 6)
                    Figure(value: Units.height(day.vertical), name: "in \(day.runs.count) \(day.runs.count == 1 ? "run" : "runs")", symbol: "arrow.down")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            Text("Record or import a day and it shows up here.").font(.subheadline)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    private func heading(_ day: Glance.Day) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(day.resort).font(.subheadline.weight(.semibold)).lineLimit(family == .systemMedium ? 1 : 2)
            Text(day.date).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// One bar a run, hanging down as far as the run dropped.
private struct RunBars: View {
    let runs: [Glance.Day.Run]

    var body: some View {
        Canvas { context, size in
            guard let most = runs.map(\.vertical).max(), most > 0 else { return }
            // A big day gets thinner bars rather than losing its last runs.
            let slot = min(11, size.width / CGFloat(runs.count)), width = max(1, min(5, slot * 0.6))
            for (i, run) in runs.enumerated() {
                let bar = CGRect(x: CGFloat(i) * slot, y: 0, width: width, height: max(width, size.height * run.vertical / most))
                context.fill(Path(roundedRect: bar, cornerRadius: width * 0.4), with: .color(.riding))
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: While recording

struct OnTheHillActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: OnTheHill.self) { context in
            LockScreen(state: context.state, stale: context.isStale).activityBackgroundTint(.card)
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading, priority: 1) {
                    HStack(spacing: 8) {
                        Sign(state: s)
                        Text(s.title).font(.headline).lineLimit(1)
                    }
                    .padding(.leading, 4)
                    .dynamicIsland(verticalPlacement: .belowIfTooWide)
                }
                DynamicIslandExpandedRegion(.bottom) { Strip(runs: s.runs, vertical: s.vertical, topSpeed: s.topSpeed).padding(.horizontal, 4) }
            } compactLeading: {
                Sign(state: s)
            } compactTrailing: {
                // Beside another app's activity there's only room for the number.
                let height = Units.height(s.vertical)
                ViewThatFits(in: .horizontal) {
                    Text(height)
                    Text(height.prefix { !$0.isWhitespace })
                }
                .monospacedDigit()
            } minimal: {
                Sign(state: s)
            }
            .keylineTint(.riding)
        }
    }
}

private struct LockScreen: View {
    let state: OnTheHill.ContentState
    let stale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if stale {
                Label("Not updating. Open Corduroy to check your recording.", systemImage: "exclamationmark.triangle.fill").font(.subheadline.weight(.semibold))
            } else {
                HStack(spacing: 8) {
                    Sign(state: state)
                    Text(state.title).font(.title3.weight(.semibold)).lineLimit(1)
                }
            }
            Strip(runs: state.runs, vertical: state.vertical, topSpeed: state.topSpeed).opacity(stale ? 0.6 : 1)
        }
        .padding(16)
    }
}

// MARK: Pieces

/// The app's strip of numbers: the value with its unit set smaller, and what it is underneath.
private struct Strip: View {
    var runs: Int
    var vertical, topSpeed: Double

    var body: some View {
        HStack(spacing: 0) {
            Figure(value: "\(runs)", name: runs == 1 ? "run" : "runs", symbol: "number")
            line
            Figure(value: Units.height(vertical), name: "vertical", symbol: "arrow.down")
            line
            Figure(value: Units.speed(topSpeed), name: "top speed", symbol: "gauge.with.needle")
            Spacer(minLength: 0)
        }
    }

    private var line: some View { Rectangle().fill(.quaternary).frame(width: 1, height: 30).padding(.horizontal, 12) }
}

private struct Figure: View {
    var value: String
    var name: String
    var symbol: String
    var style = Font.TextStyle.title3

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            number.monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            HStack(spacing: 3) { Image(systemName: symbol).imageScale(.small).fontWeight(.semibold); Text(name) }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
    }

    private var number: Text {
        let cut = value.lastIndex(where: \.isWhitespace) ?? value.endIndex
        return Text(value[..<cut]).font(.system(style, weight: .semibold)) + Text(value[cut...]).font(.system(.footnote, weight: .semibold))
    }
}

extension Color {
    /// Keep these the same as the app's Pieces.swift.
    static let riding = pair(0xE23744, 0xFF5A63)
    static let lifting = pair(0x2E343B, 0xC9D1D9)
    static let card = pair(0xFFFFFF, 0x1D242B)

    static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        func part(_ hex: UInt32, _ shift: UInt32) -> CGFloat { CGFloat(hex >> shift & 255) / 255 }
        return Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: part(hex, 16), green: part(hex, 8), blue: part(hex, 0), alpha: 1)
        })
    }
}

/// The trail's own sign while skiing, or what else is going on.
private struct Sign: View {
    let state: OnTheHill.ContentState

    var body: some View {
        switch state.doing {
        case .skiing:
            Image(systemName: state.difficulty.shape).foregroundStyle(state.difficulty.tone).accessibilityLabel("Skiing")
        case .lift: Image(systemName: "cablecar.fill").foregroundStyle(Color.lifting).accessibilityLabel("On a lift")
        case .climbing: Image(systemName: "figure.hiking").accessibilityLabel("Climbing")
        case .moving: Image(systemName: "location.fill").accessibilityLabel("Moving")
        case .stopped: Image(systemName: "figure.stand").accessibilityLabel("Stopped")
        case .paused: Image(systemName: "pause.fill").accessibilityLabel("Paused")
        }
    }
}

extension Optional where Wrapped == Difficulty {
    /// The app's trail colors. Keep these the same as `color` in the app's Theme.swift.
    var tone: Color {
        switch self {
        case .novice, .easy: Color.pair(0x17803D, 0x3CC46C)
        case .intermediate: Color.pair(0x1D5FD1, 0x5C9BFF)
        case .advanced, .expert, .freeride: Color.pair(0x16161A, 0xF2F2F5)
        case nil: Color.pair(0x6B7280, 0x9AA0AB)
        }
    }

    var shape: String {
        switch self {
        case .novice, .easy: "circle.fill"
        case .intermediate: "square.fill"
        case .advanced, .expert, .freeride: "diamond.fill"
        case nil: "figure.skiing.downhill"
        }
    }
}
