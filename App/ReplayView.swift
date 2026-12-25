import Charts
import SkiCore
import SwiftUI

/// Plays a day back: where you were at any moment, and which run or lift that was.
@MainActor @Observable final class Player {
    let day: SkiDay
    let track: [TrackPoint]
    var speed = 30.0
    /// Goes straight from one run to the next.
    var skipsLifts = false
    /// Follows close behind you. Otherwise the mountain holds still and you move along it.
    var rides = false { didSet { chase = nil; if rides { follow() } } }
    private(set) var time: TimeInterval
    private(set) var playing = false
    private(set) var chase: MountainView.Chase?
    @ObservationIgnored private var heading: Double?
    @ObservationIgnored private var going: Task<Void, Never>?

    init(day: SkiDay, track: [TrackPoint], from: TimeInterval?) {
        self.day = day
        self.track = track
        time = from ?? day.runs.first?.segment.start ?? day.legs.first?.segment.start ?? day.start
    }

    var first: TimeInterval { day.legs.first?.segment.start ?? day.start }
    var last: TimeInterval { day.legs.last?.segment.end ?? day.end }
    var here: TrackPoint? { place(at: time) }
    /// The run or lift under way.
    var leg: SkiDay.Leg? { day.legs.first { $0.segment.start <= time && $0.segment.end >= time } }
    /// The one to show: between two, it's the one that just ended.
    var shown: SkiDay.Leg? { day.legs.last { $0.segment.start <= time && !$0.segment.inferred } ?? day.legs.first }

    func toggle() {
        if playing { stop(); return }
        if time >= last - 1 { time = first }
        playing = true
        going?.cancel()
        going = Task { await run() }
    }

    func stop() { playing = false; going?.cancel() }

    /// Moves to a moment picked by hand.
    func seek(_ t: TimeInterval) {
        stop()
        time = min(last, max(first, t))
        follow()
    }

    /// Lets go of the strip while it's still moving, so it rolls on and slows down by itself. `pace` is seconds of the day per second.
    func glide(_ pace: Double) {
        guard abs(pace) > 1 else { return }
        going = Task {
            var pace = pace
            while abs(pace) > 1, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled else { return }
                time = min(last, max(first, time + pace * 0.016))
                pace *= 0.955
                follow()
            }
        }
    }

    /// Jumps to the start of the next or previous run.
    func skip(_ step: Int) {
        let was = playing, starts = day.runs.map(\.segment.start)
        let to = step > 0 ? starts.first { $0 > time + 1 } : starts.last { $0 < time - (was ? max(5, speed * 2) : 5) }
        if let to { seek(to); if was { toggle() } }
    }

    private func run() async {
        var before = ContinuousClock.now
        while playing, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }
            let now = ContinuousClock.now, gap = (now - before).components
            before = now
            // Waiting around isn't worth watching, so gaps between lifts and runs are skipped.
            if !day.legs.contains(where: { watched($0) && $0.segment.start <= time && $0.segment.end >= time }) {
                time = day.legs.first { $0.segment.start > time && watched($0) }?.segment.start ?? last
            }
            time = min(last, time + (Double(gap.attoseconds) / 1e18 + Double(gap.seconds)) * speed)
            follow()
            if time >= last { playing = false }
        }
    }

    private func watched(_ leg: SkiDay.Leg) -> Bool { !leg.segment.inferred && !(skipsLifts && leg.segment.kind != .run) }

    /// Looks the way you're heading over the next half minute, which leaves out every little turn.
    private func follow() {
        guard rides, let p = here else { return }
        if let ahead = place(at: time + 30), Geo.distance(p, ahead) > 25 { heading = Geo.bearing(p.latitude, p.longitude, ahead.latitude, ahead.longitude) }
        chase = .init(at: Coordinate(p.latitude, p.longitude), heading: heading ?? 0)
    }

    /// Readings a few meters apart add nothing you could see.
    nonisolated static func thinned(_ track: [TrackPoint]) -> [TrackPoint] {
        var out: [TrackPoint] = []
        for p in track where out.last.map({ Geo.distance($0, p) > 6 }) ?? true { out.append(p) }
        return out
    }
    nonisolated static func thin(_ track: [TrackPoint]) -> [Coordinate] { thinned(track).map { Coordinate($0.latitude, $0.longitude) } }

    private func place(at t: TimeInterval) -> TrackPoint? { track.at(t) }
}

extension Array where Element == TrackPoint {
    /// The first reading at or after a time. The track is in order, so this halves its way there.
    func index(_ t: TimeInterval) -> Int {
        var low = 0, high = count
        while low < high { let mid = (low + high) / 2; if self[mid].time < t { low = mid + 1 } else { high = mid } }
        return low
    }

