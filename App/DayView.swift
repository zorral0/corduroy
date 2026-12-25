import SkiCore
import SwiftUI

/// The day that's open: its track, the run being looked at, and its replay. The mountain behind and the sheet over it both read from here.
@MainActor @Observable final class OpenDay {
    private(set) var day: SkiDay
    private(set) var track: [TrackPoint] = []
    private(set) var lines: [Int: [Coordinate]] = [:]
    /// How fast each point of a run was, against the day's top speed.
    private(set) var heat: [Int: [Double]] = [:]
    /// Where each run was fastest.
    private(set) var fast: [Int: Coordinate] = [:]
    /// The run or lift being looked at, or nil for the whole day.
    var picked: Int?
    /// Where a finger is on a graph.
    var moment: TrackPoint?
    var player: Player?
    /// Set to start the replay as soon as the track is in.
    @ObservationIgnored var wantsReplay = false
    /// Where photos were taken.
    var photos: [Coordinate] = []
    private var loaded = false

    init(_ day: SkiDay) { self.day = day }

    /// Takes over changes made to the day while it's open, such as names and notes.
    func update(_ day: SkiDay) { if day.id == self.day.id { self.day = day } }

    var leg: SkiDay.Leg? { picked.flatMap { id in day.legs.first { $0.id == id } } }
    /// What the map should draw attention to.
    var focused: SkiDay.Leg? { player?.shown ?? leg }

    var fit: [Coordinate] {
        if let now = focused, let line = lines[now.id], line.count > 1 { return line }
        return day.legs.flatMap { lines[$0.id] ?? [] }
    }

    var pins: [MountainView.Pin] {
        var all: [MountainView.Pin] = []
        if let now = focused, let line = lines[now.id], line.count > 1 {
            all = [.init(kind: .start, at: line[0]), .init(kind: .end, at: line[line.count - 1])]
            if let spot = fast[now.id] { all.append(.init(kind: .fast, at: spot)) }
        }
        if player == nil { all += photos.enumerated().map { .init(kind: .photo, at: $0.element, id: $0.offset) } }
        if let here = player?.here ?? moment { all.append(.init(kind: focused?.segment.kind == .lift ? .riding : .you, at: Coordinate(here.latitude, here.longitude))) }
        return all
    }

    var names: Set<String> {
        let shown = focused.map { [$0] } ?? day.legs
        return Set(shown.flatMap { $0.trails.filter { $0.share >= 0.15 }.map(\.name) + [$0.lift].compactMap { $0 } })
    }

    /// The speed the reddest red stands for, while there's red to explain.
    var fastest: Double? { focused?.segment.kind == .run && day.topSpeed > 0 ? day.topSpeed : nil }

    func pick(_ leg: Int?) {
        moment = nil
        picked = leg
    }

    func replay(from start: TimeInterval? = nil) {
        moment = nil
        player = Player(day: day, track: track, from: start ?? leg?.segment.start)
    }

    /// Reads it all again after its timeline was changed.
    func reload(_ model: AppModel) async {
        loaded = false
        await load(model)
    }

