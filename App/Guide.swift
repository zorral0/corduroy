import Charts
import CoreLocation
import SkiCore
import SwiftUI
import UniformTypeIdentifiers

/// Favorite resorts with their snow, and everything you've saved.
struct GuideView: View {
    enum Order: String, CaseIterable { case mine = "My Order", name = "Name", snow = "Most Snow Coming", days = "Most Days Skied" }

    @Environment(AppModel.self) private var model
    @State private var library = false
    @AppStorage("guide order") private var order = Order.mine
    @AppStorage("guide tip gone") private var tipGone = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 14) {
                HStack {
                    Menu("Sort", systemImage: "arrow.up.arrow.down") {
                        Picker("Sort by", selection: $order) { ForEach(Order.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    }
                    .buttonStyle(RoundStyle()).opacity(library ? 0 : 1).disabled(library)
                    Text("Guide").font(.title.weight(.heavy)).frame(maxWidth: .infinity).accessibilityAddTraits(.isHeader)
                    if library { Menu("Add", systemImage: "plus") { DrawMenu() }.buttonStyle(RoundStyle()).disabled(model.mountain.map == nil) }
                    else { Button("Add a Resort", systemImage: "plus") { model.modal = .resorts }.buttonStyle(RoundStyle()) }
                }
                Pills(options: [(false, "Resorts"), (true, "Library")], selection: $library)
            }
            .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 12)
            ScrollView {
                Group { if library { LibraryHome() } else { resorts } }
                    .frame(maxWidth: 760).frame(maxWidth: .infinity).padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 20)
            }
            .scrollIndicators(.hidden)
            .refreshable { for place in model.favorites { await model.conditions(place).load(place, library: model.library) } }
        }
        .background(Color.page)
        .sensoryFeedback(.selection, trigger: library)
    }

    @ViewBuilder private var resorts: some View {
        VStack(spacing: 0) {
            if !tipGone {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Keep an eye on your mountains").font(.headline.weight(.bold))
                        Button("Add a Resort") { model.modal = .resorts }.font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(minHeight: 36)
                            .foregroundStyle(Color.accentColor).background(Color.accentColor.opacity(0.13), in: .capsule).buttonStyle(Press())
                    }
                    Spacer()
                    Button("Hide This", systemImage: "xmark") { withAnimation(.smooth) { tipGone = true } }.labelStyle(.iconOnly).font(.footnote.weight(.bold)).foregroundStyle(.secondary).frame(width: 44, height: 44)
                }
                .padding(.vertical, 14)
                Divider()
            }
            ForEach(sorted) { place in
                Button { model.visit(place) } label: { FavoriteRow(place: place) }
                    .buttonStyle(CardButton())
                    .contextMenu {
                        if order == .mine, let i = model.favorites.firstIndex(of: place), i > 0 { Button("Move to Top", systemImage: "arrow.up.to.line") { withAnimation { model.favorites.remove(at: i); model.favorites.insert(place, at: 0) } } }
                        Button("Remove from Guide", systemImage: "star.slash", role: .destructive) { withAnimation { model.favorites.removeAll { $0 == place } } }
                    }
                if place != sorted.last { Divider() }
            }
            if model.favorites.isEmpty {
                ContentUnavailableView("No Resorts Yet", systemImage: "mountain.2", description: Text("Add the mountains you ski, and their snow shows here.")).padding(.vertical, 30)
            }
        }
        .padding(.horizontal, 16).background(Color.card, in: .rect(cornerRadius: 22))
    }

    private var sorted: [ResortPlace] {
        func coming(_ p: ResortPlace) -> Double { model.conditions(p).forecast?.value.summit.upcoming(5).compactMap { $0.total?.expected }.reduce(0, +) ?? -1 }
        func days(_ p: ResortPlace) -> Int { model.days.filter { $0.resort == p.name }.count }
        return switch order {
        case .mine: model.favorites
        case .name: model.favorites.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .snow: model.favorites.sorted { coming($0) > coming($1) }
        case .days: model.favorites.sorted { days($0) > days($1) }
        }
    }
}

private struct FavoriteRow: View {
    @Environment(AppModel.self) private var model
    let place: ResortPlace

