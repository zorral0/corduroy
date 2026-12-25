import Charts
import SkiCore
import SwiftUI

/// Two runs side by side, then raced against each other on the same hill.
struct CompareView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var still
    let day: SkiDay
    let track: [TrackPoint]
    let first: SkiDay.Leg?

    fileprivate struct Entry: Identifiable, Hashable {
        var day: SkiDay
        var leg: SkiDay.Leg
        var id: String { "\(day.id) \(leg.id)" }
        static func == (a: Entry, b: Entry) -> Bool { a.id == b.id }
        func hash(into h: inout Hasher) { h.combine(id) }
    }
    private struct Match { var mine: [TrackPoint]; var other: [TrackPoint]; var race: RunRace? }

    @State private var mine: String?
    @State private var other: String?
    /// Whose runs are in the second row. Yours, when nil.
    @State private var rival: String?
    @State private var match: Match?
    /// Seconds since both set off, while they race.
    @State private var clock = 0.0
    @State private var racing = false
    /// The mountain from above, for the maps on the cards.
    @State private var land: Land?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Compare Runs", detail: nil, close: { dismiss() }) { Color.clear.frame(width: 46, height: 46) }.padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 10)
            ScrollView {
                VStack(spacing: 16) {
                    row(day.runs.map { Entry(day: day, leg: $0) }, $mine, .riding)
                    HStack(spacing: 10) {
                        Text("vs").font(.headline.weight(.heavy)).italic()
                        Menu {
                            Picker("Against", selection: $rival) {
                                Text("Yourself").tag(String?.none)
                                ForEach(model.friends.names, id: \.self) { Text($0).tag(String?.some($0)) }
                            }
                            if model.friends.names.isEmpty { Text("Add a friend’s day in Friends to race them") }
                        } label: {
                            HStack(spacing: 6) { Text(rival ?? "Yourself"); Image(systemName: "chevron.up.chevron.down").imageScale(.small) }.font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 14).frame(minHeight: 40).background(Color.accentColor.opacity(0.13), in: .capsule)
                        }
                        .buttonStyle(Press())
                        if clock > 0 { Text(Show.minutes(clock)).font(.headline.weight(.heavy)).monospacedDigit().frame(minWidth: 56) }
                    }
                    .frame(maxWidth: .infinity)
                    if !others.isEmpty { row(others, $other, .accentColor) }
                    if others.isEmpty { Text(rival.map { "\($0) hasn’t sent a day from here yet." } ?? "Ski one more run here and you can put two side by side.").font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 16) }
                    if let match { race(match).padding(.horizontal, 16) }
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
        .background(Color.page)
        .presentationDragIndicator(.visible)
        .sensoryFeedback(.selection, trigger: mine).sensoryFeedback(.selection, trigger: other)
        .onAppear {
            mine = (first ?? day.runs.first).map { Entry(day: day, leg: $0).id }
            rival = model.friends.alongside(day, place: model.store.place).first?.name
            meet()
        }
        .onChange(of: rival) { withAnimation(.smooth) { meet() } }
        // The run picked above can't also be the one it's up against.
        .onChange(of: mine) { if !others.contains(where: { $0.id == other }) { withAnimation(.smooth) { meet() } } }
        .task(id: [mine, other]) { await line() }
        .task { await survey() }
        .task(id: racing) { await go() }
    }

    /// Starts on one that shares a trail, since those have the most to say about each other. Against a friend, the one skied closest in time.
    private func meet() {
        let leg = day.runs.first { Entry(day: day, leg: $0).id == mine }, names = Set(leg?.trails.map(\.name) ?? []), all = others
        let same = all.filter { !names.isDisjoint(with: $0.leg.trails.map(\.name)) }
        func apart(_ e: Entry) -> Double { abs(e.leg.segment.start - (leg?.segment.start ?? 0)) }
        other = (rival == nil ? same.first ?? all.first : same.min { apart($0) < apart($1) } ?? all.min { apart($0) < apart($1) })?.id
    }

    /// Runs here from this day, then from the days before.
    private var others: [Entry] {
        if let rival {
            let theirs = model.friends.days[rival] ?? [], together = Set(model.friends.alongside(day, place: model.store.place).map(\.day.id))
            return (theirs.filter { together.contains($0.id) } + theirs.filter { !together.contains($0.id) && $0.resort == day.resort }).flatMap { d in d.runs.map { Entry(day: d, leg: $0) } }
        }
        return ([day] + model.days.filter { $0.id != day.id && $0.resort == day.resort }.prefix(12)).flatMap { d in d.runs.map { Entry(day: d, leg: $0) } }.filter { $0.id != mine }
    }

    private func row(_ entries: [Entry], _ chosen: Binding<String?>, _ color: Color) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 10) {
                ForEach(entries) { e in
                    RunCard(entry: e, color: color, sameDay: e.day.id == day.id, land: land, name: chosen.wrappedValue == mine && color == .riding ? AppModel.myName : rival ?? AppModel.myName,
                            clock: chosen.wrappedValue == e.id && (racing || clock > 0) ? clock : nil, racing: racing, ready: chosen.wrappedValue == e.id && match != nil) { play() }
                        .containerRelativeFrame(.horizontal) { w, _ in max(240, w - 56) }
                        .scrollTransition { [still] v, phase in v.scaleEffect(phase.isIdentity || still ? 1 : 0.94).opacity(phase.isIdentity ? 1 : 0.55) }
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned).scrollPosition(id: chosen).scrollIndicators(.hidden)
        .frame(height: 318)
    }

    private func race(_ m: Match) -> some View {
        VStack(spacing: 14) {
            if let race = m.race {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Gap along the run").font(.headline.weight(.bold))
                        Spacer()
                        let by = Int(race.finish.rounded())
                        Text(by == 0 ? "Dead even" : by < 0 ? "Blue won by \(-by) s" : "Red won by \(by) s").font(.subheadline.weight(.semibold)).foregroundStyle(by == 0 ? Color.secondary : by < 0 ? .accentColor : .riding)
                    }
                    Chart {
                        RuleMark(y: .value("Level", 0)).foregroundStyle(.secondary)
                        ForEach(race.marks, id: \.self) { p in
                            LineMark(x: .value("Distance", p.distance), y: .value("Seconds", p.gap)).foregroundStyle(Color.accentColor).lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        }
                    }
                    .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { v in AxisGridLine(); AxisValueLabel { if let d = v.as(Double.self) { Text(Show.distance(d)) } } } }
                    .chartYAxis { AxisMarks(values: .automatic(desiredCount: 4)) { v in AxisGridLine(); AxisValueLabel { if let s = v.as(Double.self) { Text("\(Int(s)) s") } } } }
                    .frame(height: 150)
                    Text("Seconds between them at the same spots on the hill. Below the line, blue is ahead.").font(.footnote).foregroundStyle(.secondary)
                    Divider().padding(.vertical, 4)
                    Text("Both lines").font(.headline.weight(.bold))
                    TwoLines(mine: m.mine, other: m.other, clock: racing || clock > 0 ? clock : nil).frame(height: 200)
                }
            } else {
                Text("These two went different ways down, so only their numbers compare.").font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .cardBox()
    }

    private func play() {
        guard let match else { return }
        if clock >= max(length(match.mine), length(match.other)) { clock = 0 }
        racing.toggle()
    }

    /// Paints the mountain once, for every card to cut its piece from.
    private func survey() async {
        let m = model.mountain
        guard land == nil, let ground = m.ground, let p = track.first(where: { $0.horizontalAccuracy >= 0 }), ground.holds(Coordinate(p.latitude, p.longitude)) else { return }
        let dark = scheme == .dark
        if let image = await MountainModel.paint(ground, .init(map: m.map, faint: true, dark: dark, photo: m.look == .photo ? m.photo : nil)) { withAnimation(.smooth) { land = Land(image: image, ground: ground) } }
    }

    private func length(_ t: [TrackPoint]) -> Double { (t.last?.time ?? 0) - (t.first?.time ?? 0) }

    private func line() async {
        (racing, clock) = (false, 0)
        guard let a = day.runs.first(where: { Entry(day: day, leg: $0).id == mine }), let b = others.first(where: { $0.id == other }) else { match = nil; return }
        let track = track, same = b.day.id == day.id, theirs = model.track(for: b.day)
        let made = await Task.detached {
            func part(_ all: [TrackPoint], _ s: Segment) -> [TrackPoint] { all.filter { $0.time >= s.start && $0.time <= s.end && $0.horizontalAccuracy <= 50 } }
            let one = part(track, a.segment), two = part(same ? track : theirs(), b.leg.segment)
            return Match(mine: one, other: two, race: RunRace(one, two))
        }.value
        guard !Task.isCancelled else { return }
        withAnimation(.smooth) { match = made }
    }

    /// Twenty seconds of the run for each one watched.
    private func go() async {
        guard racing, let match else { return }
        let long = max(length(match.mine), length(match.other)), pace = max(8, long / 18)
        var before = ContinuousClock.now
        while racing, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(16))
            let now = ContinuousClock.now, gap = (now - before).components
            before = now
            clock = min(long, clock + (Double(gap.attoseconds) / 1e18 + Double(gap.seconds)) * pace)
            if clock >= long { racing = false }
        }
    }
}

