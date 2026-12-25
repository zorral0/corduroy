import SkiCore
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// Files with places and routes in them.
    static let maps = [gpx, UTType(filenameExtension: "kml") ?? .xml, .xml, UTType(filenameExtension: "geojson") ?? .json, .json]
}

// MARK: Looks

extension SavedItem {
    /// Red, green, blue and black already mean something on a ski map, and purple is the line being drawn.
    static let inks: [(name: String, color: Color)] = [
        ("orange", Color(0xBF470A, 0xFF9250)), ("pink", Color(0xC2185B, 0xFF7FB0)), ("teal", Color(0x00798C, 0x3FD0E0)),
        ("gold", Color(0x8F6A00, 0xF2C230)), ("brown", Color(0x7A4A2B, 0xD9A57E)), ("gray", Color(0x55606C, 0xB6C0CB)),
    ]
    static let icons = ["mappin", "star.fill", "heart.fill", "flag.fill", "snowflake", "tree.fill", "fork.knife", "cup.and.saucer.fill", "camera.fill", "binoculars.fill", "person.2.fill", "car.fill", "house.fill", "exclamationmark.triangle.fill"]

    var ink: Color { Self.inks.first { $0.name == color }?.color ?? Self.inks[0].color }
    /// One from another app that this phone doesn't know falls back to the usual one.
    var icon: String { symbol.flatMap { UIImage(systemName: $0) == nil ? nil : $0 } ?? shape.symbol }
}

/// Changes something saved: its name, color, picture, collection and notes.
struct EditSaved: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var item: SavedItem

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SheetHeader(title: "Edit \(item.shape.name)", detail: nil, close: { dismiss() }) {
                    Button("Save", systemImage: "checkmark") {
                        if item.collection?.trimmingCharacters(in: .whitespaces).isEmpty == true { item.collection = nil }
                        if let i = model.saved.firstIndex(where: { $0.id == item.id }) { model.saved[i] = item }
                        dismiss()
                    }
                    .buttonStyle(RoundStyle()).disabled(item.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                VStack(spacing: 0) {
                    HStack { Text("Name"); TextField("Name", text: $item.name).multilineTextAlignment(.trailing) }.frame(minHeight: 52)
                    Divider()
                    HStack { Text("Collection"); TextField("None", text: Binding(get: { item.collection ?? "" }, set: { item.collection = $0 })).multilineTextAlignment(.trailing) }.frame(minHeight: 52)
                    Divider()
                    TextField("Notes", text: $item.notes, axis: .vertical).lineLimit(3...).padding(.vertical, 14)
                }
                .cardBox(14)
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 0) {
                        ForEach(SavedItem.inks, id: \.name) { ink in
                            let on = (item.color ?? "orange") == ink.name
                            Button { withAnimation(.snappy(duration: 0.2)) { item.color = ink.name } } label: {
                                Circle().fill(ink.color).frame(width: 32, height: 32)
                                    .padding(4).overlay { if on { Circle().strokeBorder(ink.color, lineWidth: 2.5) } }
                                    .frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect)
                            }
                            .buttonStyle(Press()).accessibilityLabel(ink.name.capitalized).accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                    Divider()
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 6) {
                        ForEach(SavedItem.icons, id: \.self) { name in
                            let on = item.icon == name
                            Button { withAnimation(.snappy(duration: 0.2)) { item.symbol = on ? nil : name } } label: {
                                Image(systemName: name).font(.system(size: 17, weight: .semibold)).foregroundStyle(on ? Color(0xFFFFFF, 0x0B1117) : .primary)
                                    .frame(maxWidth: .infinity, minHeight: 44).background(on ? item.ink : .well, in: .rect(cornerRadius: 12)).contentShape(.rect)
                            }
                            .buttonStyle(Press()).accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                }
                .cardBox(14)
            }
            .padding(16)
        }
        .sensoryFeedback(.selection, trigger: item.color).sensoryFeedback(.selection, trigger: item.symbol)
        .background(Color.page).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
}

/// Sends saved things out as a file. It's only written once a kind is picked.
struct ExportMenu: View {
    let items: [SavedItem]
    let name: String

