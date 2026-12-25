@preconcurrency import AVFoundation
import CoreLocation
import CoreMotion
import SkiCore
import SwiftUI

/// Hold the phone up to see what the peaks, lifts and trails in front of you are called.
///
/// The phone's motion sensors and compass decide where names go, not the picture. ARKit would follow the picture,
/// but plain snow gives it nothing to hold on to, and here only the direction matters.
struct PeakFinder: View {
    let map: ResortMap
    let ground: Ground
    /// Where the person is, if the app already knows. Until then this screen finds out for itself.
    var here: Coordinate?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var senses = Senses()
    @State private var camera = Camera()
    @State private var sights: [Sight] = []
    @State private var skyline: Skyline?
    /// Where `sights` was worked out from.
    @State private var stand: Coordinate?
    /// Degrees added by dragging, to put a compass error straight.
    @State private var nudge = 0.0
    @State private var dragged = 0.0
    @State private var zoom = 1.0
    @State private var pinched = 1.0
    @State private var picked: Sight.ID?
    @State private var brightness: CGFloat?
    /// The whole screen, and how much of its top the clock and camera take.
    @State private var screen = Screen()
    @AppStorage("finder peaks") private var showsPeaks = true
    @AppStorage("finder lifts") private var showsLifts = true
    @AppStorage("finder trails") private var showsTrails = true

    var body: some View {
        let focal = camera.focal(in: screen.size) * scale, aim = senses.aim?.turned(by: nudge + dragged)
        let names = aim.map { placed($0, focal) } ?? []
        ZStack {
            picture(names, aim, focal).ignoresSafeArea()
            VStack {
                top(aim)
                Spacer()
                bottom.padding(16)
            }
        }
        .onGeometryChange(for: Screen.self) { box in
            let edge = box.safeAreaInsets
            return Screen(size: CGSize(width: box.size.width + edge.leading + edge.trailing, height: box.size.height + edge.top + edge.bottom), top: edge.top)
        } action: { screen = $0 }
        // Everything here sits on white plates, day or night.
        .environment(\.colorScheme, .light)
        .statusBarHidden()
        .task {
            senses.start()
            await camera.start()
        }
        .task(id: position.map { Spot(place: $0) }) { await look() }
        .onAppear { brighten(true) }
        .onDisappear { senses.stop(); camera.stop(); brighten(false) }
        // Leaving for another app shouldn't leave the screen glaring.
        .onChange(of: scene) { brighten(scene == .active) }
    }

