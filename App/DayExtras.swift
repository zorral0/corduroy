import Charts
import SkiCore
import SwiftUI

// MARK: The drawing of a day

/// A day's lines seen from above, thinned out and in meters, small enough to keep one for every day in the logbook.
struct DayShape: Hashable, Sendable {
    struct Run: Hashable, Sendable { var id: Int; var line: [SIMD2<Float>] }
    var runs: [Run] = []
    var lifts: [[SIMD2<Float>]] = []

    init(_ day: SkiDay, _ track: [TrackPoint]) {
        let good = track.filter { $0.horizontalAccuracy <= 50 }
        guard let first = good.first else { return }
        let across = cos(first.latitude * .pi / 180) * Geo.metersPerDegree
        for leg in day.legs where !leg.segment.inferred {
            let part = good.filter { $0.time >= leg.segment.start && $0.time <= leg.segment.end }
            guard part.count > 1 else { continue }
            // A lift is a straight line, so its ends are enough. Runs keep about 60 points each.
            let step = max(1, part.count / 60)
            let kept = leg.segment.kind == .lift ? [part[0], part[part.count - 1]] : stride(from: 0, to: part.count, by: step).map { part[$0] } + [part[part.count - 1]]
            let line = kept.map { SIMD2(Float(($0.longitude - first.longitude) * across), Float((first.latitude - $0.latitude) * Geo.metersPerDegree)) }
            if leg.segment.kind == .lift { lifts.append(line) } else { runs.append(Run(id: leg.id, line: line)) }
        }
    }
}

/// Drawings already made, so scrolling back up doesn't read the same tracks again.
@MainActor @Observable final class DayShapes {
    static let shared = DayShapes()
    private var kept: [UUID: DayShape] = [:]

    func forget(_ id: UUID) { kept[id] = nil }

    func shape(for day: SkiDay, store: DayStore) async -> DayShape {
        if let known = kept[day.id] { return known }
        let made = await Task.detached { DayShape(day, store.track(for: day)) }.value
        kept[day.id] = made
        return made
    }
}

/// Red runs and dark lifts on snow. With one run picked, the rest of the day fades behind it.
struct DayDrawing: View {
    let shape: DayShape
    var picked: Int?
    var width: CGFloat = 1.8
    var tint = Color.riding
    var lifts = Color.lifting

