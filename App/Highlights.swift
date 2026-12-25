import SkiCore
import SwiftUI

/// Every run of a stretch of days, first to last, side by side like the ridges a groomer leaves. A gap splits the days.
struct RunField: View {
    let days: [SkiDay]
    var color = Color.riding
    private var count: Int { days.reduce(0) { $0 + $1.runs.count + 1 } }
    var rows: Int { min(6, max(1, Int((Double(count) / 34).rounded(.up)))) }

    var body: some View {
        let runs: [Double?] = days.sorted { $0.start < $1.start }.flatMap { $0.runs.map { Optional($0.segment.vertical) } + [nil] }.dropLast()
        let rows = rows
        Canvas { context, size in
            guard let most = runs.compactMap({ $0 }).max(), most > 0 else { return }
            let across = max(1, Int((Double(runs.count) / Double(rows)).rounded(.up)))
            let slot = min(rows == 1 ? 24 : 14, size.width / CGFloat(across)), width = max(1, slot * 0.6), tall = size.height / CGFloat(rows)
            for (i, run) in runs.enumerated() {
                guard let run else { continue }
                let bar = CGRect(x: CGFloat(i % across) * slot, y: CGFloat(i / across) * tall, width: width, height: max(width, (tall - (rows > 1 ? 10 : 0)) * run / most))
                context.fill(Path(roundedRect: bar, cornerRadius: width * 0.35), with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: Cards the season, highlights and trips share

/// The best of a stretch of days, and how its time was spent. Each number opens the day it came from.
struct BestsCard: View {
    @Environment(\.dynamicTypeSize) private var type
    let summary: SeasonSummary
    let open: (SkiDay) -> Void

    var body: some View {
        let s = summary
        VStack(spacing: 20) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: type.isAccessibilitySize ? 260 : 145), spacing: 10)], spacing: 10) {
                if let d = s.fastestDay { well(Show.speed(s.topSpeed), "top speed", "flame.fill", d) }
                if let d = s.biggestDay { well(Show.height(d.vertical), "biggest day", "calendar", d) }
                if let (d, leg) = s.tallestRun { well(Show.height(leg.segment.vertical), "tallest run", "arrow.down", d) }
                if let (d, leg) = s.longestRun { well(Show.distance(leg.segment.distance), "longest run", "arrow.right", d) }
            }
            TimeSplit(riding: s.skiingTime, lifting: s.liftTime, resting: s.restingTime)
        }
        .cardBox()
    }

    private func well(_ value: String, _ name: String, _ symbol: String, _ day: SkiDay) -> some View {
        Button { open(day) } label: { StatWell(stat: Stat(value: value, name: name, symbol: symbol), opens: true) }
            .buttonStyle(CardButton()).accessibilityHint("Opens \(Show.date(day))")
    }
}

/// Trails or lifts by how often they came up, as their signs.
struct SignsCard<More: View>: View {
    let title: String
    let signs: [SeasonSummary.Tally]
    var lifts = false
    @ViewBuilder var more: More

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(signs.prefix(5)) { t in
                HStack {
                    TrailSign(name: t.name, difficulty: lifts ? nil : .some(t.difficulty))
                    Spacer(minLength: 12)
                    Text("\(t.count)×").font(.headline).monospacedDigit().foregroundStyle(.secondary).accessibilityLabel(t.count == 1 ? "once" : "\(t.count) times")
                }
            }
            more
        }
        .cardBox()
    }
}

extension View {
    /// The scrolling page every one of these screens sits on.
    func page() -> some View {
        frame(maxWidth: 760, alignment: .leading).padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24).frame(maxWidth: .infinity)
    }
}

extension SeasonSummary {
    @MainActor var strip: [Stat] {
        [Stat(value: "\(days)", name: days == 1 ? "day" : "days", symbol: "calendar"),
         Stat(value: runs.formatted(), name: runs == 1 ? "run" : "runs", symbol: "arrow.triangle.2.circlepath"),
         Stat(value: Show.height(vertical), name: "vertical", symbol: "arrow.down"),
         Stat(value: Show.distance(distance), name: "distance", symbol: "arrow.right")]
    }
}