    var body: some View {
        let c = model.conditions(place)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(place.name).font(.headline.weight(.bold)).multilineTextAlignment(.leading)
                    HStack(spacing: 6) {
                        if let now = c.surfaces(top: true).first(where: { $0.day.end > .now })?.surface { Text(now.kind.title).font(.caption.weight(.bold)).padding(.horizontal, 8).padding(.vertical, 3).foregroundStyle(now.kind.tint).background(now.kind.tint.opacity(0.14), in: .capsule) }
                        if let region = c.region { Text(region).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
            }
            SnowWeek(conditions: c)
        }
        .padding(.vertical, 14).contentShape(.rect)
        .accessibilityElement(children: .combine).accessibilityHint("Opens the resort")
        .task(id: place) { await c.load(place, library: model.library) }
    }
}

extension AppModel {
    /// Days skied around a resort, whatever name they're kept under.
    func near(_ place: ResortPlace) async -> Set<UUID> {
        let days = days, store = store
        return await Task.detached {
            Set(days.filter { day in store.place(of: day).map { Geo.distance($0.latitude, $0.longitude, place.place.latitude, place.place.longitude) < 15_000 } == true }.map(\.id))
        }.value
    }

    /// Names of the trails already skied at a resort. Resorts reuse names, so only days skied near this one count.
    func skied(at place: ResortPlace) async -> Set<String> {
        let days = days, store = store
        return await Task.detached {
            let here = days.filter { day in
                day.resort == place.name || store.place(of: day).map { Geo.distance($0.latitude, $0.longitude, place.place.latitude, place.place.longitude) < 15_000 } == true
            }
            return Set(SeasonSummary(here).trails.map(\.name))
        }.value
    }
}

/// What's open right now, where that comes from, and a switch to color the map by it.
struct OpenCard: View {
    @Environment(AppModel.self) private var model
    @Bindable var mountain: Mountain

    var body: some View {
        let lines = Array((mountain.status?.trails ?? [:]).values)
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $mountain.showsStatus.animation(.smooth)) {
                HStack(spacing: 10) { Text("What’s Open").font(.headline.weight(.bold)); if mountain.coverage == .asking { ProgressView() } }
            }
            if let report = mountain.report {
                StatStrip(stats: [
                    Stat(value: "\(report.openLifts) of \(report.lifts.count)", name: "lifts open", symbol: "cablecar", tint: report.openLifts > 0 ? OpenState.open.color : OpenState.closed.color),
                    report.trails.map { t in Stat(value: "\(t.filter { $0.state == .open }.count) of \(t.count)", name: "trails open", symbol: "figure.skiing.downhill") },
                    report.checked.map { Stat(value: $0.formatted(.relative(presentation: .numeric, unitsStyle: .narrow)), name: "checked", symbol: "clock") },
                ].compactMap { $0 })
            } else if !lines.isEmpty {
                StatStrip(stats: [
                    Stat(value: "\(lines.filter { $0.state == .open }.count)", name: "marked open", symbol: "checkmark", tint: OpenState.open.color),
                    Stat(value: "\(lines.filter { $0.state == .closed }.count)", name: "marked closed", symbol: "xmark", tint: OpenState.closed.color),
                ])
            }
            Text(words).font(.subheadline).foregroundStyle(.secondary)
            if mountain.coverage != .asking { Button(mountain.report != nil ? "See the List" : lines.isEmpty ? "Mark What’s Open" : "Change Your Marks", systemImage: "checklist") { model.modal = .status }.buttonStyle(WideStyle()) }
        }
        .cardBox()
        .sensoryFeedback(.selection, trigger: mountain.showsStatus)
    }

    private var words: String {
        guard mountain.showsStatus else { return "Colors trails and lifts on the mountain by whether they’re running." }
        return switch mountain.coverage {
        case .none: mountain.reportPage == nil ? "Mark what’s open and it shows on the mountain until midnight." : "Fill it in from the resort’s report, or mark runs yourself. It lasts until midnight."
        case .unreachable: "The live report couldn’t be reached. Trails you marked yourself still show."
        case .live: "Trails the report doesn’t name are gray. Tap any trail to mark it yourself. \(mountain.report?.credit ?? "")"
        case .asking, .unasked: "Asking what’s open."
        }
    }
}