    func load(_ model: AppModel) async {
        guard !loaded else { return }
        let store = model.store, day = day
        let (track, lines, heat, fast) = await Task.detached {
            let track = store.track(for: day).filter { $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= 50 }
            var lines: [Int: [Coordinate]] = [:], heat: [Int: [Double]] = [:], fast: [Int: Coordinate] = [:]
            for leg in day.legs where !leg.segment.inferred {
                let part = Player.thinned(track.filter { $0.time >= leg.segment.start && $0.time <= leg.segment.end })
                lines[leg.id] = Geo.eased(part.map { Coordinate($0.latitude, $0.longitude) }, reach: leg.segment.kind == .lift ? 90 : 14)
                guard leg.segment.kind == .run, part.count > 1 else { continue }
                let speeds = part.map { $0.speed ?? 0 }
                heat[leg.id] = speeds.indices.map { i in
                    let near = speeds[max(0, i - 2)...min(speeds.count - 1, i + 2)]
                    return near.reduce(0, +) / Double(near.count) / max(1, day.topSpeed)
                }
                fast[leg.id] = part.max { ($0.speed ?? 0) < ($1.speed ?? 0) }.map { Coordinate($0.latitude, $0.longitude) }
            }
            return (track, lines, heat, fast)
        }.value
        guard !Task.isCancelled else { return }
        (self.track, self.lines, self.heat, self.fast, loaded) = (track, lines, heat, fast, true)
        // Where the skiing began. The recording may have started at the hotel.
        let began = day.legs.first?.segment.start ?? 0
        // With no runs to go by, a mountain that's already up and was passed through will do.
        let ground = model.mountain.ground, passed = day.legs.isEmpty ? track.first { p in ground?.holds(Coordinate(p.latitude, p.longitude)) == true } : nil
        if let p = passed ?? track.first(where: { $0.time >= began }) ?? track.first { await model.mountain.show(ResortPlace(name: day.resort, place: Coordinate(p.latitude, p.longitude), zone: nil), library: model.library) }
        if wantsReplay { wantsReplay = false; replay() }
        #if DEBUG
        if model.replayFirst { model.replayFirst = false; replay() }
        if let run = model.runFirst { model.runFirst = nil; pick(run) }
        #endif
        if !day.isNamed { await model.name(day, track: store.track(for: day)) }
    }
}

/// The sheet over an open day: all of it, one run, or its replay.
struct DaySheet: View {
    @Environment(AppModel.self) private var model
    let open: OpenDay
    @State private var detent = Self.half

    private static let low = PresentationDetent.height(108)
    private static let half = PresentationDetent.fraction(0.58)

    var body: some View {
        Group {
            if let player = open.player {
                Fitted { ReplayPanel(open: open, player: player) }.transition(.opacity)
            } else {
                ZStack {
                    if let leg = open.leg { RunPanel(open: open, leg: leg).id(leg.id).transition(.opacity) }
                    else { DayPanel(open: open).transition(.opacity) }
                }
                .modifier(Riding(detents: [Self.low, Self.half, .large], detent: $detent))
            }
        }
        .animation(.smooth(duration: 0.3), value: open.picked)
        .animation(.smooth(duration: 0.3), value: open.player == nil)
        .onChange(of: open.picked) { if open.picked != nil { detent = Self.half } }
        .sensoryFeedback(.impact(weight: .light), trigger: open.picked)
        .sensoryFeedback(.impact(weight: .medium), trigger: open.player == nil)
    }
}

/// Everything about a day.
private struct DayPanel: View {
    @Environment(\.dynamicTypeSize) private var type
    @Environment(AppModel.self) private var model
    let open: OpenDay

    @State private var editing = false
    @State private var comparing = false
    @State private var sharing = false
    @State private var deleting = false
    @State private var timeline = false
    /// Goes out with a day sent to a friend, so it's made again when it changes.
    @AppStorage("my name") private var name = ""
    @State private var tabletop = false
    @State private var export: URL?
    @State private var sending: URL?
    @State private var beats: [HeartReading] = []
    /// Kilocalories, and whether something measured them or they're worked out from your weight.
    @State private var energy: (much: Double, measured: Bool)?

