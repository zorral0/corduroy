import SkiCore
import SwiftUI

/// Recording, read at arm's length, in glare, with gloves on: big numbers and one big button.
struct RecordPanel: View {
    @Environment(AppModel.self) private var model
    @State private var finishing = false
    @State private var deleting = false
    @State private var gear = Gear.chosen
    @State private var choosing = false
    @State private var looking = false
    @State private var paper = false
    /// The message with where you are, waiting to be sent.
    @State private var spot: SpotMessage?

    private var recorder: Recorder { model.recorder }

    var body: some View {
        VStack(spacing: 16) {
            if recorder.phase == .idle { idle } else { live }
        }
        .animation(.smooth(duration: 0.3), value: recorder.phase)
        .sensoryFeedback(.impact(weight: .heavy), trigger: recorder.phase)
        .sensoryFeedback(.success, trigger: recorder.runs.count) { $1 > $0 }
        .confirmationDialog("Finish for the day?", isPresented: $finishing, titleVisibility: .visible) {
            Button("Save Day") { Task { await model.saveRecording() } }
            Button("Delete Recording", role: .destructive) { deleting = true }
            Button("Keep Recording", role: .cancel) { recorder.resume() }
        } message: {
            Text("^[\(recorder.runs.count) run](inflect: true) and \(Show.height(recorder.vertical)) so far.")
        }
        .alert("Delete this recording?", isPresented: $deleting) {
            Button("Delete", role: .destructive) { recorder.forget(); model.showsRecorder = false }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("^[\(recorder.runs.count) run](inflect: true) and \(Show.height(recorder.vertical)) will be gone for good.")
        }
    }