// MARK: How steep it is

extension Ground {
    /// How steeply the ground tilts at a place, in degrees, and which way it faces.
    func tilt(at c: Coordinate, reach: Double = 14) -> (steep: Double, facing: Double)? {
        let up = reach / Geo.metersPerDegree, side = reach / metersPerDegreeEast
        guard let n = height(c.latitude + up, c.longitude), let s = height(c.latitude - up, c.longitude),
              let e = height(c.latitude, c.longitude + side), let w = height(c.latitude, c.longitude - side) else { return nil }
        let dy = (n - s) / (2 * reach), dx = (e - w) / (2 * reach)
        return (atan(hypot(dx, dy)) * 180 / .pi, (atan2(-dx, -dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360))
    }
}

/// How steep the marked trails are: all of them together, then each sign by itself.
struct PitchCard: View {
    let map: ResortMap
    let ground: Ground

    private struct Slice: Identifiable, Sendable { var level: Int; var degrees: Double; var meters: Double; var id: Double { Double(level) * 1000 + degrees } }
    private struct Spread: Sendable { var low: Double; var middle: Double; var high: Double; var shape: [Double] }
    @State private var slices: [Slice] = []
    @State private var spreads: [Int: Spread] = [:]
    @State private var half: Double?
    @State private var done = false
    @State private var on = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Mountain Profile").font(.headline.weight(.bold))
                Text(half.map { "Half the marked trails here are gentler than \(Int($0.rounded()))°." } ?? (done ? "There’s not enough on the map to measure." : "Measuring the trails.")).font(.subheadline).foregroundStyle(.secondary)
            }
            if !slices.isEmpty {
                Chart(slices) { s in
                    AreaMark(x: .value("Degrees", s.degrees), y: .value("Trail", s.meters))
                        .foregroundStyle(by: .value("Level", Self.levels[s.level].name)).interpolationMethod(.catmullRom)
                }
                .chartForegroundStyleScale(domain: Self.levels.map(\.name), range: Self.levels.map(\.color))
                .chartXAxis { AxisMarks(values: [0, 10, 20, 30, 40]) { v in AxisGridLine(); AxisValueLabel { if let d = v.as(Int.self) { Text("\(d)°") } } } }
                .chartYAxis(.hidden).chartXScale(domain: 0...42).chartLegend(.hidden)
                .frame(height: 150)
                .scaleEffect(y: on ? 1 : 0.02, anchor: .bottom).animation(.smooth(duration: 0.9), value: on).onAppear { on = true }
                .accessibilityHidden(true)
                Divider()
                Text("Steepness by Sign").font(.headline.weight(.bold))
                VStack(spacing: 4) {
                    ForEach(Self.levels.indices, id: \.self) { i in if let s = spreads[i] { row(i, s) } }
                }
            } else if !done { ProgressView().frame(maxWidth: .infinity, minHeight: 150) }
        }
        .cardBox()
        .task(id: map.name) { await measure() }
    }

    /// Fat where most of the trail is, with a dot at the middle.
    private func row(_ i: Int, _ s: Spread) -> some View {
        let l = Self.levels[i]
        return HStack(spacing: 12) {
            l.difficulty.sign.font(.caption).foregroundStyle(l.color).frame(width: 26)
            Canvas { context, size in
                let mid = size.height / 2, tall = mid - 3
                func x(_ d: Double) -> CGFloat { size.width * d / 42 }
                var p = Path()
                p.move(to: CGPoint(x: 0, y: mid))
                for (n, v) in s.shape.enumerated() { p.addLine(to: CGPoint(x: x(Double(n)), y: mid - tall * v)) }
                for (n, v) in s.shape.enumerated().reversed() { p.addLine(to: CGPoint(x: x(Double(n)), y: mid + tall * v)) }
                p.closeSubpath()
                context.fill(p, with: .color(l.color.opacity(0.22)))
                context.fill(Path(ellipseIn: CGRect(x: x(s.middle) - 5.5, y: mid - 5.5, width: 11, height: 11)), with: .color(l.color))
            }
            .frame(height: 40)
            Text("\(Int(s.middle.rounded()))°").font(.headline).monospacedDigit().frame(width: 40, alignment: .trailing)
        }
        .accessibilityElement().accessibilityLabel("\(l.name) trails are mostly \(Int(s.low.rounded())) to \(Int(s.high.rounded())) degrees, typically \(Int(s.middle.rounded()))")
    }

    private static let levels: [(name: String, difficulty: Difficulty?, color: Color)] = [
        ("Easy", .easy, Optional(Difficulty.easy).color), ("Intermediate", .intermediate, Optional(Difficulty.intermediate).color),
        ("Advanced", .advanced, Color(0x6A727C, 0x9AA3AE)), ("Expert", .expert, Color(0x16161A, 0xF2F2F5)),
    ]

    private func measure() async {
        let trails = map.trails.filter { !$0.isArea && $0.difficulty != nil }, ground = ground
        let (made, apart, middle) = await Task.detached { () -> ([Slice], [Int: Spread], Double?) in
            var found: [[Double]] = [[], [], [], []]
            for t in trails {
                let level = switch t.difficulty! { case .novice, .easy: 0; case .intermediate: 1; case .advanced: 2; case .expert, .freeride: 3 }
                for (a, b) in zip(t.path, t.path.dropFirst()) {
                    let long = Geo.distance(a.latitude, a.longitude, b.latitude, b.longitude), parts = max(1, Int(long / 20))
                    for i in 0..<parts {
                        let f = (Double(i) + 0.5) / Double(parts)
                        if let tilt = ground.tilt(at: Coordinate(a.latitude + (b.latitude - a.latitude) * f, a.longitude + (b.longitude - a.longitude) * f)) { found[level].append(tilt.steep) }
                    }
                }
            }
            let all = found.flatMap { $0 }.sorted()
            guard all.count > 60 else { return ([], [:], nil) }
            var apart: [Int: Spread] = [:]
            for (i, list) in found.enumerated() where list.count > 20 {
                let s = list.sorted()
                let shape = (0...42).map { d in s.reduce(0.0) { $0 + exp(-pow(($1 - Double(d)) / 2, 2)) } }, most = shape.max() ?? 1
                apart[i] = Spread(low: s[s.count / 10], middle: s[s.count / 2], high: s[s.count * 9 / 10], shape: shape.map { $0 / most })
            }
            let slices = found.enumerated().flatMap { level, list in
                stride(from: 0.0, through: 42, by: 2).map { d in Slice(level: level, degrees: d, meters: Double(list.filter { abs($0 - d) < 1.6 }.count)) }
            }
            return (slices, apart, all[all.count / 2])
        }.value
        guard !Task.isCancelled else { return }
        (slices, spreads, half, done) = (made, apart, middle, true)
    }
}