    private var day: SkiDay { open.day }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: Show.fullDate(day), detail: day.resort, close: { model.close() }) {
                Button("Share", systemImage: "square.and.arrow.up") { sharing = true }.buttonStyle(RoundStyle()).disabled(open.track.isEmpty)
            }
            .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 12)
            ScrollView {
                VStack(spacing: 22) {
                    tiles
                    StatStrip(stats: [
                        Stat(value: "\(day.runs.count) \(day.runs.count == 1 ? "run" : "runs")", name: "recorded", symbol: "arrow.triangle.2.circlepath"),
                        Stat(value: Show.height(day.vertical), name: "vertical", symbol: "arrow.down"),
                        Stat(value: Show.distance(day.distance), name: "distance", symbol: "arrow.right"),
                        Stat(value: Show.span(span.end - span.start), name: "total time", symbol: "clock"),
                        Stat(value: "\(day.lifts.count) \(day.lifts.count == 1 ? "lift" : "lifts")", name: "ridden", symbol: "cablecar"),
                    ] + (energy.map { [Stat(value: "\(Int($0.much.rounded())) kcal", name: $0.measured ? "burned" : "burned, roughly", symbol: "bolt.heart.fill")] } ?? []), counts: true)
                    if day.legs.isEmpty { nothing } else { bests }
                    if !day.notes.isEmpty { note }
                    if !day.legs.isEmpty { RunTable(open: open) }
                    DayPhotos(open: open)
                    RodeWith(day: day)
                    StackUp(day: day)
                    if beats.count > 5 { HeartSection(day: day, readings: beats) { open.pick($0) } } else if !day.legs.isEmpty { HeartInvitation() }
                    elevation
                    VStack(spacing: 10) {
                        Button("Share This Day", systemImage: "square.and.arrow.up") { sharing = true }.buttonStyle(WideStyle()).disabled(open.track.isEmpty)
                        Button("Edit Timeline", systemImage: "timeline.selection") { timeline = true }.buttonStyle(WideStyle()).disabled(open.track.isEmpty)
                        Button("Edit Notes and Resort", systemImage: "square.and.pencil") { editing = true }.buttonStyle(WideStyle())
                    }
                    Text("Trails and lifts © OpenStreetMap contributors. Terrain © Mapterhorn. Forest © ESA WorldCover.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
        #if DEBUG
        .task(id: open.track.count) { if !open.track.isEmpty, let also = model.also { model.also = nil; (sharing, comparing, editing, timeline, tabletop) = (also == "share", also == "compare", also == "edit", also == "timeline", also == "ar") } }
        #endif
        .sheet(isPresented: $editing) { EditDay(day: day) }
        .sheet(isPresented: $timeline) { EditTimeline(open: open) }
        .fullScreenCover(isPresented: $tabletop) { if let ground = model.mountain.ground { Tabletop(open: open, ground: ground, map: model.mountain.map, photo: model.mountain.look == .photo ? model.mountain.photo : nil) } }
        .sheet(isPresented: $comparing) { CompareView(day: day, track: open.track, first: toCompare) }
        .sheet(isPresented: $sharing) { ShareDay(day: day, track: open.track) }
        .alert("Delete this day?", isPresented: $deleting) {
            Button("Delete", role: .destructive) { let gone = day; model.close(); model.delete(gone) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Its track and notes will be gone for good.") }
        .task(id: ["\(open.track.count)", "\(day.hashValue)", name]) { await prepare() }
    }

    private var tiles: some View {
        HStack(spacing: 10) {
            Button("Replay", systemImage: "play.fill") { open.replay() }.buttonStyle(TileStyle(main: true)).disabled(open.track.isEmpty || day.legs.isEmpty)
            Button("Compare", systemImage: "arrow.left.arrow.right") { comparing = true }.buttonStyle(TileStyle()).disabled(open.track.isEmpty || day.runs.isEmpty)
            Button("AR", systemImage: "arkit") { tabletop = true }.buttonStyle(TileStyle()).disabled(open.track.isEmpty || model.mountain.ground == nil)
            Menu {
                Button("Edit Notes and Resort", systemImage: "square.and.pencil") { editing = true }
                Button("Edit Timeline", systemImage: "timeline.selection") { timeline = true }.disabled(open.track.isEmpty)
                Divider()
                if let sending { ShareLink(item: sending) { Label("Send to a Friend", systemImage: "paperplane") } }
                if let export { ShareLink("Export as GPX", item: export) }
                Divider()
                Button("Delete Day", systemImage: "trash", role: .destructive) { deleting = true }
            } label: { Image(systemName: "ellipsis").font(.title3.weight(.bold)) }
                .buttonStyle(TileStyle()).frame(width: 56).accessibilityLabel("More")
        }
    }

    private var span: (start: TimeInterval, end: TimeInterval) {
        (day.legs.first?.segment.start ?? day.start, day.legs.last?.segment.end ?? day.end)
    }

    /// One from the trail skied most, since that has the most to compare with.
    private var toCompare: SkiDay.Leg? {
        let same = Dictionary(grouping: day.runs.filter { $0.mainTrail != nil }) { $0.mainTrail!.name }
        return same.values.max { ($0.count, $1[0].id) < ($1.count, $0[0].id) }?.first ?? day.runs.first
    }

    /// Said plainly, so an empty page doesn't look broken.
    private var nothing: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("No runs or lifts in this one").font(.headline.weight(.bold))
            Text("It was too short, or never went far enough up or down. If you did ski, Edit Timeline can add what’s missing.").font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading).cardBox()
    }

    private var note: some View {
        Button { editing = true } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "quote.opening").foregroundStyle(.secondary)
                Text(day.notes).multilineTextAlignment(.leading).foregroundStyle(Color.primary)
            }
            .cardBox()
        }
        .buttonStyle(Press()).accessibilityHint("Edits the note")
    }

    private var bests: some View {
        let fastest = day.runs.max { $0.segment.topSpeed < $1.segment.topSpeed }
        let tallest = day.runs.max { $0.segment.vertical < $1.segment.vertical }
        let longest = day.runs.max { $0.segment.distance < $1.segment.distance }
        return VStack(spacing: 18) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: type.isAccessibilitySize ? 260 : 130), spacing: 10)], spacing: 10) {
                if let f = fastest { well(Stat(value: Show.speed(f.segment.topSpeed), name: "top speed", symbol: "flame.fill"), f.id) }
                if let t = tallest { well(Stat(value: Show.height(t.segment.vertical), name: "tallest run", symbol: "arrow.down"), t.id) }
                if let peak = open.track.max(by: { $0.altitude < $1.altitude }) {
                    StatWell(stat: Stat(value: Show.height(peak.altitude), name: "highest point", symbol: "mountain.2.fill"), counts: true)
                } else { StatWell(stat: Stat(value: Show.height(0), name: "highest point", symbol: "mountain.2.fill")) }
                if let l = longest { well(Stat(value: Show.distance(l.segment.distance), name: "longest run", symbol: "arrow.right"), l.id) }
            }
            TimeSplit(riding: day.skiingTime, lifting: day.liftTime, resting: day.restingTime, counts: true)
            VStack(spacing: 6) {
                Wipe { DayTimeline(day: day, time: open.moment?.time) }.frame(height: 30)
                HStack { Text(Show.time(span.start, day.timeZone)); Spacer(); Text(Show.time(span.end, day.timeZone)) }
                    .font(.footnote).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .cardBox()
    }

    private func well(_ stat: Stat, _ leg: Int) -> some View {
        Button { open.pick(leg) } label: { StatWell(stat: stat, opens: true, counts: true) }.buttonStyle(Press()).accessibilityHint("Shows that run on the mountain")
    }

    private var elevation: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Elevation").font(.headline.weight(.bold))
            ElevationProfile(day: day, track: open.track, picked: nil, moment: Binding(get: { open.moment }, set: { open.moment = $0 })).frame(height: 150)
        }
        .cardBox()
    }

    private func prepare() async {
        beats = await model.beats(for: day)
        let burned = await Health.shared.energy(of: day)
        energy = burned.map { ($0, true) } ?? (day.runs.isEmpty ? nil : Rider.shared.weight.map { (day.energy(weight: $0), false) })
        guard !open.track.isEmpty else { return }
        let whole = open.track, day = day
        sending = model.sendable(day, track: whole)
        export = await Task.detached {
            let file = URL.temporaryDirectory.appending(path: "\(day.resort.replacing("/", with: "-")).gpx")
            return (try? Data(MapFile.gpx(track: whole, name: day.resort).utf8).write(to: file)).map { file }
        }.value
    }
}

