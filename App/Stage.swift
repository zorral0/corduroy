import SkiCore
import SwiftUI

// One mountain stays behind everything. A sheet over it holds the logbook, the resort and the season, and whatever
// gets opened (a day, a run, a recording, a trail) slides up in a second sheet while the same camera flies to it.

/// What the second sheet holds.
enum Card { case day, record, draft, pick, resort }

/// Full pages that cover the rest until they're done with.
enum Modal: Identifiable {
    case resorts, search, layers, settings, add, patrol, runs, meet, status, help, health
    case library(SavedItem.Shape?)
    case savedItem(UUID)
    case trip(PlannedTrip)
    var id: String {
        switch self {
        case .trip(let t): "trip \(t.id)"
        case .savedItem(let id): "saved \(id)"
        default: "\(self)"
        }
    }
}

/// How much of the screen each sheet takes up right now, as it's dragged.
@MainActor @Observable final class Room {
    var home: CGFloat = 0
    var card: CGFloat = 0
    /// A page that leaves the map in use, such as today's runs.
    var page: CGFloat = 0
}

extension AppModel {
    var card: Card? {
        if open != nil { return .day }
        if mountain.drawing != nil { return .draft }
        if mountain.pick != nil, mountain.ground != nil { return .pick }
        if showsRecorder { return .record }
        return visiting != nil ? .resort : nil
    }
}

struct Stage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var width
    @State private var room = Room()
    @State private var up = false
    @State private var carded = false
    @State private var detent = Self.half
    @State private var compass = Compass()

    static let low = PresentationDetent.height(142)
    static let half = PresentationDetent.fraction(0.6)
    /// Out of sight under the second sheet.
    private static let tucked = PresentationDetent.height(40)

    var body: some View {
        if width == .regular {
            HStack(spacing: 0) {
                Group { if model.card == nil { HomeSheet() } else { CardSheet() } }
                    .frame(width: 400).background(Color.page.ignoresSafeArea()).modifier(Modals(on: true, room: room))
                Behind(room: room, compass: compass)
            }
        } else {
            Behind(room: room, compass: compass)
                .onAppear { up = true }
                .onChange(of: up) { if !up { up = true } }
                .sheet(isPresented: $up) {
                    HomeSheet()
                        .modifier(Measured { room.home = $0 })
                        .modifier(Riding(detents: model.card == nil ? [Self.low, Self.half, .large] : [Self.tucked],
                                         detent: Binding(get: { model.card == nil ? detent : Self.tucked }, set: { if model.card == nil { detent = $0 } })))
                        .sheet(isPresented: $carded) {
                            CardSheet()
                                .modifier(Measured { room.card = $0 })
                                .modifier(Modals(on: true, room: room))
                                .onDisappear { room.card = 0 }
                        }
                        .onChange(of: model.card != nil, initial: true) { carded = $1 }
                        .modifier(Modals(on: model.card == nil, room: room))
                        .sensoryFeedback(.impact(weight: .light, intensity: 0.7), trigger: detent)
                }
        }
    }
}

/// A sheet that lets the mountain behind it be used, and can't be swiped away.
struct Riding: ViewModifier {
    let detents: Set<PresentationDetent>
    @Binding var detent: PresentationDetent

    func body(content: Content) -> some View {
        content
            .presentationDetents(detents, selection: $detent)
            .presentationBackgroundInteraction(.enabled)
            .presentationDragIndicator(detents.count > 1 ? .visible : .hidden)
            .presentationBackground(Color.page)
            .presentationContentInteraction(.resizes)
            .interactiveDismissDisabled()
    }
}

/// Reports how much of the screen's height a sheet covers, all the way through a drag.
private struct Measured: ViewModifier {
    let report: (CGFloat) -> Void

    func body(content: Content) -> some View {
        content.background {
            Color.clear.ignoresSafeArea()
                // A sheet floats a little above the bottom, so its own height isn't enough.
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { report(max(0, UIScreen.main.bounds.height - $0)) }
        }
    }
}