    var body: some View {
        Menu("Export", systemImage: "square.and.arrow.up") {
            ShareLink("GPX, for Most Map Apps", item: MapDocument(name: name + ".gpx") { [items] in Data(MapFile.gpx(items).utf8) }, preview: SharePreview(name))
            ShareLink("GeoJSON, with Colors", item: MapDocument(name: name + ".geojson") { [items] in try MapFile.geoJSON(items) }, preview: SharePreview(name))
        }
    }

    private struct MapDocument: Transferable {
        let name: String
        let write: @Sendable () throws -> Data
        static var transferRepresentation: some TransferRepresentation {
            FileRepresentation(exportedContentType: .data) { d in
                let file = URL.temporaryDirectory.appending(path: d.name.replacing("/", with: "-"))
                try d.write().write(to: file)
                return SentTransferredFile(file)
            }
        }
    }
}

// MARK: Something saved, picked on the mountain

struct SavedPanel: View {
    @Environment(AppModel.self) private var model
    let item: SavedItem
    /// The part of a route that stays when it's cropped, from 0 to 1.
    @State private var kept: ClosedRange<Double>?

    var body: some View {
        let m = model.mountain, height = item.path.first.flatMap { m.ground?.height($0.latitude, $0.longitude) }
        VStack(alignment: .leading, spacing: 14) {
            if let kept { cropping(kept) } else {
                HStack(spacing: 10) {
                    Button("Close", systemImage: "xmark") { m.pick = nil }.buttonStyle(RoundStyle())
                    VStack(spacing: 3) {
                        HStack(spacing: 7) { Image(systemName: item.icon).foregroundStyle(item.ink).accessibilityHidden(true); Text(item.name) }.font(.title3.weight(.heavy)).lineLimit(2).multilineTextAlignment(.center)
                        Text([item.shape == .place ? height.map(Show.height) ?? "Place" : item.shape.name, item.collection].compactMap { $0 }.joined(separator: ", ")).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    Menu { menu } label: { Label("More", systemImage: "ellipsis") }.buttonStyle(RoundStyle())
                }
                if !item.notes.isEmpty { Text(item.notes).font(.subheadline) }
                if item.shape == .route, let g = m.ground {
                    RouteProfile(path: item.path, ground: g, terrain: m.shape, zone: m.zone, at: Binding(get: { m.probe }, set: { m.probe = $0 }))
                    Stops(path: item.path, mountain: m)
                }
                if item.shape == .place, let c = item.path.first {
                    Button("Way Here", systemImage: "arrow.triangle.turn.up.right.diamond.fill") { m.way(to: c, item.name, from: model.recorder.track.last.map { Coordinate($0.latitude, $0.longitude) }) }.buttonStyle(TileStyle())
                }
            }
        }
        .onAppear { if item.shape == .route { m.findTrails() } }
        .onDisappear { if m.drawing == nil { m.preview([]) } }
    }

    @ViewBuilder private var menu: some View {
        Button("Edit", systemImage: "pencil") { model.modal = .savedItem(item.id) }
        if item.shape != .place { Button("Change the \(item.shape == .route ? "Path" : "Outline")", systemImage: "point.topleft.down.to.point.bottomright.curvepath") { model.mountain.draw(item.shape, from: item) } }
        if item.shape == .route {
            Button("Crop", systemImage: "crop") { withAnimation(.snappy) { kept = 0...1 }; model.mountain.preview(item.path) }
            Button("Reverse", systemImage: "arrow.left.arrow.right") { change { $0.path.reverse() } }
        }
        Button("Duplicate", systemImage: "plus.square.on.square") {
            var copy = item
            (copy.id, copy.name) = (UUID(), item.name + " Copy")
            model.saved.append(copy)
            model.mountain.pick = .saved(copy.id)
        }
        Divider()
        ExportMenu(items: [item], name: item.name)
        Button("Hide from Map", systemImage: "eye.slash") { change { $0.isHidden = true }; model.mountain.pick = nil }
        Button("Delete", systemImage: "trash", role: .destructive) { model.mountain.pick = nil; model.saved.removeAll { $0.id == item.id } }
    }

    private func change(_ how: (inout SavedItem) -> Void) { if let i = model.saved.firstIndex(where: { $0.id == item.id }) { how(&model.saved[i]) } }

    @ViewBuilder private func cropping(_ kept: ClosedRange<Double>) -> some View {
        let m = model.mountain, long = item.length
        let part = SavedItem.part(of: item.path, from: kept.lowerBound * long, to: kept.upperBound * long)
        SheetHeader(title: "Crop", detail: nil, close: { withAnimation(.snappy) { self.kept = nil }; m.preview([]) }) {
            Button("Save", systemImage: "checkmark") {
                change { $0.path = part }
                withAnimation(.snappy) { self.kept = nil }
                m.preview([])
            }
            .buttonStyle(RoundStyle()).disabled(part.count < 2)
        }
        if let g = m.ground, let p = Profile(part, height: g.height) {
            StatStrip(stats: [
                Stat(value: Show.distance(p.length), name: "long", symbol: "arrow.right"),
                Stat(value: Show.height(p.drop), name: "down", symbol: "arrow.down"),
                Stat(value: Show.height(p.climb), name: "up", symbol: "arrow.up"),
            ])
        }
        if let g = m.ground, let p = Profile(item.path, height: g.height) {
            CropBar(steps: p.steps, kept: Binding(get: { kept }, set: { next in
                self.kept = next
                m.preview(SavedItem.part(of: item.path, from: next.lowerBound * long, to: next.upperBound * long))
            }))
        }
    }
}

/// A route's shape with an end to drag on each side.
private struct CropBar: View {
    let steps: [Profile.Step]
    @Binding var kept: ClosedRange<Double>
    @State private var from: ClosedRange<Double>?