    /// Where you were at a moment, between the two readings around it.
    func at(_ t: TimeInterval) -> TrackPoint? {
        let i = index(t)
        guard i > 0, i < count else { return i == 0 ? first : last }
        let a = self[i - 1], b = self[i]
        let f = b.time > a.time ? (t - a.time) / (b.time - a.time) : 0
        var p = a
        p.time = t
        p.latitude += (b.latitude - a.latitude) * f
        p.longitude += (b.longitude - a.longitude) * f
        p.altitude += (b.altitude - a.altitude) * f
        if let u = a.speed, let v = b.speed { p.speed = u + (v - u) * f }
        return p
    }
}

/// Everything else to do with a replay. On its own, because a menu that's made again with every step of the clock doesn't notice taps.
private struct ReplayMenu: View, Equatable {
    enum Choice { case share, compare, route, place }

    @Bindable var player: Player
    let hasRuns: Bool
    let pick: (Choice) -> Void

    nonisolated static func == (a: Self, b: Self) -> Bool { a.hasRuns == b.hasRuns }

    var body: some View {
        Menu {
            Button("Share", systemImage: "square.and.arrow.up") { pick(.share) }
            Button("Compare", systemImage: "arrow.left.arrow.right") { pick(.compare) }.disabled(!hasRuns)
            Divider()
            Button("Next Run", systemImage: "forward.end.fill") { player.skip(1) }
            Button("Previous Run", systemImage: "backward.end.fill") { player.skip(-1) }
            Divider()
            Button("Save Run as a Route", systemImage: "point.topleft.down.to.point.bottomright.curvepath") { pick(.route) }.disabled(!hasRuns)
            Button("Save This Spot", systemImage: "mappin") { pick(.place) }
            Divider()
            Picker("Playback Speed", systemImage: "hare", selection: $player.speed) { ForEach([10.0, 30, 60, 120], id: \.self) { Text("\(Int($0))×").tag($0) } }.pickerStyle(.menu)
            Toggle("Skip Lifts", systemImage: "forward.fill", isOn: $player.skipsLifts)
            Toggle("Ride Along", systemImage: "video", isOn: $player.rides)
        } label: { Image(systemName: "ellipsis").frame(width: 50, height: 46).contentShape(.rect) }
            .accessibilityLabel("Replay options")
    }
}

/// The replay's controls, in a low sheet that leaves the screen to the mountain.
struct ReplayPanel: View {
    enum Shown: String, CaseIterable { case overview = "Overview", graph = "Graph", heart = "Heart" }

    @Environment(AppModel.self) private var model
    let open: OpenDay
    @Bindable var player: Player
    @State private var shown = Shown.overview
    @State private var beats: [HeartReading] = []
    @State private var saved = 0
    @State private var comparing = false
    @State private var sharing = false