    @ViewBuilder private var idle: some View {
        SheetHeader(title: "Record", detail: nil, close: { model.showsRecorder = false }) {
            Button("Settings", systemImage: "gearshape.fill") { model.modal = .settings }.buttonStyle(RoundStyle())
        }
        if recorder.permission == .denied || recorder.permission == .restricted {
            Text("Recording needs your location. Turn it on in Settings, under Location, and choose While Using the App.").font(.callout)
            Link(destination: URL(string: UIApplication.openSettingsURLString)!) { wide("Open Settings", "gear") }.buttonStyle(BigStyle(color: .accentColor))
        } else {
            Button { choosing = true } label: {
                HStack(spacing: 14) {
                    Image(systemName: gear.symbol).font(.title2.weight(.semibold)).foregroundStyle(Color.accentColor).frame(width: 34)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Riding").font(.footnote).foregroundStyle(.secondary)
                        Text(gear.label).font(.headline).foregroundStyle(Color.primary)
                    }
                    Spacer()
                    Image(systemName: "chevron.down").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14).frame(minHeight: 60).background(Color.card, in: .rect(cornerRadius: 18)).contentShape(.rect)
            }
            .buttonStyle(CardButton())
            .sheet(isPresented: $choosing) { GearSheet(gear: $gear) }
            .onChange(of: gear) { Gear.chosen = gear }
            .sensoryFeedback(.selection, trigger: gear)
            Button { recorder.start() } label: { wide("Start", "play.fill") }.buttonStyle(BigStyle(color: .accentColor))
        }
    }

    @ViewBuilder private var live: some View {
        Button { model.modal = .search } label: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                Text("Find a trail, lift or lunch")
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary).padding(.horizontal, 14).frame(minHeight: 46).background(Color.primary.opacity(0.07), in: .capsule).contentShape(.capsule)
        }
        .buttonStyle(Press()).disabled(model.mountain.map == nil)
        HStack(spacing: 10) {
            Button("Friends", systemImage: "person.2.fill") { model.modal = .meet }.buttonStyle(TileStyle())
            Button("Stats", systemImage: "list.number") { model.modal = .runs }.buttonStyle(TileStyle())
            Button("Ski Patrol", systemImage: "cross.fill") { model.modal = .patrol }.buttonStyle(TileStyle(tint: .riding))
            MoreMenu(hasMap: model.mountain.map != nil, resort: model.mountain.resort?.name, hasPlace: !recorder.track.isEmpty) { choice in
                switch choice {
                case .help: model.modal = .help
                case .heart: model.modal = .health
                case .hide: model.showsRecorder = false
                case .resort: if let place = model.mountain.resort { model.showsRecorder = false; model.visit(place) }
                case .mark: markSpot()
                case .send: spot = recorder.track.last.map { SpotMessage(words: SendSpot.words(Coordinate($0.latitude, $0.longitude), on: model.mountain.map)) }
                case .peaks: looking = true
                case .paper: paper = true
                case .route: model.draw(.route)
                case .settings: model.modal = .settings
                }
            }
            .equatable()
        }
        .fullScreenCover(isPresented: $looking) { if let map = model.mountain.map, let ground = model.mountain.ground { PeakFinder(map: map, ground: ground, here: recorder.track.last.map { Coordinate($0.latitude, $0.longitude) }) } }
        .sheet(item: $spot) { SharePage(words: $0.words).presentationDetents([.medium, .large]).ignoresSafeArea() }
        .fullScreenCover(isPresented: $paper) { if let place = model.mountain.resort { PaperMap(place: place) } }
        StatStrip(stats: [
            Stat(value: "\(recorder.runs.count) \(recorder.runs.count == 1 ? "run" : "runs")", name: "recorded", symbol: "arrow.triangle.2.circlepath"),
            Stat(value: Show.height(recorder.vertical), name: "vertical", symbol: "arrow.down"),
            Stat(value: Show.height(recorder.track.last?.altitude ?? 0), name: "altitude", symbol: "mountain.2.fill"),
            Stat(value: Show.fine(recorder.topSpeed), name: "top speed", symbol: "flame.fill"),
        ], fits: true)
        if recorder.phase == .paused {
            Text(model.saving ? "Putting your day in the logbook." : recorder.resumesAt.map { "Carries on by itself at \($0.formatted(date: .omitted, time: .shortened))." } ?? "No need to pause on lifts. They’re noticed by themselves.").font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            // Looks again now and then, since nothing else happens while there's no signal.
            TimelineView(.periodic(from: .now, by: 5)) { _ in HStack(alignment: .firstTextBaseline) {
                Text(headline).font(.title3.weight(.heavy)).lineLimit(1).minimumScaleFactor(0.7)
                Text(detail).font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 8)
                Amount(text: Show.speed(recorder.speed), style: .title2).contentTransition(.numericText()).animation(.snappy, value: recorder.speed).fixedSize()
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge).accessibilityElement(children: .combine) }
        }
        HStack(spacing: 10) {
            if recorder.phase == .recording {
                Button { recorder.pause() } label: { wide("Pause", "pause.fill") }.buttonStyle(BigStyle(color: .lifting))
            } else {
                HStack(spacing: 0) {
                    Button { recorder.resume() } label: { wide("Resume", "play.fill").frame(maxWidth: .infinity, minHeight: 58).contentShape(.rect) }
                    Rectangle().fill(Color(0xFFFFFF, 0x11161B).opacity(0.35)).frame(width: 1, height: 30)
                    Menu("Resume Later", systemImage: "timer") {
                        ForEach([15.0, 30, 45, 60, 90], id: \.self) { m in Button(m < 60 ? "In \(Int(m)) Minutes" : m == 60 ? "In an Hour" : "In an Hour and a Half") { recorder.resume(in: m) } }
                        if recorder.resumesAt != nil { Divider(); Button("Stay Paused", systemImage: "pause") { recorder.stayPaused() } }
                    }
                    .labelStyle(.iconOnly).font(.title3.weight(.bold)).frame(width: 58, height: 58).contentShape(.rect)
                }
                .foregroundStyle(Color(0xFFFFFF, 0x11161B)).background(OpenState.open.color, in: .capsule).buttonStyle(Press()).disabled(model.saving).opacity(model.saving ? 0.5 : 1)
                Button { finishing = true } label: { if model.saving { ProgressView() } else { wide("Finish", "flag.checkered") } }.buttonStyle(BigStyle()).disabled(model.saving).containerRelativeFrame(.horizontal) { w, _ in w * 0.37 }
            }
        }
    }

    /// Keeps where you are as a place on the map, and opens it to be named.
    private func markSpot() {
        guard let p = recorder.track.last else { return }
        let item = SavedItem(name: "Spot at \(Show.time(p.time, .current))", shape: .place, path: [Coordinate(p.latitude, p.longitude)])
        model.saved.append(item)
        model.mountain.showsSaved = true
        model.modal = .savedItem(item.id)
    }

    private func wide(_ title: LocalizedStringKey, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.title3.weight(.bold))
    }

    private struct BigStyle: ButtonStyle {
        var color = Color.riding
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .foregroundStyle(Color(0xFFFFFF, 0x11161B))
                .frame(maxWidth: .infinity, minHeight: 58)
                .background(color, in: .capsule)
                .scaleEffect(configuration.isPressed ? 0.97 : 1).opacity(configuration.isPressed ? 0.85 : 1)
                .animation(.snappy(duration: 0.18), value: configuration.isPressed)
                .contentShape(.capsule)
        }
    }

    private var headline: String {
        guard let leg = recorder.current else { return recorder.track.isEmpty ? "Finding you" : recorder.moving ? "Moving" : "Stopped" }
        // While skiing, the trail you're on now matters more than the one you spent longest on.
        if leg.segment.kind == .run { return leg.trails.last?.name ?? "Skiing" }
        return leg.title
    }

    private var detail: String {
        guard let s = recorder.current?.segment else {
            return recorder.track.last.map { "At \(Show.height($0.altitude))" } ?? "This takes a few seconds outside"
        }
        return s.kind == .run ? "\(Show.height(s.vertical)) down" : "\(Show.height(s.vertical)) up"
    }
}