    var body: some View {
        GeometryReader { box in
            let wide = box.size.width, low = steps.map(\.height).min() ?? 0, high = max(low + 1, steps.map(\.height).max() ?? 1), long = max(1, steps.last?.distance ?? 1)
            ZStack(alignment: .leading) {
                Path { p in
                    p.move(to: CGPoint(x: 0, y: box.size.height))
                    for s in steps { p.addLine(to: CGPoint(x: s.distance / long * wide, y: box.size.height - 6 - (s.height - low) / (high - low) * (box.size.height - 20))) }
                    p.addLine(to: CGPoint(x: wide, y: box.size.height))
                }
                .fill(Color.accentColor.opacity(0.35))
                Color.page.opacity(0.72).frame(width: kept.lowerBound * wide)
                Color.page.opacity(0.72).frame(width: (1 - kept.upperBound) * wide).offset(x: kept.upperBound * wide)
                RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2.5).frame(width: max(8, (kept.upperBound - kept.lowerBound) * wide)).offset(x: kept.lowerBound * wide)
                grip(true, wide)
                grip(false, wide)
            }
            .clipShape(.rect(cornerRadius: 8))
        }
        .frame(height: 96)
        .sensoryFeedback(.selection, trigger: from == nil)
    }

    private func grip(_ start: Bool, _ wide: CGFloat) -> some View {
        let at = start ? kept.lowerBound : kept.upperBound
        return Capsule().fill(Color.accentColor).frame(width: 6, height: 44)
            .frame(width: 44, height: 96).contentShape(.rect)
            .offset(x: at * wide - 22 + (start ? 5 : -5))
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in
                    let was = from ?? kept, step = g.translation.width / max(1, wide)
                    if from == nil { from = kept }
                    kept = start ? min(max(0, was.lowerBound + step), was.upperBound - 0.03)...was.upperBound : was.lowerBound...max(min(1, was.upperBound + step), was.lowerBound + 0.03)
                }
                .onEnded { _ in from = nil })
            .accessibilityElement().accessibilityLabel(start ? "Start" : "End").accessibilityValue("\(Int(at * 100)) percent")
            .accessibilityAdjustableAction { way in
                let step = way == .increment ? 0.05 : -0.05
                kept = start ? min(max(0, kept.lowerBound + step), kept.upperBound - 0.05)...kept.upperBound : kept.lowerBound...max(min(1, kept.upperBound + step), kept.lowerBound + 0.05)
            }
    }
}