/// Every run in a table: its trail stays put while the numbers slide sideways.
private struct RunTable: View {
    let open: OpenDay
    @State private var lifts = false
    @ScaledMetric(relativeTo: .subheadline) private var row = 46.0
    @ScaledMetric(relativeTo: .subheadline) private var column = 78.0

    private var rows: [SkiDay.Leg] { lifts ? open.day.lifts : open.day.runs }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Runs").tag(false).font(.title3.weight(.heavy)).foregroundStyle(lifts ? .tertiary : .primary).onTapGesture { lifts = false }.accessibilityAddTraits(lifts ? .isButton : [.isButton, .isSelected])
                Text("Lifts").font(.title3.weight(.heavy)).foregroundStyle(lifts ? .primary : .tertiary).onTapGesture { lifts = true }.accessibilityAddTraits(lifts ? [.isButton, .isSelected] : .isButton)
                Spacer()
            }
            .frame(minHeight: 32)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    cell("", header: true).frame(maxWidth: .infinity)
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, leg in
                        line(leg) {
                            HStack(spacing: 8) {
                                Text("\(i + 1)").font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 20, alignment: .leading)
                                if !lifts { leg.sign.sign.font(.caption).foregroundStyle(leg.sign.color).frame(width: 18).accessibilityLabel(leg.sign.label) }
                                Text(leg.title).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
                .frame(width: 164)
                ScrollView(.horizontal) {
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            cell("Start", header: true); cell("Time", header: true)
                            cell(lifts ? "Climb (\(high))" : "Vertical (\(high))", header: true)
                            cell("Distance (\(far))", header: true)
                            if !lifts { cell("Top (\(quick))", header: true) }
                            cell("Average (\(quick))", header: true)
                        }
                        ForEach(rows) { leg in
                            let s = leg.segment
                            line(leg) {
                                HStack(spacing: 0) {
                                    cell(Show.time(s.start, open.day.timeZone)); cell(Show.minutes(s.duration))
                                    cell(bare(Show.height(s.vertical))); cell(bare(Show.distance(s.distance)))
                                    if !lifts { cell(bare(Show.speed(s.topSpeed))) }
                                    cell(bare(Show.speed(leg.averageSpeed)))
                                }
                            }
                        }
                    }
                    .padding(.trailing, 8)
                }
                .scrollIndicators(.hidden)
            }
            .padding(.leading, 14).padding(.vertical, 4)
            .background(Color.card, in: .rect(cornerRadius: 22)).clipShape(.rect(cornerRadius: 22))
        }
        .animation(.snappy(duration: 0.25), value: lifts)
        .sensoryFeedback(.selection, trigger: lifts)
    }

    private func line(_ leg: SkiDay.Leg, @ViewBuilder _ inside: () -> some View) -> some View {
        Button { open.pick(leg.id) } label: {
            inside().frame(height: row).overlay(alignment: .top) { Divider() }.contentShape(.rect)
        }
        .buttonStyle(CardButton())
    }

    private func cell(_ text: String, header: Bool = false) -> some View {
        Text(text).font(header ? .caption.weight(.medium) : .subheadline).monospacedDigit().foregroundStyle(header ? .secondary : .primary)
            .lineLimit(1).minimumScaleFactor(0.7).frame(width: header && text.isEmpty ? nil : column, height: header ? 34 : row, alignment: .trailing)
    }

    /// The units are in the heading, so the rows don't repeat them.
    private func bare(_ s: String) -> String { String(s.prefix { !$0.isLetter }).trimmingCharacters(in: .whitespaces) }
    private var high: String { Show.metric ? "m" : "ft" }
    private var far: String { Show.metric ? "km" : "mi" }
    private var quick: String { Show.metric ? "km/h" : "mph" }
}