// MARK: Season

/// The season as you'd tell it to a friend.
struct Highlights: View {
    @Environment(AppModel.self) private var model
    let season: Int
    @State private var picture: Image?

    private var days: [SkiDay] { model.days.filter { SeasonSummary.season(of: $0) == season } }

    var body: some View {
        let days = days, s = SeasonSummary(days)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                StatStrip(stats: s.strip).padding(.bottom, 4)
                VStack(alignment: .leading, spacing: 10) {
                    let field = RunField(days: days)
                    field.frame(height: CGFloat(field.rows) * 46)
                    Text("Every run in order. Longer bars drop further.").font(.footnote).foregroundStyle(.secondary)
                }
                .cardBox()
                if let d = s.biggestDay { DayFact(name: "Biggest day", value: Show.height(d.vertical), detail: "\(Show.runs(d.runs.count)) at \(d.resort)", day: d) }
                if let d = s.fastestDay {
                    let run = d.runs.max { $0.segment.topSpeed < $1.segment.topSpeed }
                    DayFact(name: "Fastest", value: Show.speed(d.topSpeed), detail: run.map { "On \($0.title) at \(d.resort)" } ?? d.resort, day: d, run: run?.id)
                }
                if let (d, leg) = s.longestRun { DayFact(name: "Longest run", value: Show.distance(leg.segment.distance), detail: "\(leg.title), \(Show.height(leg.segment.vertical)) down", day: d, run: leg.id) }
                favorites(s)
                comparison(s)
            }
            .page()
        }
        .background(Color.page)
        .navigationTitle("\(SeasonSummary.label(season)) highlights").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let picture { ShareLink("Share a Picture", item: picture, preview: SharePreview("Season \(SeasonSummary.label(season))", image: picture)) }
        }
        .task(id: days) {
            picture = SharePicture.render(TotalsPicture(title: "Season \(SeasonSummary.label(season))", detail: s.resorts.map(\.name).formatted(), days: days))
        }
    }

    @ViewBuilder private func favorites(_ s: SeasonSummary) -> some View {
        let trail = s.trails.first.flatMap { $0.count > 1 ? $0 : nil }, lift = s.lifts.first.flatMap { $0.count > 1 ? $0 : nil }
        if trail != nil || lift != nil {
            VStack(alignment: .leading, spacing: 16) {
                if let trail { favorite("Skied most, \(trail.count) times", TrailSign(name: trail.name, difficulty: .some(trail.difficulty))) }
                if let lift { favorite("Ridden most, \(lift.count) times", TrailSign(name: lift.name)) }
            }
            .cardBox()
        }
    }

    private func favorite(_ words: String, _ sign: TrailSign) -> some View {
        VStack(alignment: .leading, spacing: 6) { Text(words).font(.subheadline).foregroundStyle(.secondary); sign }
    }

    @ViewBuilder private func comparison(_ s: SeasonSummary) -> some View {
        if let past = SeasonSummary.before(season, in: model.days) {
            let p = SeasonSummary(past.days)
            VStack(alignment: .leading, spacing: 14) {
                Text(past.toDate ? "This time last season" : "Against the season before").font(.headline).accessibilityAddTraits(.isHeader)
                HStack(spacing: 16) {
                    key(SeasonSummary.label(season), .riding)
                    key(SeasonSummary.label(season - 1), .resting)
                }
                versus("Days", Double(s.days), Double(p.days)) { "\(Int($0))" }
                versus("Runs", Double(s.runs), Double(p.runs)) { Int($0).formatted() }
                versus("Vertical", s.vertical, p.vertical, Show.height)
                versus("Top speed", s.topSpeed, p.topSpeed, Show.speed)
            }
            .cardBox()
        }
    }

    /// Two bars on the same scale, this season above the last.
    private func versus(_ name: String, _ now: Double, _ then: Double, _ show: @escaping (Double) -> String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.subheadline).foregroundStyle(.secondary)
            ForEach([(now, Color.riding), (then, Color.resting)], id: \.1) { value, color in
                HStack(spacing: 10) {
                    Canvas { context, size in
                        context.fill(Path(roundedRect: CGRect(x: 0, y: 0, width: max(3, size.width * value / max(now, then, 1e-6)), height: size.height), cornerRadius: 3), with: .color(color))
                    }
                    .frame(height: 10)
                    Amount(text: show(value), style: .subheadline).frame(minWidth: 84, alignment: .trailing)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name): \(show(now)) this season, \(show(then)) last season")
    }

    private func key(_ name: String, _ color: Color) -> some View {
        HStack(spacing: 6) { Circle().fill(color).frame(width: 10, height: 10); Text(name).font(.footnote).foregroundStyle(.secondary) }.accessibilityHidden(true)
    }
}