/// The trails and lifts a route takes, in order.
struct Stops: View {
    let path: [Coordinate]
    let mountain: Mountain
    private struct Stop: Identifiable { var id: Int; var name: String; var difficulty: Difficulty?; var lift: Bool }

    var body: some View {
        let stops = stops
        if !stops.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 7) {
                    ForEach(stops) { s in
                        if s.id > 0 { Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.tertiary) }
                        HStack(spacing: 5) {
                            if s.lift { Image(systemName: "cablecar.fill").foregroundStyle(Color.lifting) } else { s.difficulty.sign.foregroundStyle(s.difficulty.color) }
                            Text(s.name).foregroundStyle(Color.primary)
                        }
                        .font(.footnote.weight(.semibold)).padding(.horizontal, 10).frame(height: 32).background(Color.card, in: .capsule)
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden).padding(.horizontal, -16)
        }
    }

    /// Pieces of one trail count once, and unnamed links between trails are left out.
    private var stops: [Stop] {
        guard let router = mountain.router, let map = mountain.map else { return [] }
        var out: [Stop] = []
        for s in router.stretches(of: path) {
            let next: Stop? = switch s {
            case .trail(let id): map.trails.first { $0.id == id }.flatMap { t in t.name.map { Stop(id: out.count, name: $0, difficulty: t.difficulty, lift: false) } }
            case .lift(let id): map.lifts.first { $0.id == id }.map { Stop(id: out.count, name: $0.name ?? "Lift", difficulty: nil, lift: true) }
            }
            if let next, out.last?.name != next.name { out.append(next) }
        }
        return out
    }
}

// MARK: Drawing

/// Drawing a place, route or area by tapping the mountain.
struct DraftPanel: View {
    @Environment(AppModel.self) private var model
    let shape: SavedItem.Shape
    @State private var name = ""
    /// The graphs are tall, so they stay away until asked for and leave the mountain free to tap.
    @State private var graphs = false