/// One run or lift, with its speed and height along the way.
private struct RunPanel: View {
    @Environment(AppModel.self) private var model
    @State private var beats: [HeartReading] = []
    let open: OpenDay
    let leg: SkiDay.Leg
    @State private var comparing = false

    var body: some View {
        let s = leg.segment, run = s.kind == .run, all = run ? open.day.runs : open.day.lifts, place = all.firstIndex { $0.id == leg.id } ?? 0
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                Button("Back to the Day", systemImage: "chevron.left") { open.pick(nil) }.buttonStyle(RoundStyle()).frame(width: 96, alignment: .leading)
                VStack(spacing: 2) {
                    Text(leg.title).font(.title2.weight(.heavy)).lineLimit(2).minimumScaleFactor(0.7)
                    HStack(spacing: 5) {
                        if run { leg.sign.sign.font(.caption2).foregroundStyle(leg.sign.color) }
                        Text("\(run ? "Run" : "Lift") \(place + 1), \(Show.time(s.start, open.day.timeZone))")
                    }
                    .font(.subheadline).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 46)
                HStack(spacing: 0) {
                    step("Previous", "chevron.up", place > 0 ? all[place - 1].id : nil)
                    step("Next", "chevron.down", place + 1 < all.count ? all[place + 1].id : nil)
                }
                .background(Color.card, in: .capsule).overlay { Capsule().strokeBorder(Color.primary.opacity(0.08)) }
            }
            .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 12)
            ScrollView {
                VStack(spacing: 20) {
                    HStack(spacing: 10) {
                        Button("Replay", systemImage: "play.fill") { open.replay(from: s.start) }.buttonStyle(TileStyle(main: true))
                        if run { Button("Compare", systemImage: "arrow.left.arrow.right") { comparing = true }.buttonStyle(TileStyle()) }
                    }
                    StatStrip(stats: [
                        run ? Stat(value: Show.speed(s.topSpeed), name: "top speed", symbol: "flame.fill") : nil,
                        Stat(value: Show.height(s.vertical), name: run ? "vertical" : "climb", symbol: run ? "arrow.down" : "arrow.up"),
                        Stat(value: Show.distance(s.distance), name: "distance", symbol: "arrow.right"),
                        Stat(value: Show.speed(leg.averageSpeed), name: "average", symbol: "gauge.with.dots.needle.50percent"),
                        Stat(value: Show.lap(s.duration), name: "total time", symbol: "clock"),
                        beats.average(s.start, s.end).map { Stat(value: bpm($0), name: "heart rate", symbol: "heart.fill") },
                        beats.between(s.start, s.end).map(\.rate).max().map { Stat(value: bpm($0), name: "highest", symbol: "heart.fill") },
                    ].compactMap { $0 }, counts: true)
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Speed and height").font(.headline.weight(.bold))
                        RunGraph(track: open.track.filter { $0.time >= s.start && $0.time <= s.end }, top: open.day.topSpeed, zone: open.day.timeZone,
                                 moment: Binding(get: { open.moment }, set: { open.moment = $0 })).frame(height: 170)
                    }
                    .cardBox()
                    if leg.trails.filter({ $0.share >= 0.08 }).count > 1 {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("On the way down").font(.headline.weight(.bold))
                            ForEach(Array(leg.trails.filter { $0.share >= 0.08 }.enumerated()), id: \.offset) { _, t in
                                HStack {
                                    TrailSign(name: t.name, difficulty: .some(t.difficulty))
                                    Spacer(minLength: 12)
                                    Text(t.share.formatted(.percent.precision(.fractionLength(0)))).font(.headline).monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                        }
                        .cardBox()
                    }
                }
                .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
        .sheet(isPresented: $comparing) { CompareView(day: open.day, track: open.track, first: leg) }
        .task(id: open.day.id) { beats = await model.beats(for: open.day) }
    }

    private func step(_ name: String, _ symbol: String, _ to: Int?) -> some View {
        Button(name, systemImage: symbol) { open.pick(to) }.labelStyle(.iconOnly).font(.headline).foregroundStyle(to == nil ? .tertiary : .primary)
            .frame(width: 48, height: 46).contentShape(.rect).buttonStyle(Press()).disabled(to == nil)
    }
}