// MARK: Library

private struct DrawMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("Draw a Route", systemImage: "point.topleft.down.to.point.bottomright.curvepath") { start(.route) }
        Button("Drop a Pin", systemImage: "mappin") { start(.place) }
        Button("Outline an Area", systemImage: "skew") { start(.area) }
    }

    private func start(_ shape: SavedItem.Shape) { model.draw(shape) }
}

extension AppModel {
    func draw(_ shape: SavedItem.Shape) {
        modal = nil
        mountain.draw(shape)
    }
}

extension SavedItem.Shape {
    var name: String { self == .route ? "Route" : self == .place ? "Place" : "Area" }
    var symbol: String { self == .place ? "mappin" : self == .route ? "point.topleft.down.to.point.bottomright.curvepath" : "skew" }
}

/// Everything saved, by kind.
private struct LibraryHome: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 0) {
                row("Routes", .route, .route)
                Divider().padding(.leading, 60)
                row("Places", .place, .place)
                Divider().padding(.leading, 60)
                row("Areas", .area, .area)
                Divider().padding(.leading, 60)
                row("Collections", nil, nil)
            }
            .padding(.horizontal, 14).background(Color.card, in: .rect(cornerRadius: 22))
            Text("Routes, places and areas come in as GPX, KML or GeoJSON files and go out as GPX or GeoJSON, so they work with other map apps.").font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 6)
        }
    }

    private func row(_ name: String, _ shape: SavedItem.Shape?, _ symbol: SavedItem.Shape?) -> some View {
        let count = shape.map { s in model.saved.filter { $0.shape == s }.count } ?? Set(model.saved.compactMap(\.collection)).count
        return Button { model.modal = .library(shape) } label: {
            HStack(spacing: 14) {
                Image(systemName: symbol?.symbol ?? "folder.fill").font(.headline).foregroundStyle(Color.accentColor).frame(width: 40, height: 40).background(Color.accentColor.opacity(0.13), in: .rect(cornerRadius: 11))
                Text(name).font(.headline)
                Spacer()
                if count > 0 { Text("\(count)").monospacedDigit().foregroundStyle(.secondary) }
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .frame(minHeight: 64).contentShape(.rect)
        }
        .buttonStyle(CardButton())
    }
}