/// The painted mountain, laid flat.
struct Land {
    let image: CGImage
    let ground: Ground

    /// The piece around a run, shaped like the space it goes in, and where each point lands on it.
    func piece(around track: [TrackPoint], in size: CGSize) -> (image: CGImage, place: (TrackPoint) -> CGPoint)? {
        guard let first = track.first, size.width > 0, size.height > 0 else { return nil }
        let wide = Double(image.width), tall = Double(image.height), g = ground
        func dot(_ p: TrackPoint) -> CGPoint { CGPoint(x: (p.longitude - g.west) / (g.east - g.west) * wide, y: (g.north - p.latitude) / (g.north - g.south) * tall) }
        var box = CGRect(origin: dot(first), size: .zero)
        for p in track { box = box.union(CGRect(origin: dot(p), size: .zero)) }
        let least = 420 / g.size.wide * wide, w = max(box.width * 1.35, least), h = max(box.height * 1.45, least * 0.6), shape = size.width / size.height
        let full = CGSize(width: max(w, h * shape), height: max(h, w / shape))
        let cut = CGRect(x: box.midX - full.width / 2, y: box.midY - full.height / 2, width: full.width, height: full.height).integral
        // Near the edge there's nothing to show past it, so the piece moves over.
        let held = CGRect(x: min(max(0, cut.minX), max(0, wide - cut.width)), y: min(max(0, cut.minY), max(0, tall - cut.height)), width: min(cut.width, wide), height: min(cut.height, tall))
        guard let part = image.cropping(to: held) else { return nil }
        return (part, { p in let d = dot(p); return CGPoint(x: (d.x - held.minX) / held.width * size.width, y: (d.y - held.minY) / held.height * size.height) })
    }
}