/// One thing worth remembering, with the lines from the day it happened.
private struct DayFact: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var type
    let name: String
    let value: String
    let detail: String
    let day: SkiDay
    /// The run it was, picked out in the drawing.
    var run: Int?
    @State private var shape: DayShape?

    var body: some View {
        Button { model.show(day) } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.headline)
                    Amount(text: value, style: .largeTitle).minimumScaleFactor(0.6)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    Text(Show.date(day)).font(.subheadline).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if !type.isAccessibilitySize {
                    Group { if let shape { DayDrawing(shape: shape, picked: run) } else { Color.clear } }
                        .frame(width: 104, height: 104).background(Color.well, in: .rect(cornerRadius: 14))
                }
            }
            .cardBox()
        }
        .buttonStyle(CardButton())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the day")
        .task(id: day.id) { shape = await DayShapes.shared.shape(for: day, store: model.store) }
    }
}

// MARK: Trip

struct TripView: View {
    @Environment(\.dynamicTypeSize) private var type
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let trip: Trip
    /// The plan it came from, which has its name and who came.
    var planned: PlannedTrip?
    @State private var picture: Image?
    /// The highest anyone got, which only the tracks know.
    @State private var peak: Double?

    var body: some View {
        let s = SeasonSummary(trip.days)
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                Button("Back", systemImage: "chevron.left") { dismiss() }.buttonStyle(RoundStyle())
                VStack(spacing: 2) {
                    Text(planned?.name ?? trip.resorts.formatted()).font(.title2.weight(.heavy)).lineLimit(2).minimumScaleFactor(0.75).accessibilityAddTraits(.isHeader)
                    Text(trip.dates).font(.subheadline).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 46)
                Menu("More", systemImage: "ellipsis") {
                    if let picture { ShareLink("Share a Picture", item: picture, preview: SharePreview(planned?.name ?? trip.resorts.formatted(), image: picture)) }
                    if let planned { Button("Edit", systemImage: "pencil") { model.modal = .trip(planned) } }
                }
                .buttonStyle(RoundStyle()).disabled(picture == nil && planned == nil)
            }
            .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    StatStrip(stats: s.strip, counts: true).padding(.vertical, 4)
                    VStack(spacing: 10) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: type.isAccessibilitySize ? 260 : 130), spacing: 10)], spacing: 10) {
                            if let (d, leg) = s.tallestRun { well(Show.height(leg.segment.vertical), "tallest run", "arrow.down", d) }
                            if let d = s.biggestDay { well(Show.height(d.vertical), "tallest day", "calendar", d) }
                            if let (d, leg) = s.longestRun { well(Show.distance(leg.segment.distance), "longest run", "arrow.right", d) }
                            if let d = trip.days.max(by: { $0.distance < $1.distance }) { well(Show.distance(d.distance), "longest day", "arrow.right", d) }
                            StatWell(stat: Stat(value: peak.map(Show.height) ?? "–", name: "highest point", symbol: "mountain.2.fill"))
                            if let d = s.fastestDay { well(Show.speed(s.topSpeed), "top speed", "flame.fill", d) }
                        }
                    }
                    .cardBox(14)
                    Fold(title: "Places", detail: trip.resorts.count == 1 ? "1 resort" : "\(trip.resorts.count) resorts") {
                        Image(systemName: "mountain.2.fill").foregroundStyle(Color.accentColor).frame(width: 40, height: 40).background(Color.accentColor.opacity(0.13), in: .circle)
                    } inside: {
                        VStack(spacing: 0) { ForEach(s.resorts) { t in LabeledContent(t.name) { Text(t.count == 1 ? "1 day" : "\(t.count) days").monospacedDigit() }.frame(minHeight: 44) } }
                    }
                    Fold(title: "Time", detail: "\(Show.span(trip.days.reduce(0) { $0 + (($1.legs.last?.segment.end ?? $1.end) - ($1.legs.first?.segment.start ?? $1.start)) })) recorded") {
                        Image(systemName: "clock.fill").foregroundStyle(Color.riding).frame(width: 40, height: 40).background(Color.riding.opacity(0.13), in: .circle)
                    } inside: { TimeSplit(riding: s.skiingTime, lifting: s.liftTime, resting: s.restingTime) }
                    if !people.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Rode With").font(.title3.weight(.heavy))
                            HStack(spacing: 18) { ForEach(people, id: \.self) { who in VStack(spacing: 6) { Avatar(name: who, side: 52); Text(who).font(.footnote.weight(.semibold)).lineLimit(1) } } }.cardBox(14)
                        }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Days").font(.title3.weight(.heavy))
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(trip.days) { day in
                                Button { model.show(day) } label: { row(day) }.buttonStyle(CardButton())
                                if day.id != trip.days.last?.id { Divider() }
                            }
                        }
                        .cardBox(14)
                    }
                    if !s.trails.isEmpty { SignsCard(title: "Trails", signs: s.trails) {} }
                    if !s.lifts.isEmpty { SignsCard(title: "Lifts", signs: s.lifts, lifts: true) {} }
                }
                .page()
            }
            .scrollIndicators(.hidden)
        }
        .background(Color.page).toolbar(.hidden, for: .navigationBar)
        .task(id: trip) {
            picture = SharePicture.render(TotalsPicture(title: planned?.name ?? trip.resorts.formatted(), detail: trip.dates, days: trip.days))
            let days = trip.days, store = model.store
            peak = await Task.detached { days.compactMap { store.track(for: $0).filter { $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= 50 }.map(\.altitude).max() }.max() }.value
        }
    }

    private var people: [String] {
        let met = trip.days.flatMap { model.friends.alongside($0, place: model.store.place).map(\.name) + model.friends.tagged($0) }
        return ((planned?.people ?? []) + met).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private func well(_ value: String, _ name: String, _ symbol: String, _ day: SkiDay) -> some View {
        Button { model.show(day) } label: { StatWell(stat: Stat(value: value, name: name, symbol: symbol), opens: true, counts: true) }.buttonStyle(CardButton()).accessibilityHint("Opens \(Show.date(day))")
    }

    private func row(_ day: SkiDay) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) { heading(day); Spacer(minLength: 8); numbers(day) }
                    VStack(alignment: .leading, spacing: 4) { heading(day); numbers(day) }
                }
                DayTimeline(day: day).frame(height: 20)
            }
            Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private func heading(_ day: SkiDay) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(Show.date(day)).font(.headline)
            if trip.resorts.count > 1 { Text(day.resort).font(.subheadline).foregroundStyle(.secondary) }
        }
    }

    private func numbers(_ day: SkiDay) -> some View {
        Text("^[\(day.runs.count) run](inflect: true), \(Show.height(day.vertical))").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
    }
}

extension Trip {
    /// Such as "Dec 20 – 23, 2026", by the clock where it was skied.
    var dates: String {
        guard let first = days.first, let last = days.last else { return "" }
        var style = Date.IntervalFormatStyle(date: .abbreviated)
        style.timeZone = first.timeZone
        return (Date(timeIntervalSince1970: first.start)..<Date(timeIntervalSince1970: max(first.start + 1, last.start))).formatted(style)
    }
}
