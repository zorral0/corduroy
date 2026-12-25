import SkiCore
import SwiftUI

/// The overlays, as offered on screen. SkiCore's `TerrainLayer` holds the maths behind each.
enum Layer: String, CaseIterable, Identifiable {
    case plain, steepness, resortGrades, releaseAngles, aspect, sunlight, firstSun, snowPreservation, windLoading, gulliesAndRidges, flatAreas, extremeTerrain

    var id: String { rawValue }

    var title: String {
        switch self {
        case .plain: "None"
        case .steepness: "Steepness"
        case .resortGrades: "Steepness by trail color"
        case .releaseAngles: "Avalanche start angles"
        case .aspect: "Which way slopes face"
        case .sunlight: "Sun and shade"
        case .firstSun: "First sun"
        case .snowPreservation: "Where snow stays cold"
        case .windLoading: "Wind-blown snow"
        case .gulliesAndRidges: "Gullies and ridges"
        case .flatAreas: "Flat spots"
        case .extremeTerrain: "Extreme terrain"
        }
    }

    var explanation: String {
        switch self {
        case .plain: "Just the trails and lifts."
        case .steepness: "How many degrees the ground tilts."
        case .resortGrades: "The same tilt, colored the way a trail sign would be. Resorts set their own signs, so they won’t always agree."
        case .releaseAngles: "Slopes steep enough for an avalanche to start."
        case .aspect: "North-facing snow stays soft longest. South-facing snow softens first."
        case .sunlight: "Where the sun reaches at a time you choose, with nearby peaks casting shadows."
        case .firstSun: "When the sun first arrives in the morning."
        case .snowPreservation: "How much sun each slope takes in on a clear day. Less sun keeps snow cold."
        case .windLoading: "Where wind tends to strip snow and where it tends to drop it."
        case .gulliesAndRidges: "Dips that collect snow, and the spines between them."
        case .flatAreas: "Places you may have to pole or unstrap."
        case .extremeTerrain: "Long steeps and cliff bands."
        }
    }

    var symbol: String {
        switch self {
        case .plain: "map"
        case .steepness: "angle"
        case .resortGrades: "diamond"
        case .releaseAngles: "exclamationmark.triangle"
        case .aspect: "safari"
        case .sunlight: "sun.max"
        case .firstSun: "sunrise"
        case .snowPreservation: "snowflake"
        case .windLoading: "wind"
        case .gulliesAndRidges: "water.waves"
        case .flatAreas: "minus"
        case .extremeTerrain: "mountain.2"
        }
    }

    /// These read the shape of the ground, not the snow on it, so people need telling.
    var needsWarning: Bool { [.releaseAngles, .windLoading, .extremeTerrain, .steepness].contains(self) }

    func terrain(_ s: LayerSettings, zone: TimeZone) -> TerrainLayer? {
        switch self {
        case .plain: nil
        case .steepness: .steepness
        case .resortGrades: .resortGrades
        case .releaseAngles: .releaseAngles
        case .aspect: .aspect
        case .sunlight: .sunlight(s.moment(zone))
        case .firstSun: .firstSun(s.moment(zone), zone)
        case .snowPreservation: .snowPreservation(s.moment(zone))
        case .windLoading: .windLoading(from: s.windFrom, speed: s.windSpeed)
        case .gulliesAndRidges: .gulliesAndRidges
        case .flatAreas: .flatAreas
        case .extremeTerrain: .extremeTerrain
        }
    }

    /// Sample values for the key. The colors come from the overlay itself, so the two can't disagree.
    var key: [(label: String, value: Float)] {
        switch self {
        case .plain: []
        case .steepness: [("15°", 20), ("25°", 27), ("30°", 35), ("40°", 50), ("60°+", 65)]
        case .resortGrades: [("Green", 10), ("Blue", 18), ("Black", 28), ("Double", 40)]
        case .releaseAngles: [("30–35°", 32), ("35–45°", 40), ("45–60°", 50)]
        case .aspect: [("N", 0), ("NE", 45), ("E", 90), ("SE", 135), ("S", 180), ("SW", 225), ("W", 270), ("NW", 315)]
        case .sunlight: [("Shade", -1), ("Low sun", 0.3), ("Full sun", 1)]
        case .firstSun: [("7 AM", 7), ("9 AM", 9), ("11 AM", 11), ("1 PM", 13), ("Later", 24)]
        case .snowPreservation: [("Coldest", 0), ("", 0.35), ("", 0.55), ("", 0.8), ("Softens first", 1)]
        case .windLoading: [("Stripped", -0.9), ("", -0.4), ("", 0.4), ("Loaded", 0.9)]
        case .gulliesAndRidges: [("Gullies", -0.8), ("Ridges", 0.8)]
        case .flatAreas: [("Flat", 0), ("3°", 3), ("5°", 5)]
        case .extremeTerrain: [("Steep", 0.5), ("Cliffs", 0.95)]
        }
    }
}