/// What you're riding, as a grid of big buttons.
struct GearSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var gear: Gear

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                SheetHeader(title: "What Are You Riding?", detail: nil, close: { dismiss() }) { Color.clear.frame(width: 46, height: 46) }
                grid("Downhill", Gear.downhill)
                grid("Backcountry", Gear.uphill)
            }
            .padding(16)
        }
        .background(Color.page).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }

    private func grid(_ name: String, _ all: [Gear]) -> some View {
        VStack(spacing: 10) {
            Text(name).font(.headline.weight(.bold))
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                ForEach(all, id: \.self) { g in
                    let on = g == gear
                    Button { gear = g; dismiss() } label: {
                        VStack(alignment: .leading, spacing: 12) {
                            Image(systemName: g.symbol).font(.title2.weight(.semibold)).frame(height: 28)
                            Text(g.label).font(.headline).foregroundStyle(on ? Color(0xFFFFFF, 0x0B1117) : .primary)
                        }
                        .foregroundStyle(on ? Color(0xFFFFFF, 0x0B1117) : .accentColor)
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(on ? Color.accentColor : .card, in: .rect(cornerRadius: 18)).contentShape(.rect)
                    }
                    .buttonStyle(Press()).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }
}

/// How good the signal is, beside the map while a recording is open.
struct SignalPill: View {
    let recorder: Recorder

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in pill }
    }

    @ViewBuilder private var pill: some View {
        let off = recorder.phase == .recording ? (recorder.fresh ?? (recorder.still ? recorder.track.last : nil))?.horizontalAccuracy : nil
        let bars = off.map { $0 < 0 ? 0 : $0 <= 10 ? 3 : $0 <= 25 ? 2 : 1 } ?? 0
        if recorder.phase != .idle {
            HStack(spacing: 6) {
                Image(systemName: "cellularbars", variableValue: Double(bars) / 3)
                Text(recorder.phase == .paused ? "Paused" : bars == 0 ? "Searching" : "GPS")
            }
            .font(.footnote.weight(.bold)).foregroundStyle(recorder.phase == .paused ? .secondary : bars >= 2 ? OpenState.open.color : OpenState.hold.color)
            .padding(.horizontal, 12).frame(height: 32).floating(in: .capsule)
            .accessibilityElement().accessibilityLabel(off.map { "GPS is right to about \(Show.height(max(1, $0)))" } ?? (recorder.phase == .paused ? "Paused" : "Looking for GPS"))
        }
    }
}

