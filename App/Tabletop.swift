import ARKit
import SceneKit
import SkiCore
import SwiftUI

/// The mountain on the table in front of you, with your day running down it.
struct Tabletop: View {
    @Environment(\.dismiss) private var dismiss
    let open: OpenDay
    let ground: Ground
    let map: ResortMap?
    let photo: CGImage?
    @State private var player: Player
    @State private var stand = Stand()

    init(open: OpenDay, ground: Ground, map: ResortMap?, photo: CGImage? = nil) {
        (self.open, self.ground, self.map, self.photo) = (open, ground, map, photo)
        let player = Player(day: open.day, track: open.track, from: open.leg?.segment.start)
        player.speed = 60
        _player = State(initialValue: player)
    }

    var body: some View {
        ZStack {
            TabletopScene(open: open, ground: ground, map: map, photo: photo, stand: stand, leg: player.shown?.id, here: player.here).ignoresSafeArea()
            VStack {
                HStack {
                    Button("Close", systemImage: "xmark") { player.stop(); dismiss() }.modifier(Dark())
                    Spacer()
                    HStack(spacing: 0) {
                        Button("Start Over", systemImage: "arrow.counterclockwise") { stand.reset += 1 }.frame(width: 50, height: 46)
                        ShareLink(item: SharedPicture(name: open.day.resort) { stand.picture() }, preview: SharePreview(open.day.resort)) { Image(systemName: "square.and.arrow.up") }.frame(width: 50, height: 46)
                    }
                    .labelStyle(.iconOnly).font(.headline).foregroundStyle(.white).background(.black.opacity(0.55), in: .capsule).buttonStyle(Press())
                }
                Spacer()
                if let hint = stand.hint { Text(hint).font(.headline).foregroundStyle(.white).multilineTextAlignment(.center).padding(.horizontal, 20).padding(.vertical, 12).background(.black.opacity(0.55), in: .rect(cornerRadius: 22)).transition(.opacity) }
                Spacer()
                if stand.placed { strip.transition(.move(edge: .bottom).combined(with: .opacity)) }
            }
            .padding(16)
        }
        .background(Color.page)
        .animation(.smooth, value: stand.hint).animation(.smooth, value: stand.placed)
        .sensoryFeedback(.success, trigger: stand.placed) { $1 }
        .statusBarHidden()
        .onChange(of: stand.placed) { if stand.placed, !player.playing { player.toggle() } }
        .onDisappear { player.stop() }
    }

    private var strip: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                Text(Show.time(player.time, open.day.timeZone)).font(.footnote.weight(.semibold)).monospacedDigit().foregroundStyle(.white).frame(minWidth: 62)
                GeometryReader { box in
                    ZStack(alignment: .leading) {
                        DayTimeline(day: open.day).frame(height: 8).clipShape(.capsule).frame(maxHeight: .infinity)
                        Circle().fill(.white).frame(width: 18, height: 18).offset(x: box.size.width * (player.time - player.first) / max(1, player.last - player.first) - 9)
                    }
                    .contentShape(.rect)
                    .gesture(DragGesture(minimumDistance: 0).onChanged { player.seek(player.first + (player.last - player.first) * min(1, max(0, $0.location.x / max(1, box.size.width)))) })
                }
                .environment(\.colorScheme, .dark)
            }
            .padding(.leading, 14).padding(.trailing, 20).frame(height: 54).background(.black.opacity(0.55), in: .capsule)
            .accessibilityElement().accessibilityLabel("Time of day").accessibilityValue(Show.time(player.time, open.day.timeZone))
            Button(player.playing ? "Pause" : "Play", systemImage: player.playing ? "pause.fill" : "play.fill") { player.toggle() }.contentTransition(.symbolEffect(.replace)).modifier(Dark(side: 54))
        }
    }

    private struct Dark: ViewModifier {
        var side: CGFloat = 46
        func body(content: Content) -> some View { content.labelStyle(.iconOnly).font(.headline).foregroundStyle(.white).frame(width: side, height: side).background(.black.opacity(0.55), in: .circle).contentShape(.circle).buttonStyle(Press()) }
    }
}

/// What the scene tells the buttons around it, and the other way.
@MainActor @Observable private final class Stand {
    var placed = false
    var hint: String? = "Getting the mountain ready"
    var reset = 0
    @ObservationIgnored weak var view: SCNView?
    func picture() -> Data { view?.snapshot().pngData() ?? Data() }
}

private struct TabletopScene: UIViewRepresentable {
    let open: OpenDay
    let ground: Ground
    let map: ResortMap?
    let photo: CGImage?
    let stand: Stand
    let leg: Int?
    let here: TrackPoint?