/// Whole tracks, so swiping through a day's runs reads its file once.
private actor RunTracks {
    static let shared = RunTracks()
    private var kept: [(id: String, track: [TrackPoint])] = []
    func part(of day: SkiDay, _ s: Segment, read: @Sendable () -> [TrackPoint]) -> [TrackPoint] {
        let id = "\(day.id)"
        let all: [TrackPoint]
        if let i = kept.firstIndex(where: { $0.id == id }) { all = kept[i].track } else {
            all = read().filter { $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= 50 }
            kept = [(id, all)] + kept.prefix(3)
        }
        return all.filter { $0.time >= s.start && $0.time <= s.end }
    }
}

private struct RunCard: View {
    @Environment(AppModel.self) private var model
    let entry: CompareView.Entry
    let color: Color
    let sameDay: Bool
    let land: Land?
    let name: String
    /// Seconds into the race, or nil before it starts.
    let clock: Double?
    let racing: Bool
    let ready: Bool
    let play: () -> Void
    @State private var track: [TrackPoint] = []

    var body: some View {
        let s = entry.leg.segment, number = (entry.day.runs.firstIndex { $0.id == entry.leg.id } ?? 0) + 1
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                entry.leg.sign.sign.font(.caption).foregroundStyle(entry.leg.sign.color)
                Text(entry.leg.title).font(.headline.weight(.heavy)).lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: 8)
                Text(sameDay ? "Run \(number), \(Show.time(s.start, entry.day.timeZone))" : "\(Show.shortDate(entry.day)), run \(number)").font(.footnote).foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
            }
            .padding(.horizontal, 14).frame(height: 44)
            ZStack(alignment: .bottomTrailing) {
                RunMap(land: land, track: track, color: color, clock: clock, name: name)
                if ready {
                    Button(racing ? "Pause" : "Race", systemImage: racing ? "pause.fill" : "play.fill", action: play)
                        .labelStyle(.iconOnly).font(.headline).foregroundStyle(Color(0xFFFFFF, 0x0B1117)).frame(width: 46, height: 46).background(Color.accentColor, in: .circle)
                        .contentTransition(.symbolEffect(.replace)).buttonStyle(Press()).sensoryFeedback(.impact(weight: .medium), trigger: racing).padding(10).transition(.scale.combined(with: .opacity))
                }
            }
            .frame(height: 168)
            Group {
                if let clock, let first = track.first {
                    let p = track.at(first.time + clock)
                    VStack(spacing: 4) {
                        HStack { cell(Show.height(p?.altitude ?? 0), "altitude"); Spacer(); cell(Show.speed(p?.speed ?? 0), "speed") }
                        Trace(track: track, clock: clock, color: color).frame(height: 44)
                    }
                } else {
                    Grid(alignment: .leading, horizontalSpacing: 30, verticalSpacing: 6) {
                        GridRow { cell(Show.height(s.vertical), "vertical"); cell(Show.distance(s.distance), "distance"); cell(Show.lap(s.duration), "time") }
                        GridRow { cell(Show.speed(s.topSpeed), "top speed"); cell(Show.speed(entry.leg.averageSpeed), "average") }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 14).frame(maxHeight: .infinity)
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .background(Color.card).clipShape(.rect(cornerRadius: 22))
        .animation(.smooth(duration: 0.25), value: ready).animation(.smooth(duration: 0.25), value: clock == nil)
        .accessibilityElement(children: .contain)
        .task(id: entry.id) { track = await RunTracks.shared.part(of: entry.day, s, read: model.track(for: entry.day)) }
    }

    private func cell(_ value: String, _ name: String) -> some View {
        VStack(alignment: .leading, spacing: 0) { Amount(text: value, style: .subheadline); Text(name).font(.caption).foregroundStyle(.secondary) }
    }
}