/// Full pages go over whichever sheet is on top, since only that one can show them.
private struct Modals: ViewModifier {
    @Environment(AppModel.self) private var model
    let on: Bool
    let room: Room

    func body(content: Content) -> some View {
        content.sheet(item: Binding(get: { on ? model.modal : nil }, set: { if on { model.modal = $0 } })) { which in
            switch which {
            case .resorts: ResortsSheet()
            case .search: MountainSearch()
            case .layers: LayersSheet(mountain: model.mountain)
            case .library(let shape): LibraryList(shape: shape)
            case .savedItem(let id): if let item = model.saved.first(where: { $0.id == id }) { EditSaved(item: item) }
            case .settings: SettingsView()
            case .patrol: PatrolSheet()
            case .meet: MeetSheet()
            case .status: StatusSheet(mountain: model.mountain)
            case .runs: RunsSoFar().modifier(Measured { room.page = $0 }).onDisappear { room.page = 0; model.recorder.spotlight = nil }
            case .help: RecordingHelp()
            case .health: HealthPage()
            case .add: EditTrip(trip: PlannedTrip.starting(at: model.mountain.resort), isNew: true)
            case .trip(let trip): TripPage(id: trip.id)
            }
        }
        .fullScreenCover(isPresented: Binding(get: { on && model.year != nil }, set: { if on, !$0 { model.year = nil } })) { if let year = model.year { YearStory(season: year) } }
        .alert("Couldn’t Do That", isPresented: Binding(get: { on && model.problem != nil }, set: { if on, !$0 { model.problem = nil } })) {} message: { Text(model.problem ?? "") }
    }
}

// MARK: Home

struct HomeSheet: View {
    @Environment(AppModel.self) private var model
    /// Tabs already opened stay alive, so each one is where you left it.
    @State private var seen: Set<AppModel.Tab> = []

    var body: some View {
        ZStack(alignment: .bottom) {
            page(.days) { DaysView() }
            page(.ski) { GuideView() }
            page(.friends) { FriendsView() }
            Color.clear.overlay(alignment: .bottom) {
                LinearGradient(stops: [.init(color: .page.opacity(0), location: 0), .init(color: .page.opacity(0.96), location: 0.36), .init(color: .page, location: 0.55)], startPoint: .top, endPoint: .bottom).frame(height: 136)
            }
            .ignoresSafeArea().allowsHitTesting(false)
            BottomBar()
        }
        .contentMargins(.bottom, 84, for: .scrollContent)
        .onChange(of: model.tab, initial: true) { seen.insert(model.tab) }
    }

    @ViewBuilder private func page(_ tab: AppModel.Tab, @ViewBuilder _ content: () -> some View) -> some View {
        let on = model.tab == tab
        if on || seen.contains(tab) {
            content().opacity(on ? 1 : 0).allowsHitTesting(on).accessibilityHidden(!on)
        }
    }
}