    func makeCoordinator() -> Keeper { Keeper(stand) }

    func makeUIView(context: Context) -> SCNView {
        let view: SCNView
        if ARWorldTrackingConfiguration.isSupported {
            let ar = ARSCNView()
            ar.automaticallyUpdatesLighting = false
            view = ar
        } else { view = SCNView() }
        view.scene = SCNScene()
        view.antialiasingMode = .multisampling4X
        view.isAccessibilityElement = true
        view.accessibilityLabel = "The mountain on your table, with your runs on it"
        stand.view = view
        context.coordinator.start(view, open, ground, map, photo: photo)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) { context.coordinator.update(leg: leg, here: here, reset: stand.reset) }
    static func dismantleUIView(_ view: SCNView, coordinator: Keeper) { coordinator.stop() }

    @MainActor final class Keeper: NSObject, UIGestureRecognizerDelegate {
        private let stand: Stand
        private weak var view: SCNView?
        private let table = SCNNode(), runs = SCNNode(), dot = SCNNode()
        private var ground: Ground?
        private var open: OpenDay?
        private var ticker: CADisplayLink?
        private var ready = false
        private var shownLeg: Int?
        private var resets = 0
        /// How long a flat surface has been in the middle of the picture.
        private var steady: CFTimeInterval?
        /// Turns the uphill side away from you.
        private var uphill: Float = 0
        private var size: Float = 1

        init(_ stand: Stand) { self.stand = stand }