/// One run on its piece of the mountain, with whoever is skiing it.
private struct RunMap: View {
    let land: Land?
    let track: [TrackPoint]
    let color: Color
    let clock: Double?
    let name: String

    var body: some View {
        ZStack(alignment: .topLeading) {
            StillMap(land: land, track: track, color: color).equatable()
            GeometryReader { box in
                if let clock, let first = track.first, let here = track.at(first.time + clock), let piece = land?.piece(around: track, in: box.size) {
                    Avatar(name: name.isEmpty ? "You" : name, side: 30, mine: true).background(Color.card, in: .circle).overlay { Circle().strokeBorder(color, lineWidth: 2.5) }.position(piece.place(here))
                }
            }
        }
        .clipped().accessibilityHidden(true)
    }
}

/// The part that stays put while the race runs, so it's only drawn once. The line is colored by speed.
private struct StillMap: View, Equatable {
    let land: Land?
    let track: [TrackPoint]
    let color: Color

    nonisolated static func == (a: Self, b: Self) -> Bool { a.land?.image === b.land?.image && a.track.count == b.track.count && a.track.first?.time == b.track.first?.time }

    var body: some View {
        Canvas { context, size in
            guard let piece = land?.piece(around: track, in: size) else { return }
            context.draw(Image(decorative: piece.image, scale: 1), in: CGRect(origin: .zero, size: size))
            let spots = track.map(piece.place), top = max(track.map { $0.speed ?? 0 }.max() ?? 1, 1)
            var whole = Path()
            whole.addLines(spots)
            context.stroke(whole, with: .color(color), style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
            for (i, pair) in zip(spots, spots.dropFirst()).enumerated() {
                var bit = Path()
                bit.move(to: pair.0)
                bit.addLine(to: pair.1)
                let c = SpeedColor.at(max(0, track[i].speed ?? 0) / top)
                context.stroke(bit, with: .color(red: Double(c.x), green: Double(c.y), blue: Double(c.z)), style: StrokeStyle(lineWidth: 4, lineCap: .round))
            }
            for (end, fill) in [(spots.first, OpenState.open.color), (spots.last, Color.riding)] {
                guard let end else { continue }
                context.fill(Path(ellipseIn: CGRect(x: end.x - 7, y: end.y - 7, width: 14, height: 14)), with: .color(.white))
                context.fill(Path(ellipseIn: CGRect(x: end.x - 5, y: end.y - 5, width: 10, height: 10)), with: .color(fill))
            }
        }
        .background(Color.well)
    }
}

/// How high and how fast through the run, with where the race is up to.
private struct Trace: View {
    let track: [TrackPoint]
    let clock: Double
    let color: Color