/// Today's runs with all their numbers, over the map they were skied on. Tap one to see just that run.
struct RunsSoFar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var detent = Self.half
    static let half = PresentationDetent.fraction(0.64)

    var body: some View {
        let r = model.recorder, legs = r.legs.filter { $0.segment.kind != .climb }, runs = r.runs
        let moving = runs.reduce(0) { $0 + $1.segment.movingTime }, far = runs.reduce(0) { $0 + $1.segment.distance }
        let out = (r.track.last?.time ?? 0) - (r.track.first?.time ?? 0)
        VStack(spacing: 0) {
            SheetHeader(title: "Today So Far", detail: nil, close: { dismiss() }) { Color.clear.frame(width: 46, height: 46) }.padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 12)
            StatStrip(stats: [
                Stat(value: Show.span(out), name: "total time", symbol: "stopwatch"),
                Stat(value: Show.runs(runs.count), name: "recorded", symbol: "arrow.triangle.2.circlepath"),
                Stat(value: Show.height(r.vertical), name: "vertical", symbol: "arrow.down"),
                Stat(value: Show.distance(far), name: "distance", symbol: "arrow.right"),
                Stat(value: Show.fine(r.topSpeed), name: "top speed", symbol: "flame.fill"),
                Stat(value: Show.fine(moving > 0 ? far / moving : 0), name: "average", symbol: "gauge.with.dots.needle.50percent"),
            ] + (Pulse.shared.readings.count > 5 ? [Stat(value: bpm(Pulse.shared.readings.reduce(0) { $0 + $1.rate } / Double(Pulse.shared.readings.count)), name: "heart rate", symbol: "heart.fill")] : []))
            .padding(.horizontal, 20).padding(.bottom, 14)
            Divider()
            ScrollView {
                VStack(spacing: 14) {
                    if runs.isEmpty {
                        ContentUnavailableView("No Runs Yet", systemImage: "figure.skiing.downhill", description: Text("Each one shows up here as you ski it.")).padding(.top, 10)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(runs.enumerated().reversed()), id: \.element.id) { i, leg in
                                row(leg, title: i < runs.count - 1 ? "Run \(i + 1)" : r.current?.id == leg.id ? "This Run" : "Last Run")
                                if i > 0 { Divider().padding(.horizontal, 14) }
                            }
                        }
                        .background(Color.card, in: .rect(cornerRadius: 22)).clipShape(.rect(cornerRadius: 22))
                    }
                    if !legs.isEmpty {
                        let lifting = legs.filter { $0.segment.kind == .lift }.reduce(0) { $0 + $1.segment.duration }
                        TimeSplit(riding: moving, lifting: lifting, resting: max(0, out - moving - lifting)).cardBox()
                    }
                }
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
        .sensoryFeedback(.selection, trigger: r.spotlight)
        .background(Color.page).presentationDetents([Self.half, .large], selection: $detent).presentationDragIndicator(.visible)
        .presentationBackgroundInteraction(.enabled(upThrough: Self.half)).presentationContentInteraction(.scrolls)
    }

    private func row(_ leg: SkiDay.Leg, title: String) -> some View {
        let s = leg.segment, on = model.recorder.spotlight == leg.id
        return Button {
            withAnimation(.snappy(duration: 0.25)) { model.recorder.spotlight = on ? nil : leg.id }
            // No use picking a run on a map that's covered.
            if !on { detent = Self.half }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(title).font(.headline.weight(.heavy))
                    Text(Show.time(s.start, .current)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    Spacer(minLength: 10)
                    if let name = leg.mainTrail?.name {
                        leg.sign.sign.font(.caption2).foregroundStyle(leg.sign.color)
                        Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 9) {
                    GridRow { cell(Show.height(s.vertical), "vertical", "arrow.down"); cell(Show.distance(s.distance), "distance", "arrow.right"); cell(Show.fine(s.topSpeed), "top speed", "flame.fill") }
                    GridRow { cell(Show.fine(leg.averageSpeed), "average", "gauge.with.dots.needle.50percent"); cell(Show.lap(s.duration), "total time", "stopwatch"); if let rate = Pulse.shared.readings.average(s.start, s.end) { cell(bpm(rate), "heart rate", "heart.fill") } else { Color.clear.frame(height: 1) } }
                }
            }
            .padding(14).background(on ? Color.riding.opacity(0.14) : .clear).contentShape(.rect)
        }
        .buttonStyle(CardButton()).foregroundStyle(Color.primary)
        .accessibilityElement(children: .combine).accessibilityAddTraits(on ? .isSelected : []).accessibilityHint("Shows this run on the map")
    }

    private func cell(_ value: String, _ name: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Amount(text: value, style: .headline)
            HStack(spacing: 4) { Image(systemName: symbol).imageScale(.small).fontWeight(.semibold); Text(name) }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What a recording needs, and whether it has it right now.
struct RecordingHelp: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                SheetHeader(title: "Recording Help", detail: nil, close: { dismiss() }) { Color.clear.frame(width: 46, height: 46) }
                // Looks again now and then, since a lost signal is exactly when nothing else happens.
                TimelineView(.periodic(from: .now, by: 2)) { _ in checks }
                VStack(alignment: .leading, spacing: 12) {
                    tip("iphone.gen3", "Keep the phone in an outer pocket, where it can see the sky.")
                    tip("lock.fill", "Lock the screen and ski. It goes on recording.")
                    tip("rectangle.stack.badge.minus", "Don’t swipe Corduroy away in the app switcher. iOS then leaves it closed until you open it again.")
                    tip("scissors", "If a run or lift comes out wrong, finish the day and fix it with Edit Timeline.")
                }
                .cardBox()
                Button("Look for a Signal Again", systemImage: "arrow.clockwise") { model.recorder.pause(); model.recorder.resume() }.buttonStyle(WideStyle()).disabled(model.recorder.phase != .recording)
            }
            .padding(16)
        }
        .scrollIndicators(.hidden).background(Color.page).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }

    private var checks: some View {
        let r = model.recorder, off = r.fresh?.horizontalAccuracy, ago = r.track.last.map { Int(max(0, Date.now.timeIntervalSince1970 - $0.time)) }
        let room = (try? URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? nil
        return VStack(spacing: 0) {
            check(r.allowed, "Location", r.allowed ? "Allowed" : "Turned off. Tap to open Settings.", fix: !r.allowed)
            Divider()
            check(r.isPrecise, "Precise Location", r.isPrecise ? "On" : "Off, so runs can’t be seen. Tap to open Settings.", fix: !r.isPrecise)
            Divider()
            check(r.phase == .paused ? nil : off.map { $0 <= 25 } ?? r.still, "GPS signal",
                  r.phase == .paused ? "Paused" : off.map { "Right to about \(Show.height(max(1, $0)))" } ?? (r.still ? "Fine, you’re standing still" : ago.map { "Nothing for \(Show.lap(Double($0)))" } ?? "Finding you"))
            Divider()
            if Pulse.shared.strap.chosen == nil, Health.shared.isOn, WristLink.shared.watch == .ready {
                check(WristLink.shared.isOn ? true : r.phase == .paused ? nil : false, "Apple Watch", WristLink.shared.isOn ? Pulse.shared.now.map { "\(bpm($0)) from your watch" } ?? "Connected, waiting for a heartbeat" : "Not answering. Wear it, unlocked, and keep it near this iPhone.")
                Divider()
            }
            if let strap = Pulse.shared.strap.chosen {
                check(Pulse.shared.now == nil ? r.phase == .paused ? nil : false : true, "Heart rate", Pulse.shared.now.map { "\(bpm($0)) from \(strap.name)" } ?? "Nothing from \(strap.name)")
                Divider()
            }
            check(!r.track.isEmpty, "Recorded so far", "\(r.track.count.formatted()) readings, all saved on this phone")
            if let room {
                Divider()
                check(room > 200_000_000, "Free space", ByteCountFormatter.string(fromByteCount: room, countStyle: .file))
            }
        }
        .cardBox(14)
    }

    private func check(_ good: Bool?, _ name: String, _ detail: String, fix: Bool = false) -> some View {
        Button { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } } label: {
            HStack(spacing: 12) {
                Image(systemName: good == nil ? "pause.circle.fill" : good! ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").font(.title3).foregroundStyle(good == nil ? Color.secondary : good! ? OpenState.open.color : OpenState.hold.color).frame(width: 28)
                VStack(alignment: .leading, spacing: 1) { Text(name).font(.headline); Text(detail).font(.subheadline).monospacedDigit().foregroundStyle(.secondary) }
                Spacer(minLength: 0)
                if fix { Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary) }
            }
            .padding(.vertical, 10).contentShape(.rect)
        }
        .buttonStyle(CardButton()).foregroundStyle(Color.primary).allowsHitTesting(fix).accessibilityElement(children: .combine)
    }

    private func tip(_ symbol: String, _ words: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol).font(.headline).foregroundStyle(Color.accentColor).frame(width: 28)
            Text(words).font(.subheadline).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SpotMessage: Identifiable { let id = UUID(); var words: String }