/// Speed over the shape of the hill. Drag along it and you move down the run on the mountain behind.
struct RunGraph: View {
    let track: [TrackPoint]
    /// The speed that's fully red, the same for every run of the day.
    let top: Double
    let zone: TimeZone
    @Binding var moment: TrackPoint?

    var body: some View {
        let most = max(1, track.compactMap(\.speed).max() ?? 1)
        VStack(spacing: 8) {
            HStack {
                let now = moment
                Text(now.map { Show.exact($0.time, zone) } ?? "Drag to look along the run").foregroundStyle(now == nil ? .secondary : .primary)
                Spacer()
                if let now {
                    Label(Show.height(now.altitude), systemImage: "mountain.2.fill").foregroundStyle(.secondary)
                    Label(Show.speed(now.speed ?? 0), systemImage: "gauge.with.dots.needle.67percent").frame(minWidth: 92, alignment: .trailing)
                }
            }
            .font(.subheadline.weight(.semibold)).monospacedDigit().labelStyle(Tight())
            GeometryReader { box in
                Canvas { draw($0, $1, most) }
                    .contentShape(.rect)
                    .gesture(DragGesture(minimumDistance: 4).onChanged { moment = reading($0.location.x / max(1, box.size.width)) }.onEnded { _ in moment = nil })
            }
        }
        .sensoryFeedback(.selection, trigger: moment == nil)
        .accessibilityElement().accessibilityLabel("Speed on this run, up to \(Show.speed(most))")
    }