    var body: some View {
        @Bindable var m = model.mountain
        let needed = shape == .place ? 1 : shape == .route ? 2 : 3
        VStack(spacing: 14) {
            SheetHeader(title: m.changing == nil ? "New \(shape.name)" : "Change \(shape.name)", detail: nil, close: { m.stopDrawing() }) {
                Button("Save", systemImage: "checkmark") { save() }.buttonStyle(RoundStyle()).disabled(m.draft.points.count < needed)
            }
            if let i = m.held { point(i) }
            else if shape == .route, m.draft.points.count > 1, let g = m.ground {
                RouteProfile(path: m.draft.path, ground: g, terrain: m.shape, zone: m.zone, brief: !graphs, at: Binding(get: { m.probe }, set: { m.probe = $0 }))
                if graphs { Stops(path: m.draft.path, mountain: m) }
            } else { Text(hint).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            if shape == .route, m.held == nil { Pills(options: [(true, "Follow Trails"), (false, "Straight Lines")], selection: $m.follows) }
            HStack(spacing: 10) {
                if m.changing == nil { TextField("Name", text: $name).submitLabel(.done).padding(.horizontal, 14).frame(minHeight: 48).background(Color.card, in: .rect(cornerRadius: 14)) } else { Spacer() }
                if shape != .place { Button("Undo", systemImage: "arrow.uturn.backward") { m.undo() }.buttonStyle(RoundStyle()).disabled(!m.canUndo) }
                if shape == .route, m.held == nil, m.draft.points.count > 1 {
                    Button("Height, Slope and Sun", systemImage: graphs ? "chevron.down" : "chart.xyaxis.line") { withAnimation(.snappy(duration: 0.28)) { graphs.toggle() } }.buttonStyle(RoundStyle()).contentTransition(.symbolEffect(.replace))
                }
                if shape == .route {
                    Menu("Change the Line", systemImage: "ellipsis") {
                        Button("There and Back", systemImage: "arrow.uturn.down") { m.change { $0.returnTheSameWay() } }
                        Button("Close the Loop", systemImage: "arrow.triangle.capsulepath") { m.change { $0.close(by: m.finder) } }
                        Button("Reverse", systemImage: "arrow.left.arrow.right") { m.change { $0.reverse() } }
                        Divider()
                        Toggle("Keep Off Black Trails", systemImage: "diamond.fill", isOn: $m.avoidsBlack)
                    }
                    .buttonStyle(RoundStyle())
                }
            }
        }
        .animation(.snappy(duration: 0.28), value: m.held).animation(.snappy(duration: 0.28), value: m.draft.points.count > 1)
        .sensoryFeedback(.impact(weight: .light), trigger: m.draft).sensoryFeedback(.selection, trigger: m.held)
    }

    private var hint: String {
        let m = model.mountain
        if let to = m.bound { return m.draft.isEmpty ? "Tap where you’re starting from. The line leads to \(to.name)." : "Finding the way to \(to.name)." }
        return switch shape {
        case .place: m.draft.isEmpty ? "Tap the mountain to drop a pin." : "Tap somewhere else to move it."
        case .route: m.draft.isEmpty ? m.follows ? "Tap where the route starts, then along the way. The line keeps to trails and lifts." : "Tap along the way you want to go. Drag to turn the mountain." : "Now tap where it goes next."
        case .area: "Tap around the edge of the area."
        }
    }

    /// One point of the line: how far along it is, and what can be done with it.
    @ViewBuilder private func point(_ i: Int) -> some View {
        let m = model.mountain, c = m.draft.points.indices.contains(i) ? m.draft.points[i] : nil
        if m.moving { Text("Tap where this point should go.").font(.subheadline).foregroundStyle(.secondary).frame(minHeight: 44) }
        else if let c {
            StatStrip(stats: [
                shape == .route && i > 0 ? Stat(value: Show.distance(m.draft.distance(to: i)), name: "from the start", symbol: "arrow.right") : nil,
                m.ground?.height(c.latitude, c.longitude).map { Stat(value: Show.height($0), name: "height", symbol: "mountain.2.fill") },
                m.ground?.tilt(at: c).map { Stat(value: "\(Int($0.steep.rounded()))°", name: "slope", symbol: "angle") },
            ].compactMap { $0 })
        }
        HStack(spacing: 10) {
            Button("Move", systemImage: "arrow.up.and.down.and.arrow.left.and.right") { m.moving.toggle() }.buttonStyle(TileStyle(main: m.moving))
            if i < m.draft.points.count - 1 {
                Button("Add After", systemImage: "plus") { var new: Int?; m.change { new = $0.split(after: i) }; if let new { m.held = new; m.moving = true } }.buttonStyle(TileStyle())
            }
            Button("Remove", systemImage: "minus") { m.change { $0.remove(i, by: m.finder) }; m.held = nil }.buttonStyle(TileStyle())
        }
    }

    private func save() {
        let m = model.mountain, trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines), path = m.draft.path
        if let id = m.changing, let i = model.saved.firstIndex(where: { $0.id == id }) {
            model.saved[i].path = path
            m.stopDrawing()
            m.pick = .saved(id)
            return
        }
        let item = SavedItem(name: trimmed.isEmpty ? shape.name : trimmed, shape: shape, path: path, collection: m.resort?.name)
        model.saved.append(item)
        m.stopDrawing()
        m.pick = .saved(item.id)
    }
}

/// A route's height, how steep the line is, how steep the ground under it is, and when the sun gets there. Drag along it to see where that is.
struct RouteProfile: View {
    enum Shown: String, CaseIterable { case height = "Elevation", grade = "Grade", slope = "Slope", sun = "Sun" }
    let path: [Coordinate]
    let ground: Ground
    var terrain: Terrain?
    let zone: TimeZone
    /// Only the figures, without the graphs.
    var brief = false
    @Binding var at: Coordinate?
    @State private var shown = Shown.height
    @State private var touched: Double?
    /// Whether the sun is there: a row for every half hour, a column for every place along the way.
    @State private var lit: [[Bool?]] = []

    private static let hours = stride(from: 8.0, through: 16.5, by: 0.5).map { $0 }, columns = 48