    var body: some View {
        VStack(spacing: 14) {
            header
            ZStack {
                switch shown {
                case .overview: overview.transition(.opacity)
                case .graph: now.transition(.opacity)
                case .heart: heart.transition(.opacity)
                }
            }
            .frame(height: shown == .overview ? 104 : 48, alignment: .top)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            TimeStrip(player: player, beats: shown == .heart ? beats : [], scale: shown == .overview ? 0.085 : 0.24, graph: shown == .overview ? 0 : 1, speeds: shown != .heart)
                .frame(height: shown == .overview ? 44 : 100).padding(.horizontal, -16)
            Picker("Shown", selection: $shown.animation(.smooth(duration: 0.35))) { ForEach(Shown.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
        }
        .sensoryFeedback(.selection, trigger: shown).sensoryFeedback(.success, trigger: saved)
        .sensoryFeedback(.impact(weight: .medium), trigger: player.playing)
        .sensoryFeedback(.impact(weight: .light, intensity: 0.6), trigger: player.shown?.id)
        .onDisappear { player.stop() }
        .sheet(isPresented: $sharing) { ShareDay(day: open.day, track: open.track) }
        .sheet(isPresented: $comparing) { CompareView(day: open.day, track: open.track, first: player.shown.flatMap { $0.segment.kind == .run ? $0 : nil } ?? open.day.runs.first) }
        .task { beats = HeartFile.read(model.heartFile(for: open.day.id)); if beats.isEmpty { beats = await Health.shared.heartRate(from: Date(timeIntervalSince1970: player.first), to: Date(timeIntervalSince1970: player.last)) } }
    }

    private var header: some View {
        let leg = player.shown, run = leg?.segment.kind == .run
        return HStack(alignment: .top) {
            Button("Close Replay", systemImage: "xmark") { player.stop(); open.player = nil }.buttonStyle(RoundStyle()).frame(width: 100, alignment: .leading)
            VStack(spacing: 2) {
                Text(Show.exact(player.time, open.day.timeZone)).font(.title2.weight(.heavy)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                HStack(spacing: 5) {
                    if let leg {
                        if run { leg.sign.sign.font(.caption2).foregroundStyle(leg.sign.color) } else { Image(systemName: "cablecar.fill").font(.caption2) }
                        Text(player.leg == nil ? "Resting" : leg.title).lineLimit(1)
                    }
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            HStack(spacing: 0) {
                Button(player.playing ? "Pause" : "Play", systemImage: player.playing ? "pause.fill" : "play.fill") { player.toggle() }
                    .contentTransition(.symbolEffect(.replace)).frame(width: 50, height: 46).contentShape(.rect)
                ReplayMenu(player: player, hasRuns: !open.day.runs.isEmpty) { choice in
                    switch choice {
                    case .share: player.stop(); sharing = true
                    case .compare: player.stop(); comparing = true
                    case .route: keep(.route)
                    case .place: keep(.place)
                    }
                }
                .equatable()
            }
            .labelStyle(.iconOnly).font(.headline).buttonStyle(Press()).foregroundStyle(Color.primary)
            .background(Color.card, in: .capsule).overlay { Capsule().strokeBorder(Color.primary.opacity(0.08)) }
        }
    }

    /// Puts this run, or where you are in it, in the library.
    private func keep(_ shape: SavedItem.Shape) {
        // On a lift it's the run before it that's meant.
        let last = open.day.runs.last { $0.segment.start <= player.time } ?? open.day.runs.first
        guard let leg = shape == .route ? last : player.shown, let here = player.here else { return }
        let path = shape == .route ? open.lines[leg.id] ?? [] : [Coordinate(here.latitude, here.longitude)]
        guard !path.isEmpty else { return }
        model.saved.append(SavedItem(name: "\(leg.title), \(Show.shortDate(open.day))", shape: shape, path: path, collection: open.day.resort))
        saved += 1
    }

    /// How this run or lift went as a whole.
    @ViewBuilder private var overview: some View {
        if let leg = player.shown {
            let s = leg.segment, run = s.kind == .run
            VStack(spacing: 12) {
                HStack {
                    if run { figure(Show.speed(s.topSpeed), "top speed", "flame.fill") }
                    figure(Show.height(s.vertical), run ? "vertical" : "climb", run ? "arrow.down" : "arrow.up")
                    figure(Show.distance(s.distance), "distance", "arrow.right")
                }
                HStack {
                    figure(Show.speed(leg.averageSpeed), "average", "gauge.with.dots.needle.50percent")
                    figure(Show.lap(s.duration), "total time", "clock")
                }
                .padding(.horizontal, 40)
            }
            .contentTransition(.numericText()).animation(.snappy(duration: 0.3), value: leg.id)
        }
    }

    private var now: some View {
        HStack {
            figure(Show.height(player.here?.altitude ?? 0), "height", "mountain.2.fill")
            figure(Show.speed(player.here?.speed ?? 0), "speed", "gauge.with.dots.needle.67percent")
        }
    }

    @ViewBuilder private var heart: some View {
        if beats.isEmpty {
            Text("No heart rate for this day. Record with AirPods Pro 3, a strap or a watch and it shows up here.").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        } else {
            HStack {
                let near = beats.min { abs($0.time - player.time) < abs($1.time - player.time) }
                figure(near.flatMap { abs($0.time - player.time) < 120 ? "\(Int($0.rate.rounded())) bpm" : nil } ?? "–", "heart rate", "heart.fill")
                figure(Show.speed(player.here?.speed ?? 0), "speed", "gauge.with.dots.needle.67percent")
            }
        }
    }

    private func figure(_ value: String, _ name: String, _ symbol: String) -> some View {
        VStack(spacing: 1) {
            Amount(text: value, style: .headline)
            HStack(spacing: 4) { Image(systemName: symbol).imageScale(.small); Text(name) }.font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// The day slides past a mark in the middle. Drag it, or flick it and let it roll.
private struct TimeStrip: View, Animatable {
    let player: Player
    var beats: [HeartReading]
    /// Points for each second.
    var scale: CGFloat
    /// 0 shows plain blocks, 1 the full graph.
    var graph: CGFloat
    var speeds: Bool
    @State private var grabbed: TimeInterval?

    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(scale, graph) }
        set { (scale, graph) = (newValue.first, newValue.second) }
    }

    var body: some View {
        let time = player.time
        Canvas { context, size in draw(context, size, time) }
            .background(Color.primary.opacity(0.05))
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 2)
                .onChanged { g in
                    if grabbed == nil { grabbed = player.time }
                    player.seek(grabbed! - g.translation.width / scale)
                }
                .onEnded { g in grabbed = nil; player.glide(-g.velocity.width / scale) })
            .accessibilityElement()
            .accessibilityLabel("Time of day")
            .accessibilityValue(Show.time(player.time, player.day.timeZone))
            .accessibilityAdjustableAction { player.seek(player.time + ($0 == .increment ? 60 : -60)) }
    }

    private func draw(_ context: GraphicsContext, _ size: CGSize, _ time: TimeInterval) {
        let middle = size.width / 2, from = time - middle / scale, to = time + middle / scale
        func x(_ t: TimeInterval) -> CGFloat { middle + (t - time) * scale }
        // A line at every ten minutes, and the hour written on it.
        let zone = Double(player.day.secondsFromGMT)
        var tick = ((from + zone) / 600).rounded(.up) * 600 - zone
        while tick < to {
            let whole = (tick + zone).truncatingRemainder(dividingBy: 3600) == 0
            context.fill(Path(CGRect(x: x(tick), y: 0, width: 1, height: size.height)), with: .color(.primary.opacity(whole ? 0.22 : 0.09)))
            if whole { context.draw(Text(Show.time(tick, player.day.timeZone)).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.secondary), at: CGPoint(x: x(tick) + 4, y: 1), anchor: .topLeading) }
            tick += 600
        }
        let top = 14 * (1 - graph) + 14 * graph, bottom = size.height - 10 * (1 - graph) - 2 * graph
        for leg in player.day.legs where leg.segment.end > from && leg.segment.start < to {
            let s = leg.segment, box = CGRect(x: x(s.start), y: top, width: max(2, (s.end - s.start) * scale), height: bottom - top)
            let color: Color = s.kind == .run ? .riding : .lifting
            context.fill(Path(roundedRect: box, cornerRadius: 4 * (1 - graph) + 2), with: .color(color.opacity(s.inferred ? 0.25 : 1 - 0.72 * graph)))
        }
        if graph > 0.01 {
            let a = max(0, player.track.index(from) - 1), b = min(player.track.count, player.track.index(to) + 1)
            if b - a > 1 {
                let some = stride(from: a, to: b, by: max(1, (b - a) / 260)).map { player.track[$0] }
                let low = range.low, high = range.high, fast = max(1, player.day.topSpeed)
                func pieces(_ y: (TrackPoint) -> CGFloat) -> Path {
                    var p = Path(), last: TrackPoint?
                    for q in some {
                        let at = CGPoint(x: x(q.time), y: y(q))
                        // Nothing is drawn across a hole, where the phone was off.
                        if let last, q.time - last.time < 180 { p.addLine(to: at) } else { p.move(to: at) }
                        last = q
                    }
                    return p
                }
                let tall = bottom - top - 6
                context.stroke(pieces { top + 3 + (1 - ($0.altitude - low) / (high - low)) * tall }, with: .color(.primary.opacity(0.55 * graph)), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                if speeds {
                    context.stroke(pieces { bottom - 3 - min(1, ($0.speed ?? 0) / fast) * tall }, with: .color(Color(red: 0.95, green: 0.52, blue: 0.08).opacity(graph)), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                }
            }
            if let least = beats.map(\.rate).min(), let most = beats.map(\.rate).max() {
                for h in beats where h.time > from && h.time < to {
                    let y = bottom - 6 - (h.rate - least) / max(1, most - least) * (bottom - top - 12)
                    context.fill(Path(ellipseIn: CGRect(x: x(h.time) - 1.75, y: y - 1.75, width: 3.5, height: 3.5)), with: .color(.riding.opacity(graph)))
                }
            }
        }
        // Where you are.
        context.fill(Path(roundedRect: CGRect(x: middle - 1.25, y: 0, width: 2.5, height: size.height), cornerRadius: 1.25), with: .color(.accentColor))
        for y in [0, size.height - 3] { context.fill(Path(roundedRect: CGRect(x: middle - 5, y: y, width: 10, height: 3), cornerRadius: 1.5), with: .color(.accentColor)) }
    }

    private var range: (low: Double, high: Double) {
        let runs = player.day.legs.map(\.segment)
        guard let a = player.track.first?.altitude else { return (0, 1) }
        var low = a, high = a
        for s in runs { for t in [s.start, s.end] { if let h = player.track.at(t)?.altitude { low = min(low, h); high = max(high, h) } } }
        return (low - 10, max(low + 1, high + 10))
    }
}