/// The phone's own page for sending something.
private struct SharePage: UIViewControllerRepresentable {
    let words: String
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [words], applicationActivities: nil) }
    func updateUIViewController(_ page: UIActivityViewController, context: Context) {}
}

/// What to say and who to call when someone is hurt.
struct PatrolSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    /// Patrols whose own site gives this number.
    static let known: [(place: Coordinate, name: String, number: String, note: String)] = [
        (Coordinate(46.2096, -74.5853), "Tremblant Ski Patrol", "+18196815911", "Answers while the lifts run. After that, call 911."),
    ]
    static func number(at place: Coordinate) -> String? { known.first { Geo.distance($0.place.latitude, $0.place.longitude, place.latitude, place.longitude) < 8000 }?.number }

    var body: some View {
        let here = model.recorder.track.last, middle = here.map { Coordinate($0.latitude, $0.longitude) } ?? model.mountain.resort?.place
        let patrol = middle.flatMap { m in Self.known.first { Geo.distance($0.place.latitude, $0.place.longitude, m.latitude, m.longitude) < 8000 } }
        VStack(spacing: 16) {
            SheetHeader(title: "Ski Patrol", detail: nil, close: { dismiss() }) { Color.clear.frame(width: 46, height: 46) }
            if let here {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Tell them where you are").font(.subheadline).foregroundStyle(.secondary)
                    if let trail = near(here) { Text("Near \(trail)").font(.title2.weight(.heavy)) }
                    Text("\(here.latitude.formatted(.number.precision(.fractionLength(5)))), \(here.longitude.formatted(.number.precision(.fractionLength(5))))").font(.title3.weight(.bold)).monospacedDigit().textSelection(.enabled)
                    Text("At \(Show.height(here.altitude)), right to about \(Show.height(max(1, here.horizontalAccuracy))), \(Show.time(here.time, .current))").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                }
                .cardBox()
            }
            if let patrol {
                call("Call \(patrol.name)", patrol.number, main: true)
                Text(patrol.note).font(.footnote).foregroundStyle(.secondary)
            } else { Text("We don’t have this resort’s patrol number. It’s on the trail map and the lift towers.").font(.subheadline).foregroundStyle(.secondary) }
            call("Call 911", "911", main: patrol == nil)
            Spacer(minLength: 0)
        }
        .padding(16).background(Color.page).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }

    private func call(_ name: String, _ number: String, main: Bool) -> some View {
        Button { if let url = URL(string: "tel:\(number)") { openURL(url) } } label: {
            Label(name, systemImage: "phone.fill").font(.title3.weight(.bold)).foregroundStyle(main ? Color(0xFFFFFF, 0x14090A) : .riding)
                .frame(maxWidth: .infinity, minHeight: 58).background(main ? AnyShapeStyle(Color.riding) : AnyShapeStyle(Color.riding.opacity(0.13)), in: .capsule).contentShape(.capsule)
        }
        .buttonStyle(Press())
    }

    private func near(_ p: TrackPoint) -> String? {
        guard let map = model.mountain.map else { return nil }
        var best: (Double, String)?
        for t in map.trails { if let name = t.name { for c in t.path {
            let d = Geo.distance(p.latitude, p.longitude, c.latitude, c.longitude)
            if d < best?.0 ?? 120 { best = (d, name) }
        } } }
        return best?.1
    }
}