/// One kind of saved thing, or all of them gathered by collection.
struct LibraryList: View {
    enum Order: String, CaseIterable { case name = "Name", newest = "Newest", length = "Length" }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let shape: SavedItem.Shape?
    @State private var order = Order.newest
    @State private var importing = false
    @State private var problem: String?

    private var items: [SavedItem] {
        let mine = Array(model.saved.filter { shape == nil ? $0.collection != nil : $0.shape == shape }.reversed())
        return switch order {
        case .newest: mine
        case .name: mine.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .length: mine.sorted { $0.length > $1.length }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: shape.map { $0.name + "s" } ?? "Collections", detail: nil, close: { dismiss() }) {
                Menu("More", systemImage: "ellipsis") {
                    Picker("Sort", systemImage: "arrow.up.arrow.down", selection: $order) { ForEach(Order.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.menu)
                    Divider()
                    if let shape { Button("New \(shape.name)", systemImage: shape.symbol) { model.draw(shape) } }
                    Button("Import a File", systemImage: "square.and.arrow.down") { importing = true }
                    if !items.isEmpty { ExportMenu(items: items, name: "Corduroy \(shape.map { $0.name.lowercased() + "s" } ?? "library")") }
                }
                .buttonStyle(RoundStyle())
            }
            .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 10)
            List {
                if shape == nil {
                    ForEach(Set(items.compactMap(\.collection)).sorted(), id: \.self) { name in Section(name) { ForEach(items.filter { $0.collection == name }) { row($0) } } }
                } else { ForEach(items) { row($0) } }
            }
            .scrollContentBackground(.hidden)
            .overlay {
                if items.isEmpty {
                    ContentUnavailableView {
                        Label("No \(shape.map { $0.name + "s" } ?? "Collections")", systemImage: shape?.symbol ?? "folder")
                    } description: {
                        Text(shape == .route ? "Draw one, import one, or save a run as a route from its replay." : shape == .place ? "Drop a pin, import some, or save a spot from a replay." : shape == .area ? "Outline part of the mountain, such as your favorite glade." : "Give saved things a collection to keep them together.")
                    } actions: { if let shape { Button("New \(shape.name)") { model.draw(shape) }.buttonStyle(.borderedProminent) } }
                }
            }
        }
        .background(Color.page).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .fileImporter(isPresented: $importing, allowedContentTypes: UTType.maps) { result in
            if case .success(let file) = result { bring(file) }
        }
        .alert("Couldn’t Import", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {} message: { Text(problem ?? "") }
    }

