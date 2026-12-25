import SkiCore
import SwiftUI

/// Puts a day's timeline right by hand: what was a run, what was a lift, and where each one starts and ends.
struct EditTimeline: View {
    private struct Peak: Sendable { var time: TimeInterval; var height: Double; var x: Double; var y: Double }
    private enum Grip { case start, end, cut }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let open: OpenDay
    @State private var day: SkiDay
    @State private var past: [SkiDay] = []
    @State private var track: [TrackPoint] = []
    @State private var hill: [Peak] = []
    @State private var picked: Int?
    @State private var gap: ClosedRange<TimeInterval>?
    /// Where the ends are while a finger is on them.
    @State private var held: ClosedRange<TimeInterval>?
    @State private var cut: TimeInterval?
    @State private var grip: Grip?
    @State private var saving = false
    @State private var asking = false
    @State private var problem = false

    init(open: OpenDay) {
        self.open = open
        _day = State(initialValue: open.day)
        _picked = State(initialValue: open.day.legs.first?.id)
    }

    private var leg: SkiDay.Leg? { picked.flatMap { id in day.legs.first { $0.id == id } } }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Edit Timeline", detail: Show.date(day), close: { if past.isEmpty { dismiss() } else { asking = true } }) {
                Button("Save", systemImage: "checkmark") { Task { await save() } }.buttonStyle(RoundStyle()).disabled(past.isEmpty || saving)
            }
            .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 12)
            if hill.isEmpty { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        whole
                        if let leg { detail(leg) } else if let gap { empty(gap) }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 28)
                }
                .scrollIndicators(.hidden)
            }
        }
        .background(Color.page).presentationDetents([.large]).interactiveDismissDisabled(!past.isEmpty)
        .sensoryFeedback(.selection, trigger: picked).sensoryFeedback(.impact(weight: .light), trigger: past.count).sensoryFeedback(.selection, trigger: grip == nil)
        .confirmationDialog("Keep your changes?", isPresented: $asking, titleVisibility: .visible) {
            Button("Save") { Task { await save() } }
            Button("Throw Them Away", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
        .alert("Couldn’t Save", isPresented: $problem) {} message: { Text("Free up some space on this iPhone and try again.") }
        .task {
            let store = model.store, day = day
            let (all, peaks) = await Task.detached { () -> ([TrackPoint], [Peak]) in
                let all = store.track(for: day), good = all.filter { $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= 50 }
                guard let first = good.first else { return (all, []) }
                let across = cos(first.latitude * .pi / 180)
                return (all, stride(from: 0, to: good.count, by: max(1, good.count / 6000)).map { i in Peak(time: good[i].time, height: good[i].altitude, x: good[i].longitude * across, y: -good[i].latitude) })
            }.value
            (track, hill) = (all, peaks)
            settle()
        }
    }

    // MARK: The whole day

    private var whole: some View {
        VStack(spacing: 10) {
            GeometryReader { box in
                Canvas { context, size in
                    paint(context, size, day.start...max(day.start + 1, day.end))
                    guard let span = leg.map({ $0.segment.start...$0.segment.end }) ?? gap else { return }
                    let a = place(span.lowerBound, size, day.start...day.end), b = place(span.upperBound, size, day.start...day.end)
                    context.stroke(Path(roundedRect: CGRect(x: a - 2, y: 1, width: max(6, b - a + 4), height: size.height - 2), cornerRadius: 5), with: .color(.accentColor), lineWidth: 2.5)
                }
                .contentShape(.rect)
                .gesture(SpatialTapGesture().onEnded { pick(at: day.start + (day.end - day.start) * $0.location.x / max(1, box.size.width)) })
            }
            .frame(height: 110)
            HStack {
                Text(Show.time(day.start, day.timeZone))
                Spacer()
                Text(Show.time(day.end, day.timeZone))
            }
            .font(.footnote).monospacedDigit().foregroundStyle(.secondary)
            HStack(spacing: 10) {
                small("Undo", "arrow.uturn.backward", past.isEmpty) { if let last = past.popLast() { withAnimation(.snappy) { day = last }; settle() } }
                small("Start Over", "arrow.counterclockwise", track.isEmpty) { change { $0.startOver(track: track) }; (picked, gap) = (day.legs.first?.id, nil); settle() }
                Spacer()
                HStack(spacing: 0) {
                    step("Previous", "chevron.left", -1)
                    step("Next", "chevron.right", 1)
                }
                .background(Color.well, in: .capsule)
            }
        }
        .cardBox(14)
        .accessibilityElement(children: .contain)
    }

    private func small(_ name: String, _ symbol: String, _ off: Bool, _ act: @escaping () -> Void) -> some View {
        Button(name, systemImage: symbol, action: act).font(.subheadline.weight(.semibold)).lineLimit(1).fixedSize().padding(.horizontal, 14).frame(minHeight: 44).background(Color.well, in: .capsule).buttonStyle(Press()).disabled(off).opacity(off ? 0.45 : 1)
    }

    private func step(_ name: String, _ symbol: String, _ by: Int) -> some View {
        let at = picked.flatMap { id in day.legs.firstIndex { $0.id == id } } ?? day.legs.firstIndex { $0.segment.start >= gap?.upperBound ?? 0 }.map { by > 0 ? $0 - 1 : $0 } ?? -1
        let to = day.legs.indices.contains(at + by) ? day.legs[at + by].id : nil
        return Button(name, systemImage: symbol) { (picked, gap) = (to, nil); settle() }.labelStyle(.iconOnly).font(.headline).foregroundStyle(to == nil ? .tertiary : .primary).frame(width: 52, height: 44).contentShape(.rect).buttonStyle(Press()).disabled(to == nil)
    }

    // MARK: One of them

    private func detail(_ leg: SkiDay.Leg) -> some View {
        let s = leg.segment, now = held ?? s.start...s.end, window = window(s), last = day.legs.last?.id == leg.id
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title(leg)).font(.title3.weight(.heavy)).lineLimit(1).minimumScaleFactor(0.75)
                Text("\(Show.exact(now.lowerBound, day.timeZone)) – \(Show.exact(now.upperBound, day.timeZone))").font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(held == nil ? .secondary : Color.accentColor)
            }
            GeometryReader { box in
                ZStack(alignment: .topLeading) {
                    Canvas { context, size in paint(context, size, window, only: now, as: s.kind) }
                    handle(now.lowerBound, .start, window, box.size)
                    handle(now.upperBound, .end, window, box.size)
                    if let cut { marker(cut, window, box.size) }
                }
                .coordinateSpace(.named("line"))
            }
            .frame(height: 170)
            Text("Drag the blue ends to where it really started and stopped. Drag the scissors to where one became two.").font(.footnote).foregroundStyle(.secondary)
            Pills(options: [(Segment.Kind.run, "Run"), (.lift, "Lift")], selection: Binding(get: { s.kind }, set: { kind in if kind != s.kind { change { $0.change(leg.id, to: kind, track: track) } } }))
            HStack(spacing: 14) {
                Canvas { context, size in map(context, size, now, s.kind) }.frame(width: 96, height: 96).background(Color.well, in: .rect(cornerRadius: 14)).accessibilityHidden(true)
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                    GridRow { figure(Show.lap(now.upperBound - now.lowerBound), "time"); figure(Show.height(s.vertical), s.kind == .run ? "vertical" : "climb") }
                    GridRow { figure(Show.distance(s.distance), "distance"); figure(Show.speed(s.topSpeed), "top speed") }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                Button("Split", systemImage: "scissors") { if let cut { change { $0.split(leg.id, at: cut, track: track) } } }.buttonStyle(TileStyle())
                Button("Join Next", systemImage: "arrow.right.to.line") { change { $0.join(leg.id, track: track) } }.buttonStyle(TileStyle()).disabled(last)
                Button("Remove", systemImage: "trash") { let span = s.start...s.end; change { $0.remove(leg.id) }; (picked, gap) = (nil, day.gaps.first { $0.lowerBound <= span.lowerBound && $0.upperBound >= span.upperBound }); if gap == nil { picked = day.legs.first?.id }; settle() }.buttonStyle(TileStyle(tint: .riding))
            }
        }
        .cardBox()
    }

    private func empty(_ gap: ClosedRange<TimeInterval>) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Nothing Here").font(.title3.weight(.heavy))
                Text("\(Show.time(gap.lowerBound, day.timeZone)) to \(Show.time(gap.upperBound, day.timeZone)), counted as resting").font(.subheadline).foregroundStyle(.secondary)
            }
            Canvas { context, size in paint(context, size, gap) }.frame(height: 130)
            HStack(spacing: 10) {
                Button("Add a Run", systemImage: "figure.skiing.downhill") { add(.run, gap) }.buttonStyle(TileStyle())
                Button("Add a Lift", systemImage: "cablecar.fill") { add(.lift, gap) }.buttonStyle(TileStyle())
            }
            Text("It fills the gap first. Then drag its ends to fit.").font(.footnote).foregroundStyle(.secondary)
        }
        .cardBox()
    }

    private func figure(_ value: String, _ name: String) -> some View {
        VStack(alignment: .leading, spacing: 0) { Amount(text: value, style: .headline); Text(name).font(.caption).foregroundStyle(.secondary) }
    }

    private func title(_ leg: SkiDay.Leg) -> String {
        let run = leg.segment.kind == .run, all = run ? day.runs : day.lifts, n = (all.firstIndex { $0.id == leg.id } ?? 0) + 1
        return "\(run ? "Run" : "Lift") \(n)" + (leg.title.isEmpty || leg.title == "Run" || leg.title == "Lift" ? "" : ", \(leg.title)")
    }

    // MARK: Handles

    private func handle(_ time: TimeInterval, _ which: Grip, _ window: ClosedRange<TimeInterval>, _ size: CGSize) -> some View {
        let start = which == .start
        return ZStack {
            Capsule().fill(Color.accentColor).frame(width: 3)
            RoundedRectangle(cornerRadius: 7).fill(Color.accentColor).frame(width: 18, height: 44).overlay { Image(systemName: start ? "chevron.compact.left" : "chevron.compact.right").font(.headline).foregroundStyle(Color(0xFFFFFF, 0x0B1117)) }
                .scaleEffect(grip == which ? 1.2 : 1).animation(.snappy(duration: 0.2), value: grip)
        }
        .frame(width: 44, height: size.height).contentShape(.rect)
        .position(x: place(time, size, window), y: size.height / 2)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("line")).onChanged { g in
            guard let leg else { return }
            grip = which
            let s = leg.segment, room = day.room(for: leg.id), now = held ?? s.start...s.end, t = min(room.upperBound, max(room.lowerBound, self.time(g.location.x, size, window)))
            held = start ? min(t, now.upperBound - SkiDay.shortestLeg)...now.upperBound : now.lowerBound...max(t, now.lowerBound + SkiDay.shortestLeg)
        }.onEnded { _ in
            grip = nil
            guard let leg, let to = held else { return }
            held = nil
            if to != leg.segment.start...leg.segment.end { change { $0.stretch(leg.id, from: to.lowerBound, to: to.upperBound, track: track) } }
        })
        .accessibilityElement().accessibilityLabel(start ? "Start" : "End").accessibilityValue(Show.exact(time, day.timeZone))
        .accessibilityAdjustableAction { way in
            guard let leg else { return }
            let by: Double = way == .increment ? 10 : -10, s = leg.segment
            change { $0.stretch(leg.id, from: s.start + (start ? by : 0), to: s.end + (start ? 0 : by), track: track) }
        }
    }

    private func marker(_ time: TimeInterval, _ window: ClosedRange<TimeInterval>, _ size: CGSize) -> some View {
        VStack(spacing: 0) {
            Image(systemName: "scissors").font(.footnote.weight(.bold)).rotationEffect(.degrees(90)).foregroundStyle(Color.primary).frame(width: 30, height: 30).background(Color.card, in: .circle).overlay { Circle().strokeBorder(Color.primary.opacity(0.25)) }
                .scaleEffect(grip == .cut ? 1.2 : 1).animation(.snappy(duration: 0.2), value: grip)
            Rectangle().fill(Color.primary.opacity(0.55)).frame(width: 1.5)
        }
        .frame(width: 40, height: size.height).contentShape(.rect)
        .position(x: place(time, size, window), y: size.height / 2)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("line")).onChanged { g in
            guard let s = leg?.segment else { return }
            grip = .cut
            cut = min(s.end - SkiDay.shortestLeg, max(s.start + SkiDay.shortestLeg, self.time(g.location.x, size, window)))
        }.onEnded { _ in grip = nil })
        .accessibilityElement().accessibilityLabel("Where to split").accessibilityValue(Show.exact(time, day.timeZone))
        .accessibilityAdjustableAction { way in if let s = leg?.segment { cut = min(s.end - 10, max(s.start + 10, time + (way == .increment ? 10 : -10))) } }
    }

    /// A little of what came before and after, so the ends have room to move.
    private func window(_ s: Segment) -> ClosedRange<TimeInterval> {
        let more = max(90, s.duration * 0.35)
        return max(day.start, s.start - more)...max(day.start + 1, min(day.end, s.end + more))
    }

    private func place(_ t: TimeInterval, _ size: CGSize, _ window: ClosedRange<TimeInterval>) -> CGFloat { size.width * CGFloat((t - window.lowerBound) / max(1, window.upperBound - window.lowerBound)) }
    private func time(_ x: CGFloat, _ size: CGSize, _ window: ClosedRange<TimeInterval>) -> TimeInterval { window.lowerBound + Double(x / max(1, size.width)) * (window.upperBound - window.lowerBound) }

    // MARK: Drawing

    /// The hill, colored by what you were doing on it. `only` draws one of them at its new ends and quiets the rest.
    private func paint(_ context: GraphicsContext, _ size: CGSize, _ window: ClosedRange<TimeInterval>, only: ClosedRange<TimeInterval>? = nil, as kind: Segment.Kind = .run) {
        let part = hill.filter { window.contains($0.time) }
        guard part.count > 1, let low = part.map(\.height).min(), let high = part.map(\.height).max() else { return }
        func y(_ h: Double) -> CGFloat { size.height - 10 - (size.height - 22) * CGFloat((h - low) / max(20, high - low)) }
        var shape = Path()
        shape.move(to: CGPoint(x: place(part[0].time, size, window), y: size.height))
        for p in part { shape.addLine(to: CGPoint(x: place(p.time, size, window), y: y(p.height))) }
        shape.addLine(to: CGPoint(x: place(part[part.count - 1].time, size, window), y: size.height))
        shape.closeSubpath()
        context.fill(shape, with: .color(.resting.opacity(0.45)))
        func color(_ k: Segment.Kind) -> Color { k == .run ? .riding : .lifting }
        for leg in day.legs where leg.segment.end > window.lowerBound && leg.segment.start < window.upperBound && !(only != nil && leg.id == picked) {
            var c = context
            c.clip(to: Path(CGRect(x: place(leg.segment.start, size, window), y: 0, width: place(leg.segment.end, size, window) - place(leg.segment.start, size, window), height: size.height)))
            c.fill(shape, with: .color(color(leg.segment.kind).opacity(leg.segment.inferred ? 0.25 : only == nil ? 0.9 : 0.35)))
        }
        if let only {
            var c = context
            let box = CGRect(x: place(only.lowerBound, size, window), y: 0, width: place(only.upperBound, size, window) - place(only.lowerBound, size, window), height: size.height)
            context.fill(Path(box), with: .color(.accentColor.opacity(0.08)))
            c.clip(to: Path(box))
            c.fill(shape, with: .color(color(kind)))
        }
    }

    /// The day from above, with this one picked out.
    private func map(_ context: GraphicsContext, _ size: CGSize, _ span: ClosedRange<TimeInterval>, _ kind: Segment.Kind) {
        guard let left = hill.map(\.x).min(), let right = hill.map(\.x).max(), let top = hill.map(\.y).min(), let bottom = hill.map(\.y).max() else { return }
        let scale = min((size.width - 16) / max(1e-6, right - left), (size.height - 16) / max(1e-6, bottom - top))
        func line(_ all: [Peak]) -> Path { var p = Path(); p.addLines(all.map { CGPoint(x: size.width / 2 + ($0.x - (left + right) / 2) * scale, y: size.height / 2 + ($0.y - (top + bottom) / 2) * scale) }); return p }
        context.stroke(line(hill), with: .color(.resting), lineWidth: 1)
        context.stroke(line(hill.filter { span.contains($0.time) }), with: .color(kind == .run ? .riding : .lifting), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
    }

    // MARK: Changing it

    private func change(_ how: (inout SkiDay) -> Void) {
        var next = day
        how(&next)
        guard next != day else { return }
        past.append(day)
        withAnimation(.snappy(duration: 0.25)) { day = next }
        settle()
    }

    /// Keeps something picked, with the scissors in its middle.
    private func settle() {
        if let id = picked, !day.legs.contains(where: { $0.id == id }) { picked = nil }
        if let hole = gap, !day.gaps.contains(hole) { gap = nil }
        if picked == nil, gap == nil { picked = day.legs.last?.id; if picked == nil { gap = day.gaps.first } }
        cut = leg.map { ($0.segment.start + $0.segment.end) / 2 }
    }

    private func pick(at time: TimeInterval) {
        if let hit = day.legs.first(where: { $0.segment.start <= time && $0.segment.end >= time }) { (picked, gap) = (hit.id, nil) }
        else if let hole = day.gaps.first(where: { $0.contains(time) }) { (picked, gap) = (nil, hole) }
        else if let near = day.legs.min(by: { abs($0.segment.start - time) < abs($1.segment.start - time) }) { (picked, gap) = (near.id, nil) }
        settle()
    }

    private func add(_ kind: Segment.Kind, _ gap: ClosedRange<TimeInterval>) {
        var made: Int?
        change { made = $0.add(kind, from: gap.lowerBound, to: gap.upperBound, track: track) }
        if let made { (picked, self.gap) = (made, nil); settle() }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        let map = await model.library.map(around: track), day = day, track = track
        let named = await Task.detached { var d = day; if let map { d.name(from: map, track: track) }; return d }.value
        do {
            try model.keep(named)
            DayShapes.shared.forget(day.id)
            open.pick(nil)
            await open.reload(model)
            dismiss()
        } catch { problem = true }
    }
}