    /// The camera or the drawn mountain, with the names over it. Drag to line it up, pinch to look closer, tap a name for more.
    private func picture(_ names: [Placed], _ aim: Aim?, _ focal: Double) -> some View {
        ZStack {
            if camera.state == .on { CameraPicture(camera: camera) } else { Color(red: 0.86, green: 0.91, blue: 0.945) }
            if let aim, let skyline {
                Canvas { context, size in
                    if camera.state != .on { mountains(context, size, skyline, aim, focal) }
                    else if aligning { outline(context, size, skyline, aim, focal) }
                }
            }
            Canvas { context, _ in
                // Every stem goes under every plate, so none crosses out a name.
                names.forEach { stem($0, context) }
                names.forEach { plate($0, context) }
            }
            .accessibilityChildren { ForEach(names, id: \.sight.id) { n in Text("\(n.sight.name), \(n.sight.detail)") } }
        }
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 8)
            .onChanged { dragged = -atan($0.translation.width / focal) * 180 / .pi }
            .onEnded { _ in nudge += dragged; dragged = 0 })
        .simultaneousGesture(MagnifyGesture()
            .onChanged { pinched = $0.magnification; camera.zoom(to: scale) }
            .onEnded { _ in zoom = scale; pinched = 1 })
        .simultaneousGesture(SpatialTapGesture().onEnded { tap in
            let hit = names.first { $0.frame.insetBy(dx: -4, dy: -6).contains(tap.location) }?.sight.id
            picked = hit == picked ? nil : hit
        })
    }

    private var scale: Double { min(6, max(1, zoom * pinched)) }
    private var position: Coordinate? { senses.place ?? here }
    /// While the compass is unsure or being put straight, the drawn ridge gives you something to line up.
    private var aligning: Bool { dragged != 0 || senses.isUnsure }

    /// A position rounded to about 25 m, so names aren't worked out again for every step.
    private struct Spot: Hashable {
        var latitude, longitude: Int
        init(place: Coordinate) { latitude = Int((place.latitude * 4000).rounded()); longitude = Int((place.longitude * 3000).rounded()) }
    }

    private struct Screen: Equatable { var size = CGSize.zero; var top: CGFloat = 0 }

    // MARK: What there is to see

    fileprivate struct Sight: Identifiable, Sendable {
        enum Kind: Hashable, Sendable { case peak, lift, trail(Difficulty?) }
        var id: Int
        var name: String
        var kind: Kind
        /// Meters above sea level.
        var height: Double
        var line: Sightline
        /// Meters above where you stand.
        var above: Double
        var size: CGSize

        var detail: String { "\(Show.height(height)) high, \(PeakFinder.away(line.distance))" }
    }

    /// Works out every name from where you stand, away from the main thread.
    private func look() async {
        guard let eye = position, let under = ground.height(eye.latitude, eye.longitude) else {
            (sights, skyline, stand) = ([], nil, nil)
            return
        }
        let map = map, ground = ground, altitude = Sightline.eye(ground: under, reported: senses.altitude)
        let found = await Task.detached { () -> ([Sight], Skyline) in
            var all: [Sight] = []
            func add(_ name: String, _ kind: Sight.Kind, _ height: Double, _ line: Sightline) {
                guard line.distance > 40, line.distance < 25_000 else { return }
                all.append(Sight(id: all.count, name: name, kind: kind, height: height, line: line, above: height - altitude, size: .zero))
            }
            for s in map.spots where s.kind == .peak && !s.name.isEmpty {
                guard let h = s.height ?? ground.height(s.place.latitude, s.place.longitude) else { continue }
                let line = Sightline(from: eye, altitude: altitude, to: s.place, height: h + 8, ground: ground.height)
                if !line.isHidden { add(s.name, .peak, h, line) }
            }
            for l in map.lifts {
                // The top station is what people look for. Failing that, any part of the line.
                guard let name = l.name, l.path.count > 1 else { continue }
                let ends = [l.path[0], l.path[l.path.count - 1]].compactMap { c in ground.height(c.latitude, c.longitude).map { (c, $0) } }
                if let top = ends.max(by: { $0.1 < $1.1 }) {
                    let line = Sightline(from: eye, altitude: altitude, to: top.0, height: top.1 + 10, ground: ground.height)
                    if !line.isHidden { add(name, .lift, top.1, line); continue }
                }
                if let part = Sightline.best(of: l.path, above: 10, from: eye, altitude: altitude, ground: ground.height) { add(name, .lift, part.height, part.line) }
            }
            for (name, pieces) in Dictionary(grouping: map.trails.filter { $0.name != nil }, by: { $0.name! }) {
                let seen = pieces.compactMap { Sightline.best(of: $0.path, from: eye, altitude: altitude, ground: ground.height) }
                if let near = seen.min(by: { $0.line.distance < $1.line.distance }) {
                    add(name, .trail(pieces.lazy.compactMap(\.difficulty).first), near.height, near.line)
                }
            }
            return (all, Skyline(from: eye, altitude: altitude, reaches: [150, 350, 700, 1200, 2000, 3200, 5000, 12_000], ground: ground.height))
        }.value
        guard !Task.isCancelled else { return }
        sights = found.0.map { s in var s = s; s.size = Self.measure(s); return s }
        (skyline, stand) = (found.1, eye)
    }

    fileprivate static func away(_ meters: Double) -> String {
        meters < 950 ? "\(Show.height((meters / 10).rounded() * 10)) away" : "\(Show.distance(meters)) away"
    }

    // MARK: Names on the screen

    private struct Placed { var sight: Sight; var anchor: CGPoint; var frame: CGRect }

    private func placed(_ aim: Aim, _ focal: Double) -> [Placed] {
        let size = screen.size
        guard size.width > 0 else { return [] }
        let area = CGRect(x: 12, y: screen.top + 60, width: size.width - 24, height: size.height - screen.top - 60)
        var anchors: [Int: (Sight, CGPoint)] = [:]
        var names: [NameLayout.Name] = []
        for s in sights {
            let rank: Double
            switch s.kind {
            case .peak: guard showsPeaks else { continue }; rank = 0
            case .lift: guard showsLifts else { continue }; rank = 1
            case .trail: guard showsTrails else { continue }; rank = 2
            }
            guard let p = aim.point(bearing: s.line.bearing, angle: s.line.angle, focal: focal) else { continue }
            let at = CGPoint(x: size.width / 2 + p.x, y: size.height / 2 + p.y)
            // Only what's really in view gets a name, so none points off the edge.
            guard at.x > 4, at.x < size.width - 4, at.y > area.minY, at.y < size.height else { continue }
            anchors[s.id] = (s, at)
            names.append(.init(id: s.id, anchor: at, size: s.size, rank: s.id == picked ? -1 : rank + min(0.9, s.line.distance / 25_000)))
        }
        return NameLayout.place(names, in: area, most: 10).compactMap { id, frame in anchors[id].map { Placed(sight: $0.0, anchor: $0.1, frame: frame) } }
    }

    private static func font(_ s: Sight) -> UIFont {
        let big = s.kind == .peak
        return UIFontMetrics(forTextStyle: .headline).scaledFont(for: .systemFont(ofSize: big ? 17 : 15, weight: .semibold), maximumPointSize: 24)
    }
    private static var smallFont: UIFont {
        UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedDigitSystemFont(ofSize: 13, weight: .medium), maximumPointSize: 18)
    }

    private static func measure(_ s: Sight) -> CGSize {
        let name = (s.name as NSString).size(withAttributes: [.font: font(s)]), detail = (s.detail as NSString).size(withAttributes: [.font: smallFont])
        return CGSize(width: min(260, max(name.width + sign(s), detail.width).rounded(.up) + 22), height: (name.height + detail.height).rounded(.up) + 11)
    }

    /// Room for the mark before a name.
    private static func sign(_ s: Sight) -> CGFloat { if case .trail(let d) = s.kind, d == .expert || d == .freeride { 30 } else { 20 } }

    private static let ink = Color(red: 0.06, green: 0.08, blue: 0.10)

    /// The line from a name down to the thing itself.
    private func stem(_ n: Placed, _ context: GraphicsContext) {
        let ink = Self.ink
        var stem = Path()
        stem.move(to: CGPoint(x: min(n.frame.maxX - 12, max(n.frame.minX + 12, n.anchor.x)), y: n.frame.maxY - 1))
        stem.addLine(to: n.anchor)
        context.stroke(stem, with: .color(.white), style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
        context.stroke(stem, with: .color(ink), style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
        let dot = CGRect(x: n.anchor.x - 4.5, y: n.anchor.y - 4.5, width: 9, height: 9)
        context.fill(Path(ellipseIn: dot.insetBy(dx: -1.5, dy: -1.5)), with: .color(.white))
        context.fill(Path(ellipseIn: dot), with: .color(n.sight.id == picked ? .accentColor : ink))
    }

    /// White with near-black words, like the signs on the hill. It holds up in glare where see-through ones vanish.
    private func plate(_ n: Placed, _ context: GraphicsContext) {
        let s = n.sight, ink = Self.ink, chosen = s.id == picked
        let plate = Path(roundedRect: n.frame, cornerRadius: 10, style: .continuous)
        context.fill(plate, with: .color(.white))
        context.stroke(plate, with: .color(chosen ? .accentColor : ink.opacity(0.35)), lineWidth: chosen ? 3 : 1)

        let font = Self.font(s), small = Self.smallFont
        let middle = n.frame.minY + 5 + font.lineHeight / 2
        var x = n.frame.minX + 11
        let marks: [(String, Color)] = switch s.kind {
        case .peak: [("triangle.fill", ink)]
        case .lift: [("cablecar.fill", ink)]
        case .trail(let d):
            switch d {
            case .novice, .easy: [("circle.fill", Color(red: 0.09, green: 0.5, blue: 0.24))]
            case .intermediate: [("square.fill", Color(red: 0.11, green: 0.37, blue: 0.82))]
            case .advanced: [("diamond.fill", ink)]
            case .expert, .freeride: [("diamond.fill", ink), ("diamond.fill", ink)]
            case nil: [("circle.dashed", ink)]
            }
        }
        for (symbol, color) in marks {
            context.draw(Text(Image(systemName: symbol)).font(.system(size: font.pointSize * 0.68)).foregroundStyle(color), at: CGPoint(x: x, y: middle), anchor: .leading)
            x += marks.count > 1 ? 11 : 0
        }
        x = n.frame.minX + 11 + Self.sign(s)
        context.draw(context.resolve(Text(s.name).font(Font(font)).foregroundStyle(ink)),
                     in: CGRect(x: x, y: n.frame.minY + 5, width: n.frame.maxX - 6 - x, height: font.lineHeight + 1))
        context.draw(context.resolve(Text(s.detail).font(Font(small)).foregroundStyle(ink.opacity(0.75))),
                     in: CGRect(x: n.frame.minX + 11, y: n.frame.minY + 6 + font.lineHeight, width: n.frame.width - 14, height: small.lineHeight + 1))
    }

    // MARK: The drawn mountain

    /// The outline of one band of ground across the screen.
    private func ridge(_ band: [Double], _ size: CGSize, _ aim: Aim, _ focal: Double) -> [CGPoint] {
        let half = atan(size.width / 2 / focal) * 180 / .pi + abs(aim.angle) * 0.3 + 12
        let from = Int(((aim.bearing - half) / Skyline.step).rounded(.down)), to = Int(((aim.bearing + half) / Skyline.step).rounded(.up))
        return (from...to).compactMap { i in
            let angle = band[(i % band.count + band.count) % band.count]
            guard !angle.isNaN, let p = aim.point(bearing: Double(i) * Skyline.step, angle: angle, focal: focal) else { return nil }
            return CGPoint(x: size.width / 2 + p.x, y: size.height / 2 + p.y)
        }
    }

    /// Stands in for the camera: each band of ground, farthest first, paler the farther it is.
    private func mountains(_ context: GraphicsContext, _ size: CGSize, _ skyline: Skyline, _ aim: Aim, _ focal: Double) {
        for (k, band) in skyline.bands.enumerated().reversed() {
            let line = ridge(band, size, aim, focal)
            guard let first = line.first, let last = line.last else { continue }
            var land = Path()
            land.addLines(line)
            land.addLine(to: CGPoint(x: last.x, y: size.height + 400))
            land.addLine(to: CGPoint(x: first.x, y: size.height + 400))
            land.closeSubpath()
            let far = Double(k) / Double(max(1, skyline.bands.count - 1))
            let top = line.map(\.y).min() ?? 0
            context.fill(land, with: .linearGradient(Gradient(colors: [Color(red: 0.44 + far * 0.30, green: 0.55 + far * 0.25, blue: 0.64 + far * 0.21),
                                                                       Color(red: 0.90, green: 0.94, blue: 0.965)]),
                                                     startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: top + size.height * 0.45)))
            var edge = Path()
            edge.addLines(line)
            context.stroke(edge, with: .color(.white.opacity(0.75)), lineWidth: 1.5)
        }
    }

    private func outline(_ context: GraphicsContext, _ size: CGSize, _ skyline: Skyline, _ aim: Aim, _ focal: Double) {
        var top = [Double](repeating: .nan, count: skyline.bands[0].count)
        for i in top.indices { if let a = skyline.angle(at: Double(i) * Skyline.step) { top[i] = a } }
        var line = Path()
        line.addLines(ridge(top, size, aim, focal))
        context.stroke(line, with: .color(.white), style: StrokeStyle(lineWidth: 5, lineJoin: .round))
        context.stroke(line, with: .color(.accentColor), style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
    }

    // MARK: Around the edges

    private func top(_ aim: Aim?) -> some View {
        HStack {
            Button("Close", systemImage: "xmark") { dismiss() }.modifier(RoundControl())
            Spacer()
            if let aim {
                Text(Self.compass(aim.bearing)).font(.headline).monospacedDigit().foregroundStyle(.black)
                    .padding(.horizontal, 14).frame(minHeight: 36).background(.white, in: .capsule)
                    .accessibilityLabel("Facing \(Self.compass(aim.bearing))")
            }
            Spacer()
            Menu("Names to Show", systemImage: "line.3.horizontal.decrease") {
                Toggle("Peaks", isOn: $showsPeaks)
                Toggle("Lifts", isOn: $showsLifts)
                Toggle("Trails", isOn: $showsTrails)
            }
            .modifier(RoundControl())
        }
        .padding(.horizontal, 16).padding(.top, 8)
    }

    @ViewBuilder private var bottom: some View {
        VStack(spacing: 10) {
            if nudge != 0, dragged == 0 {
                Button("Undo Lining Up") { nudge = 0 }
                    .font(.subheadline.weight(.semibold)).padding(.horizontal, 16).frame(minHeight: 44).background(.white, in: .capsule)
            }
            if let message { card { message } }
            else if let s = sights.first(where: { $0.id == picked }) { card { details(s) } }
        }
        .frame(maxWidth: 520)
    }

    /// Solid rather than glass: this has to be read against bright snow.
    private func card(@ViewBuilder _ inside: () -> some View) -> some View {
        inside().padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(.white, in: .rect(cornerRadius: 20))
    }

    private func details(_ s: Sight) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(s.name).font(.headline)
            Text(Self.detail(s)).font(.subheadline).monospacedDigit().foregroundStyle(Self.ink.opacity(0.8))
        }
        .accessibilityElement(children: .combine)
    }

    private static func detail(_ s: Sight) -> String {
        let up = abs(s.above) < 5 ? "level with you" : "\(Show.height(abs(s.above))) \(s.above > 0 ? "above" : "below") you"
        let kind = switch s.kind {
        case .peak: "Peak"
        case .lift: "Lift"
        case .trail(let d): d.label
        }
        return "\(kind), \(Show.height(s.height)) high, \(up), \(away(s.line.distance)) to the \(compass(s.line.bearing, degrees: false).lowercased())"
    }

    /// One thing at a time, the most serious first.
    private var message: AnyView? {
        func note(_ title: String, _ text: String, settings: Bool = false) -> AnyView {
            AnyView(VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(Self.ink.opacity(0.8))
                if settings { Link("Open Settings", destination: URL(string: UIApplication.openSettingsURLString)!).font(.subheadline.weight(.semibold)).frame(minHeight: 44) }
            })
        }
        if position == nil {
            return senses.refused
                ? note("Location is off", "Names depend on where you’re standing. In Settings, under Location, choose While Using the App.", settings: true)
                : note("Finding you", "This takes a few seconds outside.")
        }
        if let position, ground.height(position.latitude, position.longitude) == nil {
            return note("You’re away from this resort", "Names show once you’re on the mountain that’s open on the map.")
        }
        if senses.isMissing { return note("This device has no compass", "Drag sideways to look around the mountain instead.") }
        if senses.isUnsure, picked == nil {
            return note("The compass isn’t sure", "Step away from lifts, cars and metal, and turn the phone over in a figure 8."
                + (camera.state == .on ? " Or drag sideways until the colored line sits on the ridge." : ""))
        }
        if camera.state == .refused, picked == nil {
            return note("The camera is off", "Here’s the mountain drawn instead. To see the real one, turn on Camera in Settings.", settings: true)
        }
        if camera.state == .missing, picked == nil, !senses.pretending { return note("No camera", "Here’s the mountain drawn instead.") }
        if !sights.isEmpty || stand == nil { return nil }
        return note("Nothing named in sight", "Move somewhere more open, away from trees and out of a dip.")
    }

    static func compass(_ degrees: Double, degrees shown: Bool = true) -> String {
        let names = ["North", "Northeast", "East", "Southeast", "South", "Southwest", "West", "Northwest"]
        return names[Int((degrees / 45).rounded()) % 8] + (shown ? ", \(Int(degrees.rounded()) % 360)°" : "")
    }

    /// Full brightness while this is open, since it's used in the sun, and back to how it was after.
    private func brighten(_ on: Bool) {
        guard let screen = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.screen else { return }
        if on, brightness == nil { brightness = screen.brightness; screen.brightness = 1 }
        else if !on, let before = brightness { screen.brightness = before; brightness = nil }
    }
}