    private func row(_ i: SavedItem) -> some View {
        HStack(spacing: 12) {
            Image(systemName: i.icon).foregroundStyle(i.ink).frame(width: 26).accessibilityHidden(true)
            Button {
                guard let c = i.path.first else { return }
                Task {
                    await model.mountain.show(ResortPlace(name: i.collection ?? i.name, place: c, zone: nil), library: model.library)
                    model.mountain.look(at: .saved(i.id), path: i.path)
                }
                dismiss()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(i.name).font(.headline).foregroundStyle(Color.primary)
                    Text([i.shape == .route ? Show.distance(i.length) : nil, shape == nil ? i.shape.name : i.collection].compactMap { $0 }.joined(separator: ", ")).font(.subheadline).foregroundStyle(Color.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain)
            Button(i.isHidden ? "Show on Map" : "Hide from Map", systemImage: i.isHidden ? "eye.slash" : "eye") { change(i.id) { $0.isHidden.toggle() } }
                .labelStyle(.iconOnly).buttonStyle(.borderless).frame(width: 44, height: 44)
        }
        .listRowBackground(Color.card)
        .swipeActions { Button("Delete", systemImage: "trash", role: .destructive) { model.saved.removeAll { $0.id == i.id } } }
    }

    private func change(_ id: UUID, _ how: (inout SavedItem) -> Void) { if let i = model.saved.firstIndex(where: { $0.id == id }) { how(&model.saved[i]) } }

    private func bring(_ file: URL) {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        do {
            let read = try MapFile.read(Data(contentsOf: file))
            model.saved += read.items
            if read.items.isEmpty { problem = "That file is a recording, not places. Import it from the logbook instead." }
        } catch { problem = "“\(file.lastPathComponent)” has no places or routes that could be read." }
    }
}

// MARK: Search

/// Everything on the mountain by name, by what's open, or by what's closest.
struct MountainSearch: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var levels: Set<Difficulty> = []
    @State private var openOnly = false
    @State private var groomed = false
    @State private var gladed = false
    @State private var kind: Spot.Kind?
    /// Where you are, when it's known and on this mountain.
    @State private var here: Coordinate?

    private struct Entry: Identifiable { var id: String; var name: String; var number: String?; var pick: Mountain.Pick; var place: Coordinate; var difficulty: Difficulty?; var symbol: String?; var state: OpenState?; var gladed = false; var groomed = false; var away: Double? }

    var body: some View {
        let groups = entries, map = model.mountain.map
        VStack(spacing: 12) {
            SheetHeader(title: "Explore \(model.mountain.resort?.name ?? "the Mountain")", detail: nil, close: { dismiss() }) { Color.clear.frame(width: 46, height: 46) }.padding(.horizontal, 16)
            SearchField(prompt: "Trails, lifts, food", text: $search).padding(.horizontal, 16)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    chip(openOnly) { openOnly.toggle(); kind = nil } label: { Text("Open") }
                    if map?.trails.contains(where: { $0.groomed == true }) == true { chip(groomed) { groomed.toggle(); kind = nil } label: { Text("Groomed") } }
                    if map?.trails.contains(where: \.gladed) == true { chip(gladed) { gladed.toggle(); kind = nil } label: { Text("Glades") } }
                    Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 1, height: 20).padding(.horizontal, 2)
                    Menu {
                        ForEach([Difficulty.easy, .intermediate, .advanced, .expert], id: \.self) { d in
                            Toggle(isOn: Binding(get: { levels.contains(d) }, set: { if $0 { levels.insert(d) } else { levels.remove(d) }; kind = nil })) { Text(Optional(d).label) }
                        }
                        if !levels.isEmpty { Divider(); Button("All Difficulties") { levels = [] } }
                    } label: {
                        HStack(spacing: 6) {
                            if levels.isEmpty { Text("Difficulty") } else { ForEach([Difficulty.easy, .intermediate, .advanced, .expert].filter(levels.contains), id: \.self) { Optional($0).sign.font(.caption) } }
                            Image(systemName: "chevron.down").font(.caption.weight(.bold))
                        }
                        .modifier(Chip(on: !levels.isEmpty))
                    }
                    .menuActionDismissBehavior(.disabled).buttonStyle(Press()).accessibilityLabel("Difficulty")
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if search.isEmpty, levels.isEmpty, !openOnly, !groomed, !gladed { nearby }
                    ForEach(groups, id: \.name) { group in
                        Text(group.name).font(.headline.weight(.heavy)).padding(.top, 8).padding(.leading, 4)
                        LazyVStack(spacing: 0) {
                            ForEach(group.entries) { e in
                                Button {
                                    model.mountain.look(at: e.pick, path: [e.place])
                                    dismiss()
                                } label: { row(e) }.buttonStyle(CardButton())
                                if e.id != group.entries.last?.id { Divider().padding(.leading, 40) }
                            }
                        }
                        .padding(.horizontal, 14).background(Color.card, in: .rect(cornerRadius: 22))
                    }
                    if groups.isEmpty {
                        if openOnly, model.mountain.report == nil {
                            ContentUnavailableView("Nothing Marked Open", systemImage: "checkmark.circle", description: Text("Fill in what’s open first. It shows here until midnight.")).padding(.top, 20)
                            Button("Mark What’s Open", systemImage: "checklist") { model.modal = .status }.buttonStyle(WideStyle())
                        } else { ContentUnavailableView.search(text: search).padding(.top, 30) }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
            .scrollIndicators(.hidden).scrollDismissesKeyboard(.immediately)
        }
        .padding(.top, 18)
        .background(Color.page).presentationDetents([.medium, .large]).presentationDragIndicator(.visible).presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .sensoryFeedback(.selection, trigger: [levels.hashValue, openOnly.hashValue, groomed.hashValue, gladed.hashValue, kind.hashValue])
        .task { await locate() }
    }