    var body: some View {
        Canvas { context, size in
            guard let first = track.first, let last = track.last, last.time > first.time, let low = track.map(\.altitude).min(), let high = track.map(\.altitude).max() else { return }
            let top = max(1, track.map { $0.speed ?? 0 }.max() ?? 1), step = max(1, track.count / 160)
            func x(_ t: Double) -> CGFloat { size.width * (t - first.time) / (last.time - first.time) }
            var speed = Path(), height = Path()
            for (n, i) in stride(from: 0, to: track.count, by: step).enumerated() {
                let p = track[i], a = CGPoint(x: x(p.time), y: size.height - 2 - (size.height - 4) * max(0, p.speed ?? 0) / top), b = CGPoint(x: x(p.time), y: size.height - 2 - (size.height - 4) * (p.altitude - low) / max(1, high - low))
                if n == 0 { speed.move(to: a); height.move(to: b) } else { speed.addLine(to: a); height.addLine(to: b) }
            }
            context.stroke(height, with: .color(.secondary), lineWidth: 1.5)
            context.stroke(speed, with: .color(color), lineWidth: 1.5)
            let now = min(size.width - 1, x(first.time + clock))
            context.fill(Path(CGRect(x: 0, y: 0, width: now, height: size.height)), with: .color(color.opacity(0.12)))
            context.fill(Path(CGRect(x: now - 1, y: 0, width: 2, height: size.height)), with: .color(color))
        }
        .accessibilityHidden(true)
    }
}

/// Both runs from above, with a dot on each while they race.
private struct TwoLines: View {
    let mine, other: [TrackPoint]
    let clock: Double?

    var body: some View {
        Canvas { context, size in
            let all = mine + other
            guard let south = all.map(\.latitude).min(), let north = all.map(\.latitude).max(), let west = all.map(\.longitude).min(), let east = all.map(\.longitude).max() else { return }
            let across = cos((south + north) / 2 * .pi / 180), wide = max(1e-6, (east - west) * across), tall = max(1e-6, north - south)
            let scale = min((size.width - 40) / wide, (size.height - 40) / tall)
            func place(_ p: TrackPoint) -> CGPoint {
                CGPoint(x: size.width / 2 + ((p.longitude - (east + west) / 2) * across) * scale, y: size.height / 2 - (p.latitude - (north + south) / 2) * scale)
            }
            for (track, color) in [(other, Color.accentColor), (mine, Color.riding)] {
                var path = Path()
                path.addLines(track.map(place))
                context.stroke(path, with: .color(color.opacity(clock == nil ? 0.9 : 0.35)), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                guard let clock, let first = track.first, let here = track.at(first.time + clock) else { continue }
                var done = Path()
                done.addLines(track.prefix { $0.time <= first.time + clock }.map(place) + [place(here)])
                context.stroke(done, with: .color(color), style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                let at = place(here)
                context.fill(Path(ellipseIn: CGRect(x: at.x - 9, y: at.y - 9, width: 18, height: 18)), with: .color(.white))
                context.fill(Path(ellipseIn: CGRect(x: at.x - 6.5, y: at.y - 6.5, width: 13, height: 13)), with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}