struct LayerSettings: Hashable {
    var strength = 0.7
    /// Midnight UTC of the day to look at, and minutes after midnight at the resort.
    var day = Date.now
    var minutes = 11.0 * 60
    /// Degrees the wind blows from, and meters per second.
    var windFrom = 270.0
    var windSpeed = 10.0

    func moment(_ zone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.startOfDay(for: day).addingTimeInterval(minutes * 60)
    }
}

/// How the mountain itself is painted.
enum Look: String, CaseIterable, Identifiable {
    case auto, day, night, photo
    var id: Self { self }
    var title: String { switch self { case .auto: "Match iPhone"; case .day: "Snow"; case .night: "Night"; case .photo: "Satellite" } }
    var explanation: String { switch self { case .auto: "Snow by day, dark when your phone goes dark"; case .day: "Bright, like a printed trail map"; case .night: "Dark, easy on the eyes before sunrise"; case .photo: "Photographed in summer. Needs a signal" } }
    func dark(_ scheme: ColorScheme) -> Bool { self == .auto || self == .photo ? scheme == .dark : self == .night }
}

/// Picks how the mountain looks and what's laid over it, each overlay shown as it looks on this very mountain.
struct LayersSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Bindable var mountain: Mountain
    @State private var overlays = true

    private var count: Int { (mountain.layer == .plain ? 0 : 1) + (mountain.showsTracks ? 1 : 0) + (mountain.showsStatus ? 1 : 0) }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 14) {
                SheetHeader(title: "Map Options", detail: nil, close: { dismiss() }) {
                    if count > 0 {
                        Button("Clear") { withAnimation(.snappy) { (mountain.layer, mountain.showsTracks, mountain.showsStatus) = (.plain, false, false) } }
                            .font(.headline).foregroundStyle(Color.primary).padding(.horizontal, 14).frame(minHeight: 46).background(Color.card, in: .capsule).buttonStyle(Press())
                    }
                }
                Pills(options: [(false, "Mountain"), (true, count > 0 ? "Overlays (\(count))" : "Overlays")], selection: $overlays)
            }
            .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 12)
            ScrollView {
                LazyVStack(spacing: 10) { if overlays { layers } else { looks } }.padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
        .background(Color.page)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .sensoryFeedback(.selection, trigger: mountain.layer).sensoryFeedback(.selection, trigger: overlays).sensoryFeedback(.selection, trigger: count)
    }

    @ViewBuilder private var looks: some View {
        ForEach(Look.allCases) { look in
            choice(mountain.look == look, look.title, look.explanation) { mountain.look = look } picture: {
                let night = look == .night
                if look == .photo {
                    ZStack {
                        if let photo = mountain.photo { Image(decorative: photo, scale: 1).resizable().scaledToFill() } else { LinearGradient(colors: [Color(0x2C4A34, 0x2C4A34), Color(0x5E6B4A, 0x5E6B4A)], startPoint: .top, endPoint: .bottom) }
                        if mountain.photographing { ProgressView().tint(.white) } else if mountain.photo == nil { Image(systemName: "globe.americas.fill").font(.title2).foregroundStyle(.white) }
                    }
                } else { ZStack {
                    if look == .auto { HStack(spacing: 0) { Color(0xF3F7FA, 0xF3F7FA); Color(0x1B242C, 0x1B242C) } } else { night ? Color(0x1B242C, 0x1B242C) : Color(0xF3F7FA, 0xF3F7FA) }
                    Image(systemName: look == .auto ? "circle.lefthalf.filled" : night ? "moon.stars.fill" : "sun.max.fill").font(.title2).foregroundStyle(look == .auto ? .gray : night ? Color.white : Color(0x145CB3, 0x145CB3))
                } }
            }
        }
        VStack(spacing: 0) { Toggle("Saved routes and places", isOn: $mountain.showsSaved).font(.headline).frame(minHeight: 56) }.padding(.horizontal, 14).background(Color.card, in: .rect(cornerRadius: 20))
    }

    @ViewBuilder private var layers: some View {
        if mountain.layer != .plain || mountain.showsTracks {
            HStack(spacing: 14) {
                Image(systemName: "eye").foregroundStyle(.secondary)
                Text("\(Int((mountain.settings.strength * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary).frame(width: 46, alignment: .leading)
                Slider(value: $mountain.settings.strength, in: 0.2...1) { Text("Strength") }
            }
            .padding(.horizontal, 6)
        }
        choice(mountain.showsStatus, "What’s open", "Trails and lifts by whether they’re running") { mountain.showsStatus.toggle() } picture: {
            ZStack { Color.well; HStack(spacing: 4) { Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, OpenState.open.color); Image(systemName: "xmark.circle.fill").foregroundStyle(.white, OpenState.closed.color) }.font(.title2) }
        }
        choice(mountain.showsTracks, "Your heatmap", "Everywhere you’ve skied, brighter the more often") { mountain.showsTracks.toggle() } picture: {
            LinearGradient(colors: [Color(0x3B1B6B, 0x3B1B6B), Color(0xC0326B, 0xC0326B), Color(0xF58A2A, 0xF58A2A), Color(0xFFF3B0, 0xFFF3B0)], startPoint: .bottomLeading, endPoint: .topTrailing)
        }
        ForEach(Layer.allCases.filter { $0 != .plain }) { layer in
            VStack(spacing: 0) {
                Button { mountain.layer = mountain.layer == layer ? .plain : layer } label: { LayerCard(layer: layer, mountain: mountain) }.buttonStyle(Press())
                    .accessibilityAddTraits(mountain.layer == layer ? .isSelected : [])
                if mountain.layer == layer { controls(layer).padding(.horizontal, 14).padding(.vertical, 12) }
            }
            .background(Color.card, in: .rect(cornerRadius: 20))
            .overlay { if mountain.layer == layer { RoundedRectangle(cornerRadius: 20).strokeBorder(Color.accentColor, lineWidth: 2.5) } }
            .animation(.smooth(duration: 0.3), value: mountain.layer)
        }
        Text("Worked out from the shape of the ground, © Mapterhorn. None of this is an avalanche forecast, and it can’t see today’s snow.")
            .font(.footnote).foregroundStyle(.secondary).padding(.top, 6)
    }

    private func choice(_ on: Bool, _ title: String, _ words: String, _ act: @escaping () -> Void, @ViewBuilder picture: () -> some View) -> some View {
        Button(action: act) {
            HStack(spacing: 14) {
                picture().frame(width: 84).frame(maxHeight: .infinity).clipped()
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(words).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
                .padding(.vertical, 12)
                Spacer(minLength: 8)
            }
            .frame(minHeight: 78).background(Color.card).clipShape(.rect(cornerRadius: 20))
            .overlay { if on { RoundedRectangle(cornerRadius: 20).strokeBorder(Color.accentColor, lineWidth: 2.5) } }
            .contentShape(.rect)
        }
        .buttonStyle(Press()).foregroundStyle(Color.primary).accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private func controls(_ layer: Layer) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            LayerScale(layer: layer, mountain: mountain)
            switch layer {
            case .sunlight:
                slider("Time", $mountain.settings.minutes, 6 * 60...18 * 60, step: 10, LayerKey.clock(mountain.settings.minutes))
                DatePicker("Date", selection: $mountain.settings.day, displayedComponents: .date)
            case .firstSun, .snowPreservation:
                DatePicker("Date", selection: $mountain.settings.day, displayedComponents: .date)
            case .windLoading:
                slider("Wind from", $mountain.settings.windFrom, 0...355, step: 5, LayerKey.compass(mountain.settings.windFrom))
                if let today = model.conditions.forecast?.value.summit.current(), let from = today.windFrom, let speed = today.wind, model.conditions.resort == mountain.resort {
                    Button("Use Today’s Forecast, \(LayerKey.compass(from)) at \(Show.speed(speed))") {
                        mountain.settings.windFrom = (from / 5).rounded() * 5
                        mountain.settings.windSpeed = min(30, max(3, speed.rounded()))
                    }
                }
                slider("Speed", $mountain.settings.windSpeed, 3...30, step: 1, Show.speed(mountain.settings.windSpeed))
            default: EmptyView()
            }
            if layer.needsWarning { Text("Shape of the ground only. Check the avalanche forecast before leaving marked trails.").font(.footnote).foregroundStyle(.secondary) }
        }
        .font(.subheadline)
    }

    private func slider(_ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double, _ shown: String) -> some View {
        HStack(spacing: 12) {
            Text(name).frame(width: 78, alignment: .leading)
            Slider(value: value, in: range, step: step) { Text(name) }.accessibilityValue(shown)
            Text(shown).monospacedDigit().foregroundStyle(.secondary).frame(width: 76, alignment: .trailing)
        }
    }
}