    var body: some View {
        if let p = Profile(path, height: ground.height) {
            let tilts = p.steps.map { ground.tilt(at: place($0.distance))?.steep ?? 0 }
            let here = touched.map { d in p.steps.indices.min { abs(p.steps[$0].distance - d) < abs(p.steps[$1].distance - d) } ?? 0 }
            VStack(spacing: 12) {
                StatStrip(stats: [
                    Stat(value: Show.distance(p.length), name: "long", symbol: "arrow.right"),
                    Stat(value: Show.height(p.drop), name: "down", symbol: "arrow.down"),
                    p.climb >= 10 ? Stat(value: Show.height(p.climb), name: "up", symbol: "arrow.up") : nil,
                    Stat(value: "\(Int(tilts.max()?.rounded() ?? 0))°", name: "steepest", symbol: "angle"),
                    Stat(value: "\(Int((tilts.reduce(0, +) / Double(max(1, tilts.count))).rounded()))°", name: "average", symbol: "angle"),
                ].compactMap { $0 })
                if !brief { VStack(spacing: 8) {
                    HStack {
                        if shown == .sun { Text(sunny(p.length)).foregroundStyle(here == nil ? .secondary : .primary); Spacer() }
                        else if let here {
                            let s = p.steps[here]
                            Text("\(Show.height(s.height)), \(Show.distance(s.distance)) along")
                            Spacer()
                            Text("\(Int(tilts[here].rounded()))° slope").foregroundStyle(color(tilts[here]))
                        } else {
                            Text(shown == .height ? "Height along the way" : shown == .grade ? "How steep your line is" : "How steep the ground under it is").foregroundStyle(.secondary)
                            Spacer()
                        }
                    }
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    HStack(spacing: 8) {
                        if shown == .sun {
                            VStack(alignment: .trailing) { Text("8 AM"); Spacer(); Text("Noon"); Spacer(); Text("5 PM") }.font(.caption2.weight(.medium)).foregroundStyle(.secondary).fixedSize(horizontal: true, vertical: false)
                        }
                        GeometryReader { box in
                            Canvas { context, size in if shown == .sun { drawSun(context, size, p.length) } else { draw(context, size, p, tilts, here) } }
                                .contentShape(.rect)
                                .gesture(DragGesture(minimumDistance: 3).onChanged { g in
                                    let d = min(p.length, max(0, Double(g.location.x / max(1, box.size.width)) * p.length))
                                    touched = d
                                    at = place(d)
                                }.onEnded { _ in touched = nil; at = nil })
                        }
                    }
                    .frame(height: 96)
                } }
                if !brief { Picker("Shown", selection: $shown.animation(.smooth(duration: 0.3))) { ForEach(terrain == nil ? [.height, .grade, .slope] : Shown.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented) }
            }
            .sensoryFeedback(.selection, trigger: shown).sensoryFeedback(.selection, trigger: touched == nil)
            .task(id: SunKey(path: path, on: shown == .sun)) { if shown == .sun { await findSun(p.length) } }
        }
    }

    // MARK: Sun

    private struct SunKey: Hashable { var path: [Coordinate]; var on: Bool }

    private func findSun(_ long: Double) async {
        guard let terrain else { return }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let today = calendar.startOfDay(for: .now), times = Self.hours.map { today.addingTimeInterval($0 * 3600) }
        let places = (0..<Self.columns).map { place((Double($0) + 0.5) / Double(Self.columns) * long) }
        let found = await Task.detached(priority: .userInitiated) { terrain.sun(on: places, at: times) }.value
        if !Task.isCancelled { withAnimation(.smooth(duration: 0.3)) { lit = found } }
    }

    private func clock(_ hour: Double) -> String { LayerKey.clock(hour * 60) }

    /// The sunny hours of the place under the finger, or of the whole way.
    private func sunny(_ long: Double) -> String {
        guard !lit.isEmpty else { return "Working out the shade" }
        if let touched {
            let c = min(Self.columns - 1, Int(touched / max(1, long) * Double(Self.columns))), on = lit.indices.filter { lit[$0][c] == true }
            guard let a = on.first, let b = on.last else { return "No sun here today" }
            return "Sun here \(clock(Self.hours[a])) to \(clock(Self.hours[b] + 0.5))"
        }
        let shares = lit.map { row in Double(row.filter { $0 == true }.count) / Double(max(1, row.count)) }
        guard let best = shares.indices.max(by: { shares[$0] < shares[$1] }), shares[best] > 0 else { return "In the shade all day" }
        return "Sunniest around \(clock(Self.hours[best])), \(Int((shares[best] * 100).rounded()))% of the way"
    }

    private func drawSun(_ context: GraphicsContext, _ size: CGSize, _ long: Double) {
        let wide = size.width / CGFloat(Self.columns), tall = size.height / CGFloat(Self.hours.count)
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(0xA9B8C8, 0x34414F)))
        var sun = Path()
        for (r, row) in lit.enumerated() {
            for (c, on) in row.enumerated() where on == true { sun.addRect(CGRect(x: CGFloat(c) * wide, y: CGFloat(r) * tall, width: wide + 0.6, height: tall + 0.6)) }
        }
        context.fill(sun, with: .color(Color(0xEBA91C, 0xF2B632)))
        if let touched { context.fill(Path(CGRect(x: touched / max(1, long) * size.width - 1, y: 0, width: 2, height: size.height)), with: .color(.primary)) }
        // Now, across the whole way.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let hour = Date.now.timeIntervalSince(calendar.startOfDay(for: .now)) / 3600
        if hour > 8, hour < 17 { context.fill(Path(CGRect(x: 0, y: (hour - 8) / 9 * size.height - 0.75, width: size.width, height: 1.5)), with: .color(.riding)) }
    }

    // MARK: Height and steepness

    private func color(_ degrees: Double) -> Color {
        guard degrees >= 15, let c = Layer.steepness.terrain(LayerSettings(), zone: zone)?.color(for: Float(degrees)) else { return .secondary }
        return Color(red: Double(c.red) / 255, green: Double(c.green) / 255, blue: Double(c.blue) / 255)
    }

    private func place(_ distance: Double) -> Coordinate {
        var gone = 0.0
        for (a, b) in zip(path, path.dropFirst()) {
            let d = Geo.distance(a.latitude, a.longitude, b.latitude, b.longitude)
            if gone + d >= distance, d > 0 { let f = (distance - gone) / d; return Coordinate(a.latitude + (b.latitude - a.latitude) * f, a.longitude + (b.longitude - a.longitude) * f) }
            gone += d
        }
        return path.last!
    }

    private func draw(_ context: GraphicsContext, _ size: CGSize, _ p: Profile, _ tilts: [Double], _ here: Int?) {
        let values: [Double] = switch shown { case .height, .sun: p.steps.map(\.height); case .grade: p.steps.map { abs($0.grade) }; case .slope: tilts }
        let low = shown == .height ? values.min()! : 0, high = shown == .height ? max(low + 1, values.max()!) : max(30, values.max()!)
        func at(_ i: Int) -> CGPoint { CGPoint(x: p.steps[i].distance / max(1, p.length) * size.width, y: size.height - 2 - (values[i] - low) / (high - low) * (size.height - 8)) }
        if shown == .height {
            var under = Path()
            under.addLines([CGPoint(x: 0, y: size.height)] + values.indices.map(at) + [CGPoint(x: size.width, y: size.height)])
            context.fill(under, with: .color(.accentColor.opacity(0.22)))
        } else {
            // Under the line, each stretch has the color of the ground it crosses.
            for i in values.indices.dropLast() {
                var part = Path()
                part.addLines([at(i), at(i + 1), CGPoint(x: at(i + 1).x + 0.6, y: size.height), CGPoint(x: at(i).x, y: size.height)])
                context.fill(part, with: .color(color(shown == .slope ? tilts[i] : values[i]).opacity(0.55)))
            }
        }
        var line = Path()
        line.addLines(values.indices.map(at))
        context.stroke(line, with: .color(shown == .height ? .accentColor : .primary), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        if let here { context.fill(Path(CGRect(x: at(here).x - 1, y: 0, width: 2, height: size.height)), with: .color(.primary)) }
    }
}