private struct RoundControl: ViewModifier {
    func body(content: Content) -> some View {
        content.labelStyle(.iconOnly).font(.headline).foregroundStyle(.black).frame(width: 48, height: 48).background(.white, in: .circle)
    }
}

// MARK: Which way the phone points

@MainActor @Observable fileprivate final class Senses: NSObject, CLLocationManagerDelegate {
    private(set) var aim: Aim?
    private(set) var place: Coordinate?
    private(set) var altitude: Double?
    private(set) var refused = false
    /// No motion sensors or compass at all.
    private(set) var isMissing = false
    /// How far off the compass says it could be, in degrees. Below zero means it has no idea.
    private(set) var error: Double?
    private(set) var pretending = false

    /// Past this, names land on the wrong peak.
    var isUnsure: Bool { error.map { $0 < 0 || $0 > 25 } ?? false }

    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private let locator = CLLocationManager()
    /// From magnetic to true north. Only needed when true north isn't on offer.
    @ObservationIgnored private var correction = 0.0
    @ObservationIgnored private var startedAllowed = false
    @ObservationIgnored private var act: Task<Void, Never>?

    func start() {
        guard !pretending else { return }
        startedAllowed = allowed
        locator.delegate = self
        if locator.authorizationStatus == .notDetermined { locator.requestWhenInUseAuthorization() }
        locator.desiredAccuracy = kCLLocationAccuracyBest
        locator.distanceFilter = 15
        locator.startUpdatingLocation()
        locator.startUpdatingHeading()
        // True north needs a location, so it can be missing until one's allowed.
        let frames = CMMotionManager.availableAttitudeReferenceFrames()
        let trueNorth = frames.contains(.xTrueNorthZVertical) && allowed
        guard motion.isDeviceMotionAvailable, trueNorth || frames.contains(.xMagneticNorthZVertical) else {
            isMissing = true
            aim = Aim(bearing: 0, angle: 5)
            return
        }
        isMissing = false
        motion.showsDeviceMovementDisplay = true
        motion.deviceMotionUpdateInterval = 1.0 / 60
        motion.startDeviceMotionUpdates(using: trueNorth ? .xTrueNorthZVertical : .xMagneticNorthZVertical, to: .main) { [weak self] data, _ in
            guard let m = data?.attitude.rotationMatrix else { return }
            MainActor.assumeIsolated { self?.turned(m, trueNorth: trueNorth) }
        }
    }

    func stop() {
        act?.cancel()
        motion.stopDeviceMotionUpdates()
        locator.stopUpdatingLocation()
        locator.stopUpdatingHeading()
    }

    private var allowed: Bool { [.authorizedWhenInUse, .authorizedAlways].contains(locator.authorizationStatus) }

    /// Each row of the matrix is one of the phone's own directions, given as north, west and up.
    private func turned(_ m: CMRotationMatrix, trueNorth: Bool) {
        let across = SIMD3(-m.m12, m.m11, m.m13), along = SIMD3(-m.m22, m.m21, m.m23), out = SIMD3(-m.m32, m.m31, m.m33)
        let held = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.effectiveGeometry.interfaceOrientation
        let (right, up): (SIMD3<Double>, SIMD3<Double>) = switch held {
        case .landscapeRight: (-along, across)
        case .landscapeLeft: (along, -across)
        case .portraitUpsideDown: (-across, -along)
        default: (across, along)
        }
        // The camera looks out of the back.
        let now = Aim(right: right, up: up, forward: -out)
        aim = trueNorth ? now : now.turned(by: correction)
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading h: CLHeading) {
        let (error, off) = (h.headingAccuracy, h.trueHeading >= 0 ? h.trueHeading - h.magneticHeading : 0)
        MainActor.assumeIsolated { (self.error, self.correction) = (error, off) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations all: [CLLocation]) {
        guard let l = all.last, l.horizontalAccuracy >= 0, l.horizontalAccuracy < 100 else { return }
        MainActor.assumeIsolated {
            place = Coordinate(l.coordinate.latitude, l.coordinate.longitude)
            altitude = l.verticalAccuracy > 0 && l.verticalAccuracy < 15 ? l.altitude : nil
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        MainActor.assumeIsolated {
            refused = status == .denied || status == .restricted
            // Allowed just now, so begin again with true north.
            if allowed, !pretending, !startedAllowed { motion.stopDeviceMotionUpdates(); start() }
        }
    }

    nonisolated func locationManagerShouldDisplayHeadingCalibration(_ manager: CLLocationManager) -> Bool { true }

    #if DEBUG
    /// Looks slowly from side to side, as if someone were holding the phone.
    func pretend(at place: Coordinate, facing: Double, angle: Double, sweep: Double, error: Double) {
        (pretending, self.place, self.error) = (true, place, error)
        act = Task {
            let start = ContinuousClock.now
            while !Task.isCancelled {
                let t = Double((ContinuousClock.now - start).components.seconds) + Double((ContinuousClock.now - start).components.attoseconds) / 1e18
                aim = Aim(bearing: facing + sin(t / 3) * sweep, angle: angle + sin(t / 2) * min(1, sweep) * 1.5)
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }
    #endif
}

// MARK: The camera

@MainActor @Observable fileprivate final class Camera {
    enum State { case off, on, refused, missing }
    private(set) var state = State.off

    @ObservationIgnored let session = AVCaptureSession()
    @ObservationIgnored private var device: AVCaptureDevice?
    @ObservationIgnored private var watching: [NSObjectProtocol] = []
    /// Starting and stopping can take a moment, and must not hold up the screen.
    @ObservationIgnored private let queue = DispatchQueue(label: "corduroy.camera")

    func start() async {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else { state = .missing; return }
        guard await AVCaptureDevice.requestAccess(for: .video) else { state = .refused; return }
        guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { state = .missing; return }
        session.beginConfiguration()
        // The whole sensor, which sees more of a tall mountain than video does.
        session.sessionPreset = .photo
        session.addInput(input)
        session.commitConfiguration()
        self.device = device
        // A phone call or another app can take the camera. The drawn mountain fills in until it's back.
        for (name, on) in [(AVCaptureSession.wasInterruptedNotification, false), (AVCaptureSession.interruptionEndedNotification, true)] {
            watching.append(NotificationCenter.default.addObserver(forName: name, object: session, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.state = on ? .on : .off }
            })
        }
        let session = session
        await withCheckedContinuation { done in queue.async { session.startRunning(); done.resume() } }
        state = Task.isCancelled ? .off : .on
        if Task.isCancelled { stop() }
    }

    func stop() {
        watching.forEach(NotificationCenter.default.removeObserver)
        watching = []
        let session = session
        queue.async { session.stopRunning() }
    }

    func zoom(to scale: Double) {
        guard let device, (try? device.lockForConfiguration()) != nil else { return }
        device.videoZoomFactor = min(device.maxAvailableVideoZoomFactor, max(1, scale))
        device.unlockForConfiguration()
    }

    /// Points across one unit of slope, for a picture that fills the screen. The lens's angle is given across the
    /// sensor's long side.
    func focal(in size: CGSize) -> Double {
        let long = max(size.width, size.height), short = min(size.width, size.height)
        guard let device else { return long / 2 / tan(34 * .pi / 180) }
        let sensor = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        let wide = Double(sensor.width), fill = max(long / wide, short / Double(sensor.height))
        return wide / 2 / tan(Double(device.activeFormat.videoFieldOfView) / 2 * .pi / 180) * fill
    }
}

private struct CameraPicture: UIViewRepresentable {
    let camera: Camera

    func makeUIView(context: Context) -> Picture {
        let view = Picture()
        view.preview.session = camera.session
        view.preview.videoGravity = .resizeAspectFill
        view.isAccessibilityElement = false
        return view
    }
    func updateUIView(_ view: Picture, context: Context) {}

    final class Picture: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        override func layoutSubviews() {
            super.layoutSubviews()
            let turn: CGFloat = switch window?.windowScene?.effectiveGeometry.interfaceOrientation {
            case .landscapeRight: 0
            case .landscapeLeft: 180
            case .portraitUpsideDown: 270
            default: 90
            }
            if let c = preview.connection, c.isVideoRotationAngleSupported(turn) { c.videoRotationAngle = turn }
        }
    }
}

// MARK: Trying it out at a desk

#if DEBUG
/// Opens the first resort on the phone and pretends to stand at the bottom of its longest lift, looking up it.
/// Launch arguments: `--facing <degrees>` to hold still that way, `--stand <latitude>,<longitude>` to stand somewhere
/// else, `--poor` for a compass that isn't sure.
struct PeakFinderRehearsal: View {
    @Environment(AppModel.self) private var model
    @State private var senses = Senses()
    @State private var here: Coordinate?

    var body: some View {
        Group {
            if let here, let map = model.mountain.map, let ground = model.mountain.ground {
                PeakFinder(map: map, ground: ground, here: here, senses: senses)
            } else { ProgressView("Setting up") }
        }
        .task {
            guard let resort = await model.library.known().first else { return }
            await model.mountain.open(resort, library: model.library)
            guard let map = model.mountain.map, let ground = model.mountain.ground else { return }
            func height(_ c: Coordinate) -> Double { ground.height(c.latitude, c.longitude) ?? 0 }
            let ends = map.lifts.map { l in height(l.path.first!) < height(l.path.last!) ? (l.path.first!, l.path.last!) : (l.path.last!, l.path.first!) }
            guard let (low, high) = ends.max(by: { height($0.1) - height($0.0) < height($1.1) - height($1.0) }) else { return }
            let arguments = CommandLine.arguments
            func after(_ name: String) -> String? { arguments.firstIndex(of: name).flatMap { arguments.dropFirst($0 + 1).first } }
            let spot = after("--stand")?.split(separator: ",").compactMap { Double($0) } ?? []
            let place = spot.count == 2 ? Coordinate(spot[0], spot[1]) : low
            let still = after("--facing").flatMap(Double.init)
            senses.pretend(at: place, facing: still ?? Geo.bearing(place.latitude, place.longitude, high.latitude, high.longitude), angle: 7,
                           sweep: still == nil ? 28 : 0, error: arguments.contains("--poor") ? -1 : 8)
            here = place
        }
    }
}

extension PeakFinder {
    fileprivate init(map: ResortMap, ground: Ground, here: Coordinate, senses: Senses) {
        self.init(map: map, ground: ground, here: here)
        _senses = State(initialValue: senses)
    }
}
#endif