    var body: some View {
        Canvas { context, size in
            let all = (shape.runs.map(\.line) + shape.lifts).flatMap { $0 }
            guard let left = all.map(\.x).min(), let right = all.map(\.x).max(), let top = all.map(\.y).min(), let bottom = all.map(\.y).max() else { return }
            let edge = width * 2 + 3
            let scale = min((size.width - edge * 2) / CGFloat(max(1, right - left)), (size.height - edge * 2) / CGFloat(max(1, bottom - top)))
            func path(_ line: [SIMD2<Float>]) -> Path {
                var p = Path()
                p.addLines(line.map { CGPoint(x: size.width / 2 + (CGFloat($0.x) - CGFloat(left + right) / 2) * scale, y: size.height / 2 + (CGFloat($0.y) - CGFloat(top + bottom) / 2) * scale) })
                return p
            }
            let picked = shape.runs.contains { $0.id == picked } ? picked : nil
            for lift in shape.lifts { context.stroke(path(lift), with: .color(picked == nil ? lifts : .resting), style: StrokeStyle(lineWidth: width * 0.8, lineCap: .round)) }
            for run in shape.runs.sorted(by: { a, _ in a.id != picked }) {
                context.stroke(path(run.line), with: .color(picked == nil || picked == run.id ? tint : .resting), style: StrokeStyle(lineWidth: picked == run.id ? width * 1.5 : width, lineCap: .round, lineJoin: .round))
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: On the day page

struct EditDay: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var day: SkiDay
    @State private var problem = false
    @State private var asking = false
    @State private var gear = Gear.skis
    @State private var began: SkiDay?
    @State private var choosing = false

    private var changed: Bool { began.map { $0 != day } ?? false }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SheetHeader(title: "Edit Day", detail: Show.date(day), close: { if changed { asking = true } else { dismiss() } }) {
                    Button("Save", systemImage: "checkmark", action: save)
                    .buttonStyle(RoundStyle()).disabled(day.resort.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                field("Resort") { TextField("Resort", text: $day.resort) }
                field("Riding") {
                    Button { choosing = true } label: {
                        HStack(spacing: 12) {
                            Image(systemName: gear.symbol).foregroundStyle(Color.accentColor).frame(width: 26)
                            Text(gear.label).foregroundStyle(Color.primary)
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down").imageScale(.small).foregroundStyle(.secondary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(CardButton())
                }
                field("Notes") { TextField("Snow, weather, who you skied with", text: $day.notes, axis: .vertical).lineLimit(5...) }
            }
            .padding(20)
        }
        .background(Color.page)
        .scrollDismissesKeyboard(.interactively)
        .presentationDetents([.medium, .large]).interactiveDismissDisabled(changed)
        .onAppear { if began == nil { gear = day.gear ?? .skis; began = day } }
        .sheet(isPresented: $choosing) { GearSheet(gear: $gear) }
        .onChange(of: gear) { if gear != day.gear ?? .skis { day.gear = gear } }
        .confirmationDialog("Keep your changes?", isPresented: $asking, titleVisibility: .visible) {
            Button("Save", action: save).disabled(day.resort.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Throw Them Away", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
        .alert("Couldn’t Save", isPresented: $problem) {} message: { Text("Free up some space on this iPhone and try again.") }
    }

    private func save() {
        day.resort = day.resort.trimmingCharacters(in: .whitespacesAndNewlines)
        // Names from the map may have come in since this was opened, so only what's asked here is taken over.
        var now = model.days.first { $0.id == day.id } ?? day
        (now.resort, now.notes, now.gear) = (day.resort, day.notes, day.gear)
        do { try model.keep(now); dismiss() } catch { problem = true }
    }

    private func field(_ name: String, @ViewBuilder _ input: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(name).font(.headline)
            input().padding(14).background(Color.card, in: .rect(cornerRadius: 16))
        }
    }
}

// MARK: Pictures

/// The picture you send friends: the day's lines, how it went, and the four numbers that matter.
struct DayPicture: View {
    let day: SkiDay
    let track: [TrackPoint]
    var style = ShareDay.Style.snow

    var body: some View {
        if style == .clear {
            VStack(spacing: 18) {
                DayDrawing(shape: DayShape(day, track), width: 3.4, tint: .white, lifts: .white.opacity(0.55)).frame(height: 230)
                ForEach([("\(day.runs.count)", "runs"), (Show.height(day.vertical), "vertical"), (Show.distance(day.distance), "distance")], id: \.1) { value, name in
                    VStack(spacing: -2) { Amount(text: value, style: .title); Text(name).font(.subheadline.weight(.semibold)).opacity(0.8) }
                }
                Text("Corduroy").font(.subheadline.weight(.bold)).opacity(0.7)
            }
            .foregroundStyle(.white).shadow(color: .black.opacity(0.35), radius: 6, y: 1)
            .padding(20).frame(width: 400, height: 500).dynamicTypeSize(.large).environment(\.colorScheme, .dark)
        } else { card.environment(\.colorScheme, style == .night ? .dark : .light) }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 14) {
            PictureTitle(title: day.resort, detail: Show.fullDate(day))
            VStack(spacing: 14) {
                DayDrawing(shape: DayShape(day, track), width: 2.6)
                DayTimeline(day: day).frame(height: 20)
            }
            .padding(16).background(Color.card, in: .rect(cornerRadius: 22))
            HStack(alignment: .top) {
                PictureFigure(name: "runs", value: "\(day.runs.count)")
                PictureFigure(name: "vertical", value: Show.height(day.vertical))
                PictureFigure(name: "distance", value: Show.distance(day.distance))
                PictureFigure(name: "top speed", value: Show.speed(day.topSpeed))
            }
        }
        .sharePicture()
    }
}

/// You and a friend on the same day, measure by measure.
struct VersusPicture: View {
    let day: SkiDay
    let name: String
    let other: SkiDay

    var body: some View {
        let mine = AppModel.myName.isEmpty ? "You" : AppModel.myName
        VStack(alignment: .leading, spacing: 18) {
            PictureTitle(title: day.resort, detail: Show.fullDate(day))
            HStack(spacing: 0) {
                person(mine, true)
                Text("vs").font(.title3.weight(.heavy)).foregroundStyle(.secondary)
                person(name, false)
            }
            VStack(spacing: 14) {
                row("vertical", day.vertical, other.vertical, Show.height)
                row("distance", day.distance, other.distance, Show.distance)
                row("runs", Double(day.runs.count), Double(other.runs.count)) { Int($0).formatted() }
                row("top speed", day.topSpeed, other.topSpeed, Show.speed)
            }
            .padding(16).background(Color.card, in: .rect(cornerRadius: 22))
            Spacer(minLength: 0)
        }
        .sharePicture().environment(\.colorScheme, .light)
    }

    private func person(_ name: String, _ mine: Bool) -> some View {
        VStack(spacing: 6) { Avatar(name: name, side: 62, mine: mine); Text(name).font(.headline).lineLimit(1) }.frame(maxWidth: .infinity)
    }

    /// Two bars that meet in the middle, the longer one for whoever has more.
    private func row(_ what: String, _ a: Double, _ b: Double, _ words: (Double) -> String) -> some View {
        let most = max(a, b, 1e-6)
        return VStack(spacing: 4) {
            HStack { Amount(text: words(a), style: .headline); Spacer(); Text(what).font(.footnote).foregroundStyle(.secondary); Spacer(); Amount(text: words(b), style: .headline) }
            HStack(spacing: 4) {
                bar(a / most, Color("AccentColor"), .trailing)
                bar(b / most, .riding, .leading)
            }
            .frame(height: 9)
        }
    }

    private func bar(_ share: Double, _ color: Color, _ side: Alignment) -> some View {
        GeometryReader { g in Capsule().fill(color).frame(width: max(9, g.size.width * share)).frame(maxWidth: .infinity, alignment: side) }.background(Color.well, in: .capsule)
    }
}

/// The picture for a season or a trip.
struct TotalsPicture: View {
    let title: String
    let detail: String
    let days: [SkiDay]

    var body: some View {
        let s = SeasonSummary(days)
        VStack(alignment: .leading, spacing: 14) {
            PictureTitle(title: title, detail: detail)
            RunField(days: days).padding(18).background(Color.card, in: .rect(cornerRadius: 22))
            HStack(alignment: .top) {
                PictureFigure(name: "days", value: s.days.formatted())
                PictureFigure(name: "runs", value: s.runs.formatted())
                PictureFigure(name: "vertical", value: Show.height(s.vertical))
                PictureFigure(name: "top speed", value: Show.speed(s.topSpeed))
            }
        }
        .sharePicture().environment(\.colorScheme, .light)
    }
}

private struct PictureTitle: View {
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title.bold()).lineLimit(2).minimumScaleFactor(0.7)
                Text(detail).font(.body).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 12)
            Text("Corduroy").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        }
    }
}

private struct PictureFigure: View {
    let name: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Amount(text: value).minimumScaleFactor(0.7)
            Text(name).font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// The size every picture comes in.
    fileprivate func sharePicture() -> some View {
        padding(24).frame(width: 400, height: 500).background(Color.page).foregroundStyle(Color.primary).dynamicTypeSize(.large)
    }
}

enum SharePicture {
    @MainActor static func render(_ view: some View) -> Image? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        return renderer.uiImage.map(Image.init)
    }

    /// Keeps see-through parts see-through.
    @MainActor static func image(_ view: some View) -> UIImage? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        renderer.isOpaque = false
        return renderer.uiImage
    }
}