/// The tabs in a floating capsule, with Record beside it on every one of them.
private struct BottomBar: View {
    @Environment(AppModel.self) private var model
    @Namespace private var space

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 0) {
                tab(.days, "Logbook", "book.closed.fill")
                tab(.ski, "Guide", "map.fill")
                tab(.friends, "Friends", "person.2.fill")
            }
            .padding(4)
            .floating(in: .capsule)
            RecordButton()
        }
        .padding(.horizontal, 16).padding(.bottom, 2)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .sensoryFeedback(.selection, trigger: model.tab)
    }

    private func tab(_ tab: AppModel.Tab, _ name: String, _ symbol: String) -> some View {
        let on = model.tab == tab
        return Button {
            if on, tab == .days { withAnimation { model.path = [] } }
            withAnimation(.snappy(duration: 0.28)) { model.tab = tab }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 19, weight: .semibold)).frame(height: 23)
                Text(name).font(.caption2.weight(.bold)).lineLimit(1)
            }
            .foregroundStyle(on ? Color.accentColor : .primary)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background { if on { Capsule().fill(Color.primary.opacity(0.1)).matchedGeometryEffect(id: "tab", in: space) } }
            .contentShape(.capsule)
        }
        .buttonStyle(Press())
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Starts a recording, or goes back to the one that's running.
private struct RecordButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var beat = false

    var body: some View {
        let phase = model.recorder.phase
        Button { model.record() } label: {
            ZStack {
                if phase == .recording, !still {
                    Circle().fill(Color.riding.opacity(0.35)).scaleEffect(beat ? 1.28 : 1).opacity(beat ? 0 : 1)
                        .animation(.easeOut(duration: 1.6).repeatForever(autoreverses: false), value: beat)
                        .onAppear { beat = true }.onDisappear { beat = false }
                }
                Circle().fill(phase == .idle ? Color.accentColor : .riding)
                switch phase {
                case .idle:
                    Circle().strokeBorder(.white, lineWidth: 3).frame(width: 28, height: 28)
                    Circle().fill(.white).frame(width: 12, height: 12)
                case .recording: Image(systemName: "figure.skiing.downhill").font(.system(size: 24, weight: .bold)).foregroundStyle(.white)
                case .paused: Image(systemName: "pause.fill").font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
                }
            }
            .frame(width: 62, height: 62)
            .contentShape(.circle)
        }
        .buttonStyle(Press())
        .sensoryFeedback(.impact(weight: .heavy), trigger: model.recorder.phase) { $0 == .idle && $1 == .recording }
        .accessibilityLabel(phase == .idle ? "Record" : phase == .paused ? "Recording, paused" : "Recording")
    }
}

/// Buttons give a little under the finger.
struct Press: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.94 : 1).opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

// MARK: The second sheet

struct CardSheet: View {
    @Environment(AppModel.self) private var model
    /// Kept while the sheet slides away, so it doesn't leave empty.
    @State private var last: Card?
    @Environment(\.dismiss) private var dismiss
    @State private var lastDay: OpenDay?
    @State private var lastPick: Mountain.Pick?
    @State private var lastShape: SavedItem.Shape?
    @State private var lastPlace: ResortPlace?

    var body: some View {
        Group {
            switch model.card ?? last {
            case .day: if let day = model.open ?? lastDay { DaySheet(open: day) }
            case .record: Fitted { RecordPanel() }
            case .draft: if let shape = model.mountain.drawing ?? lastShape { Fitted { DraftPanel(shape: shape) } }
            case .pick: if let pick = model.mountain.pick ?? lastPick { Fitted { PickPanel(pick: pick) } }
            case .resort: if let place = model.visiting ?? lastPlace { ResortPage(place: place).id(place) }
            case nil: Color.clear.modifier(Riding(detents: [.height(260)], detent: .constant(.height(260))))
            }
        }
        .onChange(of: model.card, initial: true) { if let card = model.card { last = card } }
        // Closed again before it was all the way up, a sheet can miss that it should go. This makes sure it does.
        .task(id: model.card == nil) {
            while model.card == nil {
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled, model.card == nil else { return }
                dismiss()
            }
        }
        .onChange(of: model.open?.day.id, initial: true) { if let day = model.open { lastDay = day } }
        .onChange(of: model.mountain.pick, initial: true) { if let pick = model.mountain.pick { lastPick = pick } }
        .onChange(of: model.visiting, initial: true) { if let place = model.visiting { lastPlace = place } }
        .onChange(of: model.mountain.drawing, initial: true) { if let shape = model.mountain.drawing { lastShape = shape } }
    }
}

/// A sheet exactly as tall as what's in it.
struct Fitted<Inside: View>: View {
    @ViewBuilder var inside: Inside
    @State private var tall: CGFloat = 260

    var body: some View {
        ScrollView {
            inside.padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 6)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
        }
        .scrollBounceBehavior(.basedOnSize).scrollIndicators(.hidden)
        .modifier(Riding(detents: [.height(tall)], detent: .constant(.height(tall))))
    }
}

// MARK: The mountain