private struct LayerCard: View {
    let layer: Layer
    let mountain: Mountain
    @State private var picture: CGImage?

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Color.well
                if let picture { Image(decorative: picture, scale: 1).resizable().scaledToFill().transition(.opacity) } else { Image(systemName: layer.symbol).foregroundStyle(.secondary) }
            }
            .frame(width: 84).frame(maxHeight: .infinity).clipped()
            VStack(alignment: .leading, spacing: 3) {
                Text(layer.title).font(.headline)
                Text(layer.explanation).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 12)
            Spacer(minLength: 8)
        }
        .frame(minHeight: 84)
        .foregroundStyle(Color.primary)
        .clipShape(.rect(cornerRadius: 20))
        .contentShape(.rect)
        .task {
            let made = await mountain.preview(layer)
            withAnimation { picture = made }
        }
    }
}

/// The overlay's own colors in a row, with what each stands for.
struct LayerScale: View {
    let layer: Layer
    let mountain: Mountain
    var small = false

    var body: some View {
        let terrain = layer.terrain(mountain.settings, zone: mountain.zone)
        HStack(alignment: .top, spacing: 2) {
            ForEach(Array(layer.key.enumerated()), id: \.offset) { _, stop in
                VStack(spacing: 3) {
                    let c = terrain?.color(for: stop.value) ?? .clear
                    Rectangle().fill(Color(red: Double(c.red) / 255, green: Double(c.green) / 255, blue: Double(c.blue) / 255)).frame(height: small ? 5 : 10)
                    Text(stop.label).font(small ? .system(size: 10, weight: .semibold) : .caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .clipShape(.rect(cornerRadius: 3))
        .accessibilityElement(children: .combine)
    }
}

/// Floats on the map while an overlay is on: what its colors mean, or the time of day to look at.
struct LayerKey: View {
    @Bindable var mountain: Mountain

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Text(mountain.layer == .sunlight ? Self.clock(mountain.settings.minutes) : mountain.layer.title).font(.footnote.weight(.bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                if mountain.working { ProgressView().controlSize(.mini) }
                Spacer(minLength: 0)
                Button("Remove Overlay", systemImage: "xmark") { withAnimation(.snappy) { mountain.layer = .plain } }.labelStyle(.iconOnly).font(.caption.weight(.heavy)).foregroundStyle(.secondary).frame(width: 28, height: 24).contentShape(.rect)
            }
            if mountain.layer == .sunlight { Slider(value: $mountain.settings.minutes, in: 6 * 60...18 * 60, step: 10) { Text("Time") }.controlSize(.mini) }
            else { LayerScale(layer: mountain.layer, mountain: mountain, small: true) }
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 7).frame(width: 236).floating(in: .rect(cornerRadius: 20))
        .transition(.opacity.combined(with: .scale(scale: 0.94)))
    }

    static func clock(_ minutes: Double) -> String { Calendar.current.startOfDay(for: .now).addingTimeInterval(minutes * 60).formatted(date: .omitted, time: .shortened) }

    static func compass(_ degrees: Double) -> String {
        let names = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        return names[Int((degrees / 45).rounded()) % 8] + " \(Int(degrees))°"
    }
}

extension View {
    /// Buttons that float on the map.
    @ViewBuilder func floating(in shape: some Shape) -> some View {
        if #available(iOS 26, *) { glassEffect(.regular.interactive(), in: shape) } else { background(.regularMaterial, in: shape) }
    }
}