/// The rest of what there is to do while recording. On its own, because a menu that's made again with every reading from the satellites doesn't notice taps.
private struct MoreMenu: View, Equatable {
    enum Choice { case help, heart, hide, resort, mark, send, peaks, paper, route, settings }

    let hasMap: Bool
    let resort: String?
    let hasPlace: Bool
    let pick: (Choice) -> Void

    nonisolated static func == (a: Self, b: Self) -> Bool { a.hasMap == b.hasMap && a.resort == b.resort && a.hasPlace == b.hasPlace }

    var body: some View {
        Menu {
            Button("Recording Help", systemImage: "questionmark.circle") { pick(.help) }
            Button("Heart Rate", systemImage: "heart") { pick(.heart) }
            Section {
                Button("Hide Recording", systemImage: "chevron.down") { pick(.hide) }
                if let resort { Button(resort, systemImage: "info.circle") { pick(.resort) } }
            }
            Section {
                Button("Mark My Spot", systemImage: "mappin") { pick(.mark) }.disabled(!hasPlace)
                Button("Send My Spot", systemImage: "square.and.arrow.up") { pick(.send) }.disabled(!hasPlace)
                Button("Paper Map", systemImage: "map") { pick(.paper) }.disabled(resort == nil)
            }
            Section {
                Button("Name the Peaks", systemImage: "camera.viewfinder") { pick(.peaks) }.disabled(!hasMap)
                Button("Draw a Route", systemImage: "point.topleft.down.to.point.bottomright.curvepath") { pick(.route) }.disabled(!hasMap)
                Button("Settings", systemImage: "gearshape") { pick(.settings) }
            }
        } label: { Image(systemName: "ellipsis").font(.title3.weight(.bold)) }
            .menuOrder(.fixed).buttonStyle(TileStyle()).frame(width: 56).accessibilityLabel("More")
    }
}