    /// Food, toilets and patrol, closest first once we know where you are.
    @ViewBuilder private var nearby: some View {
        let kinds = [Spot.Kind.food, .toilets, .patrol].filter { k in model.mountain.map?.spots.contains { $0.kind == k } == true }
        if !kinds.isEmpty {
            Text(here == nil ? "Find" : "Find Nearby").font(.headline.weight(.heavy)).padding(.top, 4).padding(.leading, 4)
            HStack(spacing: 10) {
                ForEach(kinds, id: \.self) { k in
                    let on = kind == k
                    Button { withAnimation(.snappy) { kind = on ? nil : k } } label: {
                        HStack(spacing: 8) {
                            Image(systemName: k.symbol).font(.subheadline.weight(.bold)).foregroundStyle(.white).frame(width: 28, height: 28).background(k == .patrol ? Color(0xC8202F, 0xC8202F) : Color(0x2E343B, 0x4A535D), in: .rect(cornerRadius: 7))
                            Text(k == .food ? "Food" : k == .toilets ? "Toilets" : "Medical").font(.subheadline.weight(.semibold)).foregroundStyle(on ? Color(0xFFFFFF, 0x0B1117) : .accentColor).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity, minHeight: 48).background(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.card), in: .rect(cornerRadius: 16)).contentShape(.rect)
                    }
                    .buttonStyle(Press()).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }

    private struct Chip: ViewModifier {
        let on: Bool
        func body(content: Content) -> some View {
            content.font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(minHeight: 38)
                .foregroundStyle(on ? Color(0xFFFFFF, 0x0B1117) : .accentColor).background(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.accentColor.opacity(0.13)), in: .capsule).contentShape(.capsule)
        }
    }

    private func chip(_ on: Bool, _ act: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button { withAnimation(.snappy(duration: 0.25), act) } label: { label().modifier(Chip(on: on)) }.buttonStyle(Press()).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func row(_ e: Entry) -> some View {
        HStack(spacing: 12) {
            Group {
                if let symbol = e.symbol { Image(systemName: symbol).foregroundStyle(.secondary) }
                else { e.difficulty.sign.foregroundStyle(e.difficulty.color).accessibilityLabel(e.difficulty.label) }
            }
            .font(.footnote).frame(width: 28)
            .overlay(alignment: .bottomTrailing) {
                if let state = e.state, state != .unknown { Image(systemName: state.symbol + ".circle.fill").font(.system(size: 13, weight: .bold)).foregroundStyle(.white, state.color).offset(x: 5, y: 6).accessibilityLabel(state.words) }
            }
            HStack(spacing: 6) {
                if let n = e.number { Text(n).monospacedDigit().foregroundStyle(.secondary) }
                Text(e.name).fontWeight(.medium).multilineTextAlignment(.leading)
            }
            if e.gladed { Image(systemName: "tree.fill").font(.footnote).foregroundStyle(.secondary).accessibilityLabel("Glades") }
            if e.groomed { Image(systemName: "water.waves").font(.footnote).foregroundStyle(.secondary).accessibilityLabel("Groomed") }
            Spacer(minLength: 4)
            if let away = e.away { Text(Show.height(away)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary) }
            Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .frame(minHeight: 50).contentShape(.rect)
    }

    /// Only asks the phone when it's already allowed. Nobody gets a permission question for searching.
    private func locate() async {
        func close(_ c: Coordinate) -> Coordinate? { model.mountain.resort.flatMap { Geo.distance($0.place.latitude, $0.place.longitude, c.latitude, c.longitude) < 12_000 ? c : nil } }
        if let p = model.recorder.track.last { here = close(Coordinate(p.latitude, p.longitude)); return }
        here = await Whereabouts.now().flatMap(close)
    }

    private var entries: [(name: String, entries: [Entry])] {
        guard let map = model.mountain.map else { return [] }
        let status = model.mountain.status, narrowed = !levels.isEmpty || groomed || openOnly || gladed
        func fits(_ s: String) -> Bool { search.isEmpty || s.localizedStandardContains(search) }
        func away(_ path: [Coordinate]) -> Double? { here.flatMap { h in path.map { Geo.distance($0.latitude, $0.longitude, h.latitude, h.longitude) }.min() } }
        let trails = kind != nil ? [] : Dictionary(grouping: map.trails.filter { $0.name != nil }, by: { $0.name! }).filter { name, pieces in fits(name) || pieces.contains { p in p.otherName.map(fits) ?? false || p.number == search } }.compactMap { name, pieces -> Entry? in
            let longest = pieces.max { $0.path.count < $1.path.count }!, hard = pieces.lazy.compactMap(\.difficulty).first, state = status?.trails[name]?.state
            if !levels.isEmpty, !levels.contains(where: { hard == $0 || ($0 == .easy && hard == .novice) || ($0 == .expert && hard == .freeride) }) { return nil }
            if groomed, !pieces.contains(where: { $0.groomed == true }) { return nil }
            if gladed, !pieces.contains(where: \.gladed) { return nil }
            if openOnly, state != .open { return nil }
            return Entry(id: "t" + name, name: name, number: pieces.lazy.compactMap(\.number).first, pick: .trail(name), place: longest.path[longest.path.count / 2], difficulty: hard, state: state, gladed: pieces.contains { $0.gladed }, groomed: pieces.contains { $0.groomed == true })
        }
        let lifts = kind != nil || !levels.isEmpty || groomed || gladed ? [] : map.lifts.compactMap { l in l.name.map { Entry(id: "l\(l.id)", name: $0, pick: .lift(l.id), place: l.path[l.path.count / 2], symbol: "cablecar.fill", state: status?.lifts[$0]?.state) } }
            .filter { fits($0.name) && (!openOnly || $0.state == .open) }
        let spots = narrowed ? [] : map.spots.filter { ($0.kind != .parking || !$0.name.isEmpty) && (kind == nil || $0.kind == kind) }.map { s in
            Entry(id: "s\(s.id)", name: s.name.isEmpty ? s.kind.label : s.name, pick: .spot(s.id), place: s.place, symbol: s.kind.symbol, away: away([s.place]))
        }.filter { fits($0.name) }
        func sorted(_ e: [Entry]) -> [Entry] { e.sorted { a, b in
            if let x = a.away, let y = b.away { return x < y }
            // Numbered trails go in the order of the trail map, like the signs on the hill.
            switch (a.number, b.number) {
            case (let x?, let y?) where x != y: return x.localizedStandardCompare(y) == .orderedAscending
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        } }
        let all = [("Trails", sorted(trails)), ("Lifts", sorted(lifts)), ("Places", sorted(spots))]
        return all.filter { !$0.1.isEmpty }
    }
}

/// Where the phone is, for things that are nicer to use when they know.
enum Whereabouts {
    /// Only asks when that's already allowed. Nobody gets a permission question for looking around.
    static func now(within seconds: TimeInterval = 10) async -> Coordinate? {
        guard [.authorizedAlways, .authorizedWhenInUse].contains(CLLocationManager().authorizationStatus) else { return nil }
        let limit = Date.now.addingTimeInterval(seconds)
        do {
            for try await update in CLLocationUpdate.liveUpdates() {
                if let c = update.location, c.horizontalAccuracy >= 0, c.horizontalAccuracy < 100 { return Coordinate(c.coordinate.latitude, c.coordinate.longitude) }
                if .now > limit { return nil }
            }
        } catch {}
        return nil
    }
}