    private struct Tight: LabelStyle {
        func makeBody(configuration: Configuration) -> some View { HStack(spacing: 4) { configuration.icon.imageScale(.small); configuration.title } }
    }

    private func reading(_ f: CGFloat) -> TrackPoint? {
        guard let a = track.first, let b = track.last else { return nil }
        let t = a.time + (b.time - a.time) * Double(min(1, max(0, f)))
        return track.min { abs($0.time - t) < abs($1.time - t) }
    }

    private func draw(_ context: GraphicsContext, _ size: CGSize, _ most: Double) {
        guard let a = track.first, let b = track.last, b.time > a.time else { return }
        let low = track.map(\.altitude).min()!, high = max(low + 1, track.map(\.altitude).max()!)
        func x(_ t: TimeInterval) -> CGFloat { CGFloat((t - a.time) / (b.time - a.time)) * size.width }
        var hill = Path()
        hill.addLines(track.map { CGPoint(x: x($0.time), y: 6 + (1 - ($0.altitude - low) / (high - low)) * (size.height - 20)) })
        var under = hill
        under.addLine(to: CGPoint(x: size.width, y: size.height)); under.addLine(to: CGPoint(x: 0, y: size.height)); under.closeSubpath()
        context.fill(under, with: .color(.lifting.opacity(0.1)))
        context.stroke(hill, with: .color(.lifting.opacity(0.4)), lineWidth: 1.5)
        var line = Path()
        let step = max(1, track.count / Int(max(60, size.width)))
        line.addLines(stride(from: 0, to: track.count, by: step).map { track[$0] }.map { CGPoint(x: x($0.time), y: size.height - 3 - ($0.speed ?? 0) / most * (size.height - 12)) })
        // Colored by height on the graph, which is speed, so it matches the line on the mountain.
        let stops = Gradient(colors: (0...6).map { i in let c = SpeedColor.at(Double(i) / 6 * most / max(1, top)); return Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z)) })
        context.stroke(line, with: .linearGradient(stops, startPoint: CGPoint(x: 0, y: size.height), endPoint: CGPoint(x: 0, y: 8)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
        if let moment, moment.time >= a.time, moment.time <= b.time {
            context.fill(Path(roundedRect: CGRect(x: x(moment.time) - 1.25, y: 0, width: 2.5, height: size.height), cornerRadius: 1.25), with: .color(.accentColor))
        }
    }
}

/// Where this day stands among all your others.
private struct StackUp: View {
    @Environment(AppModel.self) private var model
    let day: SkiDay