/// Everything behind the sheets: the mountain itself, and the few controls that float just above them.
private struct Behind: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.horizontalSizeClass) private var width
    let room: Room
    let compass: Compass
    @State private var overhead = false
    @State private var following = false
    /// The side of the mountain today is happening on, so the map shows the day and not only you.
    @State private var area: [Coordinate] = []
    @State private var areaFor = 0
    @Environment(\.scenePhase) private var phase
    @State private var recenter = 0
    /// The map was moved by hand since the last thing was picked, so closing that shouldn't move it again.
    @State private var roamed = false
    @State private var searched = Date.distantPast
    @State private var lines: [MountainView.Line] = []

    var body: some View {
        @Bindable var model = model
        let m = model.mountain
        GeometryReader { box in
            let whole = box.size.height + box.safeAreaInsets.top + box.safeAreaInsets.bottom
            let covered = width == .regular ? 0 : max(room.home, room.card, room.page)
            ZStack(alignment: .bottom) {
                MountainSky()
                if let ground = m.ground {
                    MountainView(ground: ground, paint: paint, version: version, pins: pins, focus: open == nil ? m.focus : nil, gaze: m.gaze, draft: m.draft, held: m.held, onPoint: { m.grab($0) }, lines: open.map(drawn) ?? lines + picked,
                                 fit: open?.fit ?? [], frame: open == nil ? m.frame : [], area: open == nil && model.recorder.phase != .idle ? area : [], chase: open?.player?.chase, names: open?.names, inset: covered, keys: keys, hasCorner: model.card == .record && model.recorder.phase != .idle, overhead: overhead, compass: compass, recenter: recenter, draws: m.drawing != nil, moving: m.moving,
                                 onGrab: { (following, roamed) = (false, true); open?.player?.rides = false },
                                 onTap: { c, reach in if open == nil { m.tapped(c, saved: model.saved, reach: reach) } },
                                 onName: open == nil && m.drawing == nil ? { m.pick = m.pick == $0 ? nil : $0 } : nil)
                } else { empty.padding(24).padding(.bottom, covered) }
                if m.ground != nil {
                    controls.padding(.horizontal, 12).padding(.bottom, covered + 4)
                        // Nothing to steer once the sheet is all the way up.
                        .opacity(covered > whole * 0.72 ? 0 : 1).animation(.easeOut(duration: 0.18), value: covered > whole * 0.72)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).ignoresSafeArea()
            .overlay(alignment: .topLeading) {
                if model.card == .record, model.recorder.phase != .idle, width != .regular, room.page == 0 {
                    Button("Hide Recording", systemImage: "chevron.down") { model.showsRecorder = false }.labelStyle(.iconOnly).font(.headline).foregroundStyle(Color.primary)
                        .frame(width: 48, height: 48).floating(in: .circle).buttonStyle(Press()).padding(12)
                }
            }
            // Said on the map itself: a box from here would shut out the sheet that's always up.
            .overlay(alignment: .top) {
                if let words = m.notice {
                    Label(words, systemImage: "info.circle.fill").font(.subheadline.weight(.semibold)).padding(.horizontal, 16).padding(.vertical, 10).floating(in: .rect(cornerRadius: 20))
                        .padding(.horizontal, 68).padding(.top, 12).transition(.move(edge: .top).combined(with: .opacity)).onTapGesture { m.notice = nil }
                }
            }
            .animation(.smooth(duration: 0.35), value: m.notice)
        }
        .sensoryFeedback(.selection, trigger: m.pick) { $1 != nil }
        .onChange(of: m.pick == nil && m.drawing == nil) { _, clear in
            guard clear, !m.frame.isEmpty else { return }
            if following, let here { m.unframe(here) } else { m.unframe(); if !roamed { recenter += 1 } }
        }
        .task(id: model.days.isEmpty) { await model.openHome() }
        .task(id: OverlayKey(layer: m.terrainLayer, resort: m.ground == nil ? nil : m.resort)) { await m.refresh() }
        .task(id: TracksKey(on: m.showsTracks, days: model.days.count, resort: m.ground == nil ? nil : m.resort)) { await m.loadTracks(model.days, store: model.store) }
        .task(id: PhotoKey(on: m.look == .photo, resort: m.ground == nil ? nil : m.resort)) { await m.loadPhoto() }
        .task(id: m.notice) {
            guard let words = m.notice else { return }
            AccessibilityNotification.Announcement(words).post()
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { m.notice = nil }
        }
        .task(id: StatusKey(on: m.showsStatus, resort: m.ground == nil ? nil : m.resort)) { await m.loadStatus() }
        // With the phone locked nobody is looking, so the battery is saved for recording.
        .task(id: AlongKey(step: phase == .active ? model.recorder.track.count / 8 : -1, legs: model.recorder.legs.count, spot: model.recorder.spotlight)) { if phase == .active { await followAlong() } }
        .task(id: phase) { if phase == .active { await model.payHealth() } }
        .onChange(of: model.recorder.spotlight) { (following, roamed) = (false, false); m.unframe() }
        // Not tied to this view: closing the day halfway through shouldn't leave the mountain half fetched.
        .onChange(of: open?.day.id, initial: true) { if let open { Task { await open.load(model) } } }
        .onChange(of: model.recorder.phase) { was, now in if was == .idle, now == .recording { (following, roamed, area, areaFor) = (false, false, [], 0); m.unframe(); recenter += 1 } }
        .onChange(of: m.pick) { roamed = false }
        // A page left open behind a new sheet would pop up again on top of it.
        .onChange(of: model.card) { was, now in if was == nil, now != nil { model.modal = nil } }
        .onChange(of: phase) {
            if phase != .inactive { model.recorder.face(phase == .active) }
            guard phase == .active else { return }
            Task { await model.tidy(); await m.freshen() }
        }
    }

    private struct AlongKey: Hashable { var step, legs: Int; var spot: Int? }
    private struct OverlayKey: Hashable { var layer: TerrainLayer?; var resort: ResortPlace? }
    private struct StatusKey: Hashable { var on: Bool; var resort: ResortPlace? }
    private struct PhotoKey: Equatable { var on: Bool; var resort: ResortPlace? }
    private struct TracksKey: Hashable { var on: Bool; var days: Int; var resort: ResortPlace? }

    private var open: OpenDay? { model.open }

    // MARK: Controls

    private var controls: some View {
        let m = model.mountain
        return VStack(spacing: 8) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 8) { VStack(spacing: 0) {
                    CompassButton(compass: compass)
                    if let here, open == nil, !following, !roamed, model.mountain.ground?.holds(here) == true {
                        Button("Follow Me", systemImage: "location.fill") { following = true; roamed = false; model.mountain.unframe(here) }.labelStyle(.iconOnly).font(.title3).frame(width: 48, height: 48)
                    } else {
                        Button("Fit to Screen", systemImage: "viewfinder") { if here != nil { following = false }; roamed = false; model.mountain.unframe(); recenter += 1 }.labelStyle(.iconOnly).font(.title3).frame(width: 48, height: 48)
                    }
                }
                .foregroundStyle(Color.primary).floating(in: .capsule)
                    if model.card == nil, open == nil {
                        Button("Search", systemImage: "magnifyingglass") { model.modal = .search }.labelStyle(.iconOnly).font(.title3).frame(width: 48, height: 48).foregroundStyle(Color.primary).floating(in: .circle)
                    }
                }
                Spacer()
                VStack(spacing: 0) {
                    if open == nil {
                        Button("What’s Open", systemImage: m.showsStatus ? "checkmark.circle.fill" : "checkmark.circle") { switchStatus() }.labelStyle(.iconOnly).font(.title2).frame(width: 48, height: 48)
                            .foregroundStyle(m.showsStatus ? OpenState.open.color : .primary).contentTransition(.symbolEffect(.replace)).accessibilityAddTraits(m.showsStatus ? .isSelected : [])
                            .sensoryFeedback(.selection, trigger: m.showsStatus)
                    }
                    if let player = open?.player {
                        Button("Ride Along", systemImage: player.rides ? "video.fill" : "video") { player.rides.toggle() }.labelStyle(.iconOnly).font(.title3).frame(width: 48, height: 48)
                            .foregroundStyle(player.rides ? Color.accentColor : .primary).accessibilityAddTraits(player.rides ? .isSelected : [])
                    }
                    Button("Map Options", systemImage: "square.3.layers.3d") { model.modal = .layers }.labelStyle(.iconOnly).font(.title3).frame(width: 48, height: 48)
                    Button(overhead ? "3D" : "2D") { overhead.toggle() }.font(.headline).frame(width: 48, height: 48).contentTransition(.numericText())
                        .accessibilityLabel(overhead ? "Look from the side" : "Look from above")
                }
                .foregroundStyle(Color.primary).floating(in: .capsule)
            }
            .overlay(alignment: .bottom) { key }
            Text(model.mountain.look == .photo && model.mountain.photo != nil ? "Photo: Apple Maps. © OpenStreetMap, Mapterhorn" : "© OpenStreetMap, Mapterhorn, ESA").font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 8).padding(.top, -6)
        }
        .buttonStyle(Press()).dynamicTypeSize(...DynamicTypeSize.xLarge)
        .sensoryFeedback(.impact(weight: .light), trigger: overhead)
        .sensoryFeedback(.impact(weight: .light), trigger: recenter)
    }

    /// What the colors mean, while there are any to explain.
    @ViewBuilder private var key: some View {
        if let top = open?.fastest {
            HStack(spacing: 8) {
                Text("0")
                SpeedColor.gradient.frame(width: 84, height: 6).clipShape(.capsule)
                Text(Show.speed(top))
            }
            .font(.footnote.weight(.semibold)).monospacedDigit().padding(.horizontal, 14).frame(height: 34).floating(in: .capsule)
            .transition(.opacity).accessibilityElement().accessibilityLabel("Color shows speed, up to \(Show.speed(top))")
        } else if open == nil, room.page == 0 {
            VStack(spacing: 8) {
                if tellsStatus { StatusPill(mountain: model.mountain) { model.modal = .status } }
                if model.card == .record { HStack(spacing: 8) { SignalPill(recorder: model.recorder); HeartPill() } } else if model.mountain.layer != .plain { LayerKey(mountain: model.mountain) }
            }
        }
    }

    /// Turns on what's open. With nothing to show yet, the list to mark it comes up instead of a map that looks the same.
    private func switchStatus() {
        let m = model.mountain
        withAnimation(.snappy) { m.showsStatus.toggle() }
        guard m.showsStatus else { return }
        Task {
            await m.loadStatus()
            while m.coverage == .asking { try? await Task.sleep(for: .milliseconds(60)) }
            if m.showsStatus, m.status == nil, model.modal == nil { model.modal = .status }
        }
    }

    private var tellsStatus: Bool { open == nil && model.mountain.showsStatus && model.mountain.map != nil && model.mountain.drawing == nil }
    /// How many pills sit above the sheet.
    private var keys: Int { room.page > 0 ? 0 : open != nil ? (open?.fastest != nil ? 1 : 0) : (tellsStatus ? 1 : 0) + (model.card == .record ? (model.recorder.phase == .idle ? 0 : 1) : model.mountain.layer != .plain ? 1 : 0) }

    @ViewBuilder private var empty: some View {
        if model.mountain.loading {
            ProgressView("Building \(model.mountain.resort?.name ?? "the mountain")")
        } else if let problem = model.mountain.problem {
            ContentUnavailableView {
                Label("No Map", systemImage: "mountain.2")
            } description: { Text(problem) } actions: {
                Button("Try Again") { Task { await model.mountain.retry(library: model.library) } }.buttonStyle(.borderedProminent)
            }
        } else {
            ContentUnavailableView {
                Label("Pick a mountain", systemImage: "mountain.2")
            } description: { Text("See its trails and lifts in 3D. Once opened, it works without a signal.") } actions: {
                Button("Choose a Resort") { model.modal = .resorts }.buttonStyle(.borderedProminent)
            }
        }
    }

    // MARK: What's drawn

    private var here: Coordinate? {
        guard model.recorder.phase != .idle, let p = model.recorder.track.last else { return nil }
        return Coordinate(p.latitude, p.longitude)
    }

    private var pins: [MountainView.Pin] {
        if let open { return open.pins }
        let r = model.recorder
        return [here.map { .init(kind: r.current?.segment.kind == .lift ? .riding : .you, at: $0, facing: r.facing) }, model.mountain.probe.map { .init(kind: .you, at: $0, id: 1) }].compactMap { $0 }
    }

    /// The saved route that's open, on top of the trails it follows.
    private var picked: [MountainView.Line] {
        guard case .saved(let id) = model.mountain.pick, model.mountain.draft.isEmpty, let item = model.saved.first(where: { $0.id == id }), item.shape == .route, item.path.count > 1 else { return [] }
        return [.init(path: item.path, color: UIColor(item.ink), half: 13, cased: true)]
    }

    private func drawn(_ open: OpenDay) -> [MountainView.Line] {
        let red = UIColor(Color.riding), dark = UIColor(Color.lifting), now = open.focused
        // Lifts go first, so runs lie on top of them, and the one that matters last of all.
        let order = open.day.legs.filter { $0.segment.kind != .run } + open.day.runs.filter { $0.id != now?.id } + [now].compactMap { $0 }.filter { $0.segment.kind == .run }
        return order.compactMap { leg in
            guard let path = open.lines[leg.id], path.count > 1 else { return nil }
            let run = leg.segment.kind == .run
            guard let now else { return .init(path: path, color: run ? red : dark, half: run ? 10 : 5, cased: run) }
            if leg.id == now.id { return .init(path: path, color: run ? red : dark, half: run ? 11 : 7, cased: true, heat: run ? open.heat[leg.id] : nil) }
            let later = leg.segment.start > now.segment.start
            return .init(path: path, color: (run ? red : dark).withAlphaComponent(0.55), half: run ? 4 : 3, cased: false, dashed: later || !run)
        }
    }

    private var paint: MountainModel.Paint {
        let m = model.mountain
        return .init(map: m.map, tracks: open == nil ? m.tracks : [], saved: m.showsSaved && open == nil ? model.saved : [], overlay: m.overlay,
                     overlayStrength: m.settings.strength, picked: open == nil ? m.pickedPieces : [], states: open == nil ? m.states : nil, faint: open != nil, dark: m.look.dark(scheme), photo: m.look == .photo ? m.photo : nil)
    }

    private var version: Int {
        let m = model.mountain
        var h = Hasher()
        h.combine(open != nil); h.combine(m.look.dark(scheme)); h.combine(m.resort); h.combine(m.settings.strength); h.combine(m.overlay.map(ObjectIdentifier.init)); h.combine(m.look == .photo ? m.photo.map(ObjectIdentifier.init) : nil)
        if open == nil {
            h.combine(m.pickedPieces); h.combine(m.tracks.count); h.combine(m.showsSaved)
            h.combine(m.showsSaved ? model.saved : []); h.combine(m.states)
        }
        return h.finalize()
    }

    /// Keeps the camera on you while you ski, and draws the day so far.
    private func followAlong() async {
        let recorder = model.recorder, m = model.mountain
        guard recorder.phase != .idle, let p = recorder.track.last(where: { $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= 50 }) else { lines = []; return }
        let at = Coordinate(p.latitude, p.longitude)
        if open == nil, m.ground?.holds(at) != true, !m.loading, m.resort.map({ Geo.distance($0.place.latitude, $0.place.longitude, at.latitude, at.longitude) > 4000 }) ?? true, searched.timeIntervalSinceNow < -180 {
            searched = .now
            // At the hotel or in the car there's nothing to show, so what's on screen stays. It's left to finish by itself, since this is asked for again every few seconds.
            Task {
                guard let found = await model.library.map(near: at), found.trails.count > 2, open == nil else { return }
                await m.open(ResortPlace(name: found.name ?? recorder.resort?.name ?? "Where You Are", place: at, zone: TimeZone.current.identifier), library: model.library)
            }
        }
        if following, open == nil, m.pick == nil, m.drawing == nil, m.ground?.holds(at) == true, m.focus.map({ Geo.distance($0.latitude, $0.longitude, at.latitude, at.longitude) > 120 }) ?? true { m.unframe(at) }
        let track = recorder.track, legs = recorder.legs + [recorder.current].compactMap { c in recorder.legs.contains { $0.id == c?.id } ? nil : c }
        let red = UIColor(Color.riding), spot = recorder.spotlight
        if let leg = legs.first(where: { $0.id == spot }) {
            // Once for each run picked. This comes by every few seconds, and the map would never get there.
            if areaFor != -1 - leg.id {
                areaFor = -1 - leg.id
                area = Player.thin(track.filter { $0.time >= leg.segment.start && $0.time <= leg.segment.end && $0.horizontalAccuracy <= 50 })
                recenter += 1
            }
        } else if areaFor != legs.count || strayed(at) {
            areaFor = legs.count
            area = side(of: legs, track, at)
        }
        lines = await Task.detached {
            legs.filter { !$0.segment.inferred }.compactMap { leg in
                let run = leg.segment.kind == .run, picked = spot == leg.id
                let path = Geo.eased(Player.thin(track.filter { $0.time >= leg.segment.start && $0.time <= leg.segment.end && $0.horizontalAccuracy <= 50 }), reach: run ? 14 : 90)
                guard path.count > 1 else { return nil }
                if spot != nil, !picked { return .init(path: path, color: red.withAlphaComponent(0.4), half: run ? 5 : 4, cased: false, dashed: !run) }
                return .init(path: path, color: red, half: picked ? 13 : run ? 9 : 8, cased: true, dashed: !run)
            }
        }.value
    }

    /// You're somewhere the map isn't showing.
    private func strayed(_ c: Coordinate) -> Bool {
        guard let south = area.map(\.latitude).min(), let north = area.map(\.latitude).max(), let west = area.map(\.longitude).min(), let east = area.map(\.longitude).max() else { return false }
        let slack = 0.003
        return c.latitude < south - slack || c.latitude > north + slack || c.longitude < west - slack * 1.4 || c.longitude > east + slack * 1.4
    }

    /// The last two rides, all the way from bottom to top, and what was skied since. Nothing before the first ride, which means the whole mountain.
    private func side(of legs: [SkiDay.Leg], _ track: [TrackPoint], _ at: Coordinate) -> [Coordinate] {
        let rides = legs.indices.filter { legs[$0].segment.kind == .lift && !legs[$0].segment.inferred }
        guard let from = rides.suffix(2).first else { return [] }
        var out = [at]
        for leg in legs[from...] {
            if leg.segment.kind == .lift, let name = leg.lift, let whole = model.mountain.map?.lifts.filter({ $0.name == name }).flatMap(\.path) { out += whole }
            let s = leg.segment
            out += track.filter { $0.time >= s.start && $0.time <= s.end && $0.horizontalAccuracy <= 50 }.enumerated().filter { $0.offset % 12 == 0 }.map { Coordinate($0.element.latitude, $0.element.longitude) }
        }
        return out
    }
}

struct MountainSky: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    var body: some View { MountainView.sky(model.mountain.look.dark(scheme)) }
}

/// Turns with the map. Tap it to put north back on top.
private struct CompassButton: View {
    let compass: Compass

    var body: some View {
        Button { compass.faceNorth() } label: {
            VStack(spacing: 0) {
                Capsule().fill(Color.riding).frame(width: 3, height: 9)
                Text("N").font(.system(size: 13, weight: .heavy))
                Capsule().fill(Color.secondary).frame(width: 3, height: 9)
            }
            .rotationEffect(.degrees(-compass.heading))
            .frame(width: 48, height: 48).contentShape(.rect)
        }
        .accessibilityLabel("Face north").accessibilityValue("\(Int((compass.heading + 360).truncatingRemainder(dividingBy: 360)))°")
    }
}