        func start(_ view: SCNView, _ open: OpenDay, _ g: Ground, _ map: ResortMap?, photo: CGImage?) {
            (self.view, self.open, ground) = (view, open, g)
            table.isHidden = true
            view.scene!.rootNode.addChildNode(table)
            if let ar = view as? ARSCNView { run(ar, fresh: true) } else { plain(view) }
            for g in [UITapGestureRecognizer(target: self, action: #selector(tapped)), UIPinchGestureRecognizer(target: self, action: #selector(pinched)), UIRotationGestureRecognizer(target: self, action: #selector(turned)), UIPanGestureRecognizer(target: self, action: #selector(moved))] where view is ARSCNView {
                g.delegate = self
                view.addGestureRecognizer(g)
            }
            Task {
                async let shape = Task.detached { MountainModel.build(g) }.value
                async let picture = MountainModel.paint(g, MountainModel.Paint(map: map, faint: true, photo: photo))
                async let edge = Task.detached { Self.skirt(g) }.value
                guard let built = await shape, let image = await picture else { stand.hint = "The mountain couldn’t be built"; return }
                fill(built.mesh, image, await edge, g, open)
                ready = true
                if view is ARSCNView { if !stand.placed { stand.hint = "Move your phone slowly over a table or the floor" } }
                else { table.isHidden = false; stand.hint = nil; stand.placed = true }
            }
            ticker = CADisplayLink(target: self, selector: #selector(look))
            ticker!.preferredFrameRateRange = .init(minimum: 10, maximum: 30)
            ticker!.add(to: .main, forMode: .common)
        }

        func stop() { ticker?.invalidate(); (view as? ARSCNView)?.session.pause() }

        private func run(_ ar: ARSCNView, fresh: Bool) {
            let how = ARWorldTrackingConfiguration()
            how.planeDetection = .horizontal
            ar.session.run(how, options: fresh ? [.resetTracking, .removeExistingAnchors] : [])
        }

        /// Without a camera to look through, it stands in an empty room you can walk around with a finger.
        private func plain(_ view: SCNView) {
            view.backgroundColor = UIColor(Color.page)
            let eye = SCNNode()
            eye.camera = SCNCamera()
            (eye.camera!.zNear, eye.camera!.zFar, eye.camera!.fieldOfView) = (0.01, 20, 50)
            eye.position = SCNVector3(0, 0.75, 1.15)
            eye.look(at: SCNVector3(0, 0.03, 0))
            view.scene!.rootNode.addChildNode(eye)
            view.pointOfView = eye
            view.allowsCameraControl = true
            view.defaultCameraController.interactionMode = .orbitTurntable
            view.defaultCameraController.target = SCNVector3(0, 0.03, 0)
        }

        // MARK: The model

        private func fill(_ mesh: SCNGeometry, _ image: CGImage, _ edge: SCNGeometry?, _ g: Ground, _ open: OpenDay) {
            let paint = Self.flat(image)
            paint.isDoubleSided = false
            paint.diffuse.mipFilter = .linear
            paint.diffuse.maxAnisotropy = 16
            mesh.firstMaterial = paint
            let model = SCNNode()
            model.addChildNode(SCNNode(geometry: mesh))
            if let edge { edge.firstMaterial = Self.flat(UIColor(Color(0xB9C9D6, 0xB9C9D6))); model.addChildNode(SCNNode(geometry: edge)) }
            model.addChildNode(runs)
            let ball = SCNSphere(radius: 62)
            ball.firstMaterial = Self.flat(UIColor(Color(0x145CB3, 0x145CB3)))
            let rim = SCNSphere(radius: 84)
            rim.firstMaterial = Self.flat(UIColor.white)
            rim.firstMaterial!.cullMode = .front
            dot.addChildNode(SCNNode(geometry: ball)); dot.addChildNode(SCNNode(geometry: rim))
            dot.isHidden = true
            model.addChildNode(dot)
            // Sixty centimeters across, standing on its base.
            let scale = 0.6 / Float(max(g.size.wide, g.size.deep)), base = Float(Self.base(g))
            model.scale = SCNVector3(scale, scale, scale)
            model.position.y = -base * scale
            table.addChildNode(model)
            let shadow = SCNPlane(width: CGFloat(g.size.wide) * CGFloat(scale) * 1.3, height: CGFloat(g.size.deep) * CGFloat(scale) * 1.3)
            shadow.firstMaterial = Self.flat(Self.shade())
            shadow.firstMaterial!.writesToDepthBuffer = false
            let under = SCNNode(geometry: shadow)
            under.eulerAngles.x = -.pi / 2
            under.position.y = 0.001
            under.renderingOrder = -1
            table.addChildNode(under)
            let ends = open.day.lifts.compactMap { open.lines[$0.id] }.filter { $0.count > 1 }.map { ($0[0], $0[$0.count - 1]) }
            let dx = ends.reduce(0) { $0 + ($1.1.longitude - $1.0.longitude) * g.metersPerDegreeEast }, dz = ends.reduce(0) { $0 - ($1.1.latitude - $1.0.latitude) * Geo.metersPerDegree }
            uphill = ends.isEmpty ? 0 : Float(atan2(dx, -dz))
            if !(view is ARSCNView) { table.eulerAngles.y = uphill }
            shownLeg = nil
            draw(open.picked ?? open.day.runs.first?.id)
        }

        private func draw(_ leg: Int?) {
            guard let open, let g = ground, leg != shownLeg || runs.childNodes.isEmpty else { return }
            shownLeg = leg
            runs.childNodes.forEach { $0.removeFromParentNode() }
            for l in open.day.legs {
                guard let line = open.lines[l.id], line.count > 1 else { continue }
                let run = l.segment.kind == .run, now = l.id == leg
                let shape = now && run ? MountainModel.ribbon(line, g, half: 26, lift: 30, heat: open.heat[l.id]) : MountainModel.ribbon(line, g, half: now ? 20 : run ? 11 : 7, lift: now ? 28 : 20)
                guard let shape else { continue }
                shape.firstMaterial = Self.flat(now && run ? UIColor.white : UIColor(run ? Color(0xE23744, 0xE23744) : Color(0x2E343B, 0x2E343B)))
                runs.addChildNode(SCNNode(geometry: shape))
            }
        }

        func update(leg: Int?, here: TrackPoint?, reset: Int) {
            if reset != resets { resets = reset; again() }
            guard ready, let g = ground else { return }
            draw(leg)
            guard let here, let at = MountainModel.position(Coordinate(here.latitude, here.longitude), g, lift: 40) else { dot.isHidden = true; return }
            dot.isHidden = false
            dot.position = at
        }

        /// The sides of the block, from the edge of the land down to its base.
        private nonisolated static func skirt(_ g: Ground) -> SCNGeometry? {
            let n = 200, low = Float(base(g))
            var top: [SCNVector3] = []
            func add(_ lat: Double, _ lon: Double) {
                let x = Float((lon - g.middle.longitude) * g.metersPerDegreeEast), z = Float(-(lat - g.middle.latitude) * Geo.metersPerDegree)
                top.append(SCNVector3(x, g.height(min(g.north - 1e-6, max(g.south + 1e-6, lat)), min(g.east - 1e-6, max(g.west + 1e-6, lon))).map { Float($0 * MountainModel.stretch) } ?? top.last?.y ?? low, z))
            }
            for i in 0..<n { add(g.north, g.west + (g.east - g.west) * Double(i) / Double(n)) }
            for i in 0..<n { add(g.north - (g.north - g.south) * Double(i) / Double(n), g.east) }
            for i in 0..<n { add(g.south, g.east - (g.east - g.west) * Double(i) / Double(n)) }
            for i in 0...n { add(g.south + (g.north - g.south) * Double(i) / Double(n), g.west) }
            var corners: [UInt32] = []
            for i in 1..<top.count { let a = UInt32(i * 2); corners += [a - 2, a - 1, a, a - 1, a + 1, a] }
            return SCNGeometry(sources: [SCNGeometrySource(vertices: top.flatMap { [$0, SCNVector3($0.x, low, $0.z)] })], elements: [SCNGeometryElement(indices: corners, primitiveType: .triangles)])
        }

        /// The bottom of the block, a little under the lowest ground.
        private nonisolated static func base(_ g: Ground) -> Double {
            var low = Double.infinity
            for r in 0...40 { for c in 0...40 { if let h = g.height(g.south + (g.north - g.south) * Double(r) / 40.02, g.west + (g.east - g.west) * Double(c) / 40.02) { low = min(low, h) } } }
            return ((low.isFinite ? low : 0) - 90) * MountainModel.stretch
        }

        private static func flat(_ what: Any) -> SCNMaterial {
            let m = SCNMaterial()
            (m.lightingModel, m.isDoubleSided, m.diffuse.contents) = (.constant, true, what)
            return m
        }

        private static func shade() -> UIImage {
            UIGraphicsImageRenderer(size: CGSize(width: 256, height: 256)).image { c in
                let fade = CGGradient(colorsSpace: nil, colors: [UIColor.black.withAlphaComponent(0.5).cgColor, UIColor.black.withAlphaComponent(0.32).cgColor, UIColor.clear.cgColor] as CFArray, locations: [0, 0.6, 1])!
                c.cgContext.drawRadialGradient(fade, startCenter: CGPoint(x: 128, y: 128), startRadius: 0, endCenter: CGPoint(x: 128, y: 128), endRadius: 128, options: [])
            }
        }

        // MARK: Placing it

        /// Waits for something flat in the middle of the picture, then sets the mountain down on it.
        @objc private func look() {
            guard let ar = view as? ARSCNView, ready, !stand.placed else { return }
            guard let hit = flat(at: CGPoint(x: ar.bounds.midX, y: ar.bounds.midY), ar) else { steady = nil; return }
            if steady == nil { steady = CACurrentMediaTime() }
            if CACurrentMediaTime() - steady! > 0.5 { put(hit, ar) }
        }

        private func flat(at p: CGPoint, _ ar: ARSCNView) -> SIMD3<Float>? {
            guard let ask = ar.raycastQuery(from: p, allowing: .estimatedPlane, alignment: .horizontal), let hit = ar.session.raycast(ask).first else { return nil }
            let t = hit.worldTransform.columns.3
            return SIMD3(t.x, t.y, t.z)
        }

        private func put(_ at: SIMD3<Float>, _ ar: ARSCNView) {
            table.simdPosition = at
            if !stand.placed, let eye = ar.pointOfView {
                let to = at - eye.simdWorldPosition
                table.eulerAngles.y = uphill - atan2(to.x, -to.z)
                table.isHidden = false
                table.scale = SCNVector3(0.01, 0.01, 0.01)
                SCNTransaction.begin()
                SCNTransaction.animationDuration = 0.6
                SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeOut)
                table.scale = SCNVector3(size, size, size)
                SCNTransaction.commit()
                (stand.placed, stand.hint) = (true, nil)
            }
        }

        private func again() {
            (size, steady) = (1, nil)
            guard let ar = view as? ARSCNView else { table.eulerAngles.y = uphill; return }
            table.isHidden = true
            (stand.placed, stand.hint) = (false, "Move your phone slowly over a table or the floor")
            run(ar, fresh: true)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { !(g is UIPanGestureRecognizer) && !(other is UIPanGestureRecognizer) }
        @objc private func tapped(_ g: UITapGestureRecognizer) { move(to: g.location(in: view)) }
        @objc private func moved(_ g: UIPanGestureRecognizer) { if g.numberOfTouches == 1 { move(to: g.location(in: view)) } }
        private func move(to p: CGPoint) { if let ar = view as? ARSCNView, ready, let hit = flat(at: p, ar) { put(hit, ar) } }
        @objc private func pinched(_ g: UIPinchGestureRecognizer) {
            size = min(5, max(0.3, size * Float(g.scale)))
            g.scale = 1
            table.scale = SCNVector3(size, size, size)
        }
        @objc private func turned(_ g: UIRotationGestureRecognizer) { table.eulerAngles.y -= Float(g.rotation); g.rotation = 0 }
    }
}