    var body: some View {
        if model.days.count > 1 {
            VStack(alignment: .leading, spacing: 10) {
                Text("Against your other days").font(.title3.weight(.heavy))
                VStack(spacing: 0) {
                    row("Vertical", Show.height(day.vertical), \.vertical)
                    Divider()
                    row("Runs", "\(day.runs.count)") { Double($0.runs.count) }
                    Divider()
                    row("Top speed", Show.speed(day.topSpeed), \.topSpeed)
                    Divider()
                    row("Time riding", Show.span(day.skiingTime), \.skiingTime)
                }
                .cardBox(14)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ name: String, _ value: String, _ of: (SkiDay) -> Double) -> some View {
        let mine = of(day), best = max(0.001, model.days.map(of).max() ?? 1), rank = model.days.filter { of($0) > mine }.count + 1
        return HStack(spacing: 12) {
            Text("#\(rank)").font(.headline.weight(.heavy)).monospacedDigit().foregroundStyle(rank == 1 ? Color.riding : .secondary).frame(minWidth: 40, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                HStack { Text(name).font(.subheadline.weight(.semibold)); Spacer(); Amount(text: value, style: .headline) }
                Capsule().fill(Color.primary.opacity(0.08)).frame(height: 5)
                    .overlay(alignment: .leading) { GeometryReader { g in Capsule().fill(rank == 1 ? Color.riding : .accentColor).frame(width: max(5, g.size.width * mine / best)) } }
            }
        }
        .padding(.vertical, 9).accessibilityElement(children: .combine)
    }
}

extension SkiDay.Leg {
    /// While moving, so a rest halfway doesn't count against it.
    var averageSpeed: Double { segment.distance / max(1, segment.movingTime > 0 ? segment.movingTime : segment.duration) }
}

/// The height of the whole day over time. Drag along it to see where you were.
struct ElevationProfile: View {
    let day: SkiDay
    let track: [TrackPoint]
    let picked: Int?
    @Binding var moment: TrackPoint?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if let moment {
                    Text(Show.time(moment.time, day.timeZone))
                    Spacer()
                    Text(Show.height(moment.altitude))
                    if let speed = moment.speed { Text(Show.speed(speed)).frame(minWidth: 72, alignment: .trailing) }
                } else {
                    Text("\(Show.height(range.low)) to \(Show.height(range.high))")
                }
            }
            .font(.subheadline).monospacedDigit().foregroundStyle(moment == nil ? .secondary : .primary)

            GeometryReader { box in
                Canvas { context, size in draw(context, size) }
                    .contentShape(.rect)
                    .gesture(DragGesture(minimumDistance: 6)
                        .onChanged { moment = reading(at: $0.location.x, box.size.width) }
                        .onEnded { _ in moment = nil })
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Elevation through the day, from \(Show.height(range.low)) to \(Show.height(range.high))")
    }

    private var span: (start: TimeInterval, end: TimeInterval) {
        (day.legs.first?.segment.start ?? day.start, day.legs.last?.segment.end ?? day.end)
    }
    private var range: (low: Double, high: Double) {
        var low = Double.infinity, high = -Double.infinity
        for p in track { low = min(low, p.altitude); high = max(high, p.altitude) }
        return track.isEmpty ? (0, 1) : (low, high)
    }

    private func reading(at x: CGFloat, _ width: CGFloat) -> TrackPoint? {
        let t = span.start + (span.end - span.start) * Double(min(1, max(0, x / max(1, width))))
        return track.min { abs($0.time - t) < abs($1.time - t) }
    }

    private func draw(_ context: GraphicsContext, _ size: CGSize) {
        let (start, end) = span, (low, high) = range
        guard !track.isEmpty, end > start, high > low else { return }
        func place(_ p: TrackPoint) -> CGPoint {
            CGPoint(x: (p.time - start) / (end - start) * size.width, y: 3 + (1 - (p.altitude - low) / (high - low)) * (size.height - 6))
        }
        // One piece for each stretch without a hole, so nothing is drawn where the phone was off.
        var pieces: [[TrackPoint]] = []
        for p in track where p.time >= start && p.time <= end {
            if let last = pieces.last?.last, p.time - last.time <= 300 { pieces[pieces.count - 1].append(p) } else { pieces.append([p]) }
        }
        for piece in pieces where piece.count > 1 {
            var line = Path()
            line.addLines(piece.map(place))
            var under = line
            under.addLine(to: CGPoint(x: place(piece.last!).x, y: size.height))
            under.addLine(to: CGPoint(x: place(piece[0]).x, y: size.height))
            under.closeSubpath()
            context.fill(under, with: .color(.lifting.opacity(0.1)))
            context.stroke(line, with: .color(.lifting.opacity(0.55)), lineWidth: 1.5)
        }
        for leg in day.runs {
            var line = Path()
            line.addLines(track.filter { $0.time >= leg.segment.start && $0.time <= leg.segment.end }.map(place))
            context.stroke(line, with: .color(.riding.opacity(picked != nil && picked != leg.id ? 0.25 : 1)), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        }
        if let moment {
            let at = place(moment)
            context.fill(Path(CGRect(x: at.x - 0.75, y: 0, width: 1.5, height: size.height)), with: .color(.accentColor))
            context.fill(Path(ellipseIn: CGRect(x: at.x - 6, y: at.y - 6, width: 12, height: 12)), with: .color(.accentColor))
        }
    }
}
