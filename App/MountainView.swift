import SceneKit
import SkiCore
import SwiftUI

/// The mountain in 3D. Drag to move it. With two fingers, pinch to zoom, twist to turn and slide up or down to tilt.
/// Tap a trail or lift to pick it, double-tap to zoom in, tap with two fingers to zoom out.
struct MountainView: UIViewRepresentable {
    /// A line lying on the snow, for tracks that change while you watch.
    struct Line: Equatable {
        var path: [Coordinate]
        var color: UIColor
        /// Meters to each side.
        var half = 11.0
        var cased = true
        /// How fast each point was, from 0 to 1. Takes the place of the color.
        var heat: [Double]?
        var dashed = false
    }
    /// A round marker standing on the snow.
    struct Pin: Equatable {
        enum Kind { case you, riding, start, end, fast, photo }
        var kind: Kind
        var at: Coordinate
        var id = 0
        /// Which way you're headed, in degrees from north.
        var facing: Double?
    }
    /// Where the camera follows from behind.
    struct Chase: Equatable { var at: Coordinate; var heading: Double; var jump = false }

    var ground: Ground
    var paint: MountainModel.Paint
    /// Changes whenever the paint does, so it's only redrawn when it must be.
    var version: Int
    var pins: [Pin] = []
    /// The camera flies here whenever it changes.
    var focus: Coordinate?
    /// Goes up when it should fly there again, though it's the same place.
    var gaze = 0
    /// The line being drawn right now.
    var draft = RouteDraft()
    /// The point of the draft that's picked.
    var held: Int?
    var onPoint: (Int) -> Void = { _ in }
    var lines: [Line] = []
    /// What to fit in view. The lifts and trails, when empty.
    var fit: [Coordinate] = []
    /// Something picked, to keep in view while no day is open.
    var frame: [Coordinate] = []
    /// The part of the mountain that matters while nothing is picked, such as where today's runs are. All of it, when empty.
    var area: [Coordinate] = []
    var chase: Chase?
    /// The only names to show, or nil for whatever fits.
    var names: Set<String>?
    /// How much of the bottom is under a sheet, so what matters stays above it.
    var inset: CGFloat = 0
    /// How many pills sit in the middle just above the sheet, such as what an overlay's colors mean.
    var keys = 0
    /// There's a button in the top corner.
    var hasCorner = false
    /// Straight down, like a paper map.
    var overhead = false
    var compass: Compass?
    /// Each new number looks at the whole mountain again.
    var recenter = 0
    /// Taps are laying down a line, so a quick second one is another point and not a zoom.
    var draws = false
    /// The next tap says where the picked point goes, however close it is to another.
    var moving = false
    /// Someone took hold of the map, so anything steering it should let go.
    var onGrab: () -> Void = {}
    /// Where on the snow, and how many meters a fingertip covers there.
    var onTap: (Coordinate, Double) -> Void = { _, _ in }
    /// A name or badge was tapped. Without this, taps go through them to the snow.
    var onName: ((Mountain.Pick) -> Void)?

    static func sky(_ dark: Bool) -> Color { dark ? Color(0x10161B, 0x10161B) : Color(0xDCE6ED, 0xDCE6ED) }

    func makeCoordinator() -> Keeper { Keeper() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = SCNScene()
        view.antialiasingMode = .multisampling4X
        view.backgroundColor = .clear
        // SceneKit's own gestures zoom by changing the lens, and `bend` sets the lens on every frame, so they can't be used here.
        view.allowsCameraControl = false
        let k = context.coordinator
        let hands = MapHands(target: k, action: #selector(Keeper.handled)), tap = UITapGestureRecognizer(target: k, action: #selector(Keeper.tapped))
        let closer = UITapGestureRecognizer(target: k, action: #selector(Keeper.zoomedIn))
        closer.numberOfTapsRequired = 2
        hands.onTwoTap = { [weak k] in k?.zoom(by: 1 / 2.2) }
        view.isMultipleTouchEnabled = true
        tap.require(toFail: closer)
        hands.cancelsTouchesInView = false
        k.doubleTap = closer
        for g in [hands, tap, closer] { g.delegate = k; view.addGestureRecognizer(g) }
        view.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "Zoom In") { [weak k] _ in k?.zoom(by: 2); return true },
            UIAccessibilityCustomAction(name: "Zoom Out") { [weak k] _ in k?.zoom(by: 0.5); return true },
        ]
        view.isAccessibilityElement = true
        view.accessibilityLabel = "3D map of the mountain"
        view.accessibilityHint = "Use search to find trails and lifts by name"
        k.view = view
        k.setUp()
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) { context.coordinator.show(self) }
    static func dismantleUIView(_ view: SCNView, coordinator: Keeper) { coordinator.stop() }

    @MainActor final class Keeper: NSObject, UIGestureRecognizerDelegate {
        weak var view: SCNView?
        private var now: MountainView?
        private var builtFor: [Double] = []
        private var paintedFor: Int?
        private var painted = false
        private let mountain = SCNNode(), camera = SCNNode(), drawing = SCNNode(), drawn = SCNNode()
        private var labels: [Name] = []
        private var ticker: CADisplayLink?
        private var tick = 0
        /// How far the camera started out, which decides how many names there's room for.
        private var far: Float = 8000
        /// How far back it takes to see the whole mountain.
        private var whole: Float = 20_000
        private var pins: [(pin: Pin, view: PinView)] = []
        /// How far up the picture its middle sits, following the sheet as it moves.
        private var lift: Float?
        /// The camera stays where it was put by hand until there's something new to look at.
        private var held = false
        private var settling: Task<Void, Never>?

        private final class Name {
            let view: UIView, at: SCNVector3, weight: Double, pick: Mountain.Pick
            var shown = false
            init(view: UIView, at: SCNVector3, weight: Double, pick: Mountain.Pick) { (self.view, self.at, self.weight, self.pick) = (view, at, weight, pick) }
        }

        func setUp() {
            guard let root = view?.scene?.rootNode else { return }
            camera.camera = SCNCamera()
            camera.camera!.fieldOfView = 40
            camera.camera!.zNear = 40
            camera.camera!.zFar = 60_000
            [camera, mountain, drawn, drawing].forEach(root.addChildNode)
            view?.pointOfView = camera
            ticker = CADisplayLink(target: self, selector: #selector(place))
            ticker!.add(to: .main, forMode: .common)
        }

        func stop() { ticker?.invalidate(); ticker = nil }

        private static func flat(_ color: Any) -> SCNMaterial {
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.isDoubleSided = true
            m.diffuse.contents = color
            return m
        }

        func show(_ next: MountainView) {
            let before = now, g = next.ground, box = [g.south, g.west, g.north, g.east]
            now = next
            next.compass?.keeper = self
            if next.pins != before?.pins { repin(next.pins) }
            if next.draft != before?.draft || next.held != before?.held { draw(next.draft, held: next.held, g) }
            if next.lines != before?.lines { redraw(next.lines, before?.lines ?? [], g) }
            let again = next.gaze != before?.gaze, turned = before != nil && next.overhead != before?.overhead
            if let focus = next.focus, focus != before?.focus || again { fly(to: focus, g) }
            // With a finger on the map, it stays where the finger has it.
            if hold == nil, next.fit != before?.fit || (!next.frame.isEmpty && (next.frame != before?.frame || again)) || next.recenter != before?.recenter || (before?.chase != nil && next.chase == nil && !held), box == builtFor { aim(g, seconds: 1.15) }
            else if hold == nil, !held, next.area != before?.area, next.focus == nil, next.fit.isEmpty, next.frame.isEmpty, next.chase == nil, box == builtFor { aim(g, seconds: 1.15) }
            else if turned, next.chase == nil, box == builtFor { tip() }
            else if let old = before?.inset, abs(old - next.inset) > 1, next.chase == nil { settle(g) }
            if let chase = next.chase, chase != before?.chase { follow(chase, g) }
            if box != builtFor {
                builtFor = box
                (paintedFor, painted) = (nil, false)
                mountain.opacity = 0
                Task {
                    guard let built = await Task.detached(operation: { MountainModel.build(g) }).value, box == builtFor else { return }
                    built.mesh.firstMaterial = mountain.geometry?.firstMaterial ?? Self.surface()
                    mountain.geometry = built.mesh
                    if self.now?.chase == nil { look(g, seconds: 0, back: 1.7) }
                    reveal()
                }
            }
            if next.version != paintedFor {
                paintedFor = next.version
                if !painting { repaint() }
            }
        }

        /// One picture at a time, and always the newest asked for. They're big, so a slider dragged across the screen mustn't start one for every step.
        private var painting = false

        private func repaint() {
            guard now != nil else { return }
            painting = true
            Task {
                if painted { try? await Task.sleep(for: .milliseconds(60)) }
                guard let now else { painting = false; return }
                let version = now.version, box = builtFor, image = await MountainModel.paint(now.ground, now.paint)
                if let image, box == builtFor {
                    painted = true
                    let material = mountain.geometry?.firstMaterial ?? Self.surface()
                    material.diffuse.contents = image
                    if mountain.geometry == nil { mountain.geometry = SCNGeometry() }
                    mountain.geometry?.firstMaterial = material
                    relabel()
                    reveal()
                }
                painting = false
                if self.now?.version != version || box != builtFor, ticker != nil { repaint() }
            }
        }

        /// What's asked for: one spot if there is one, or else everything that should fit.
        private func look(_ g: Ground, seconds: Double, back: Float = 1) {
            aim(g, seconds: seconds, back: back)
            guard let now, let focus = now.focus, now.fit.isEmpty, now.frame.isEmpty, let whole = flight?.to ?? pose else { return }
            put(whole)
            fly(to: focus, g, from: whole)
        }

        /// Between looking down like a paper map and leaning back, over the same spot from the same height.
        private func tip() {
            guard let now, let p = pose else { return }
            var to = grounded(p)
            to.down = now.overhead ? 1.5 : 0.73
            go(clear(to), seconds: 0.6)
        }

        /// Nothing shows until both the shape and its paint are ready.
        private func reveal() {
            guard painted, mountain.geometry?.elements.isEmpty == false, mountain.opacity == 0 else { return }
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.45
            mountain.opacity = 1
            SCNTransaction.commit()
            if let now, now.chase == nil { look(now.ground, seconds: 1.6) }
        }

        private static func surface() -> SCNMaterial {
            let m = flat(UIColor.clear)
            m.diffuse.mipFilter = .linear
            m.diffuse.maxAnisotropy = 16
            m.diffuse.wrapS = .clamp
            m.diffuse.wrapT = .clamp
            m.isDoubleSided = false
            return m
        }

        // MARK: Camera

        /// Where the camera is, said the way a person would: what it looks at, which way, how steeply down and from how far.
        /// There's no number for leaning sideways, so the horizon can't tip.
        private struct Pose {
            var at: SIMD3<Float>, turn: Float, down: Float, away: Float
            var eye: SIMD3<Float> { at + SIMD3(-sin(turn) * cos(down), sin(down), cos(turn) * cos(down)) * away }

            func toward(_ to: Pose, _ f: Float, turning: Float? = nil) -> Pose {
                let round = remainder(to.turn - turn, 2 * .pi)
                // Distance goes by ratio, so zooming in feels as even as zooming out.
                return Pose(at: at + (to.at - at) * f, turn: turn + round * (turning ?? f), down: down + (to.down - down) * f, away: away * pow(to.away / away, f))
            }
        }
        private struct Flight { var from: Pose, to: Pose, start: CFTimeInterval, seconds: Double }
        private var flight: Flight?
        /// Where a ride-along wants to be. The camera drifts after it instead of jumping from reading to reading.
        private var chasing: Pose?
        private var lastFrame: CFTimeInterval = 0

        /// The camera as it is now.
        private var pose: Pose?

        private func put(_ p: Pose) {
            pose = p
            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            camera.simdPosition = p.eye
            camera.eulerAngles = SCNVector3(-p.down, -p.turn, 0)
            SCNTransaction.commit()
        }

        private func go(_ to: Pose, seconds: Double) {
            (chasing, glide) = (nil, .zero)
            guard seconds > 0, !UIAccessibility.isReduceMotionEnabled, let from = pose else { flight = nil; put(to); return }
            flight = Flight(from: from, to: to, start: CACurrentMediaTime(), seconds: seconds)
        }

        /// Moves the camera along, once for every frame drawn.
        private func advance() {
            let now = CACurrentMediaTime(), gap = Float(min(0.1, max(0, now - lastFrame)))
            lastFrame = now
            if let f = flight {
                let x = Float(min(1, (now - f.start) / f.seconds)), eased = x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
                put(f.from.toward(f.to, eased))
                if x >= 1 {
                    flight = nil
                    if self.now?.chase != nil { chasing = f.to }
                }
            } else if let goal = chasing, let p = pose {
                put(p.toward(goal, 1 - exp(-gap * 5), turning: 1 - exp(-gap * 1.6)))
            } else if glide != .zero, let p = pose {
                slide(p, by: glide * gap)
                glide *= exp(-gap * 4.5)
                if simd_length(glide) < p.away * 0.01 { glide = .zero }
            }
        }

        /// Looks up the hill from below, close enough that what matters fills the view. `back` starts from farther away, to fly in from.
        private func aim(_ g: Ground, seconds: Double, back: Float = 1) {
            guard let view, let now else { return }
            held = false
            let map = now.paint.map
            var shown = now.fit.isEmpty ? now.frame : now.fit
            if shown.isEmpty { shown = now.area }
            if shown.isEmpty { shown = (map?.lifts.flatMap { [$0.path.first!, $0.path.last!] } ?? []) }
            if shown.count < 2 { shown = map?.trails.flatMap(\.path) ?? [] }
            let points = shown.filter(g.holds).compactMap { MountainModel.position($0, g) }
            guard let low = points.min(by: { $0.y < $1.y }), let high = points.max(by: { $0.y < $1.y }) else { return }
            var dx = high.x - low.x, dz = high.z - low.z
            let run = hypot(dx, dz)
            if run < 1 { (dx, dz) = (0, -1) } else { dx /= run; dz /= run }
            // How far things spread along the way we're looking, and across it.
            let along = points.map { $0.x * dx + $0.z * dz }, across = points.map { $0.x * -dz + $0.z * dx }
            let a = (along.min()! + along.max()!) / 2, b = (across.min()! + across.max()!) / 2
            let center = SCNVector3(a * dx - b * dz, (low.y + high.y) / 2, a * dz + b * dx)
            let shape = view.bounds.height > 0 ? Float(view.bounds.width / view.bounds.height) : 0.5
            let half = tan(Float(20) * .pi / 180), tilt = Float(now.overhead ? 86 : 42) * .pi / 180
            let deep = (along.max()! - along.min()!) * sin(tilt) + (high.y - low.y) * cos(tilt), wide = across.max()! - across.min()!
            // Room for the bars at the top and bottom of a tall screen.
            let picked = !now.fit.isEmpty || !now.frame.isEmpty || !now.area.isEmpty, open = 1 - covered - (covered > 0 ? 0.14 : 0), room: Float = covered > 0 ? (picked ? 1.16 : 1) : shape < 0.7 ? 1.45 : 1.2
            let away = max(1100, max(deep / 2 / (half * open) * room, wide / 2 / (half * shape) * (picked ? 1.55 : 1.12)) + (along.max()! - along.min()!) * 0.2)
            far = away
            if !picked { whole = away }
            go(Pose(at: SIMD3(center.x, center.y, center.z), turn: atan2(dx, -dz), down: tilt, away: away * back), seconds: seconds)
        }

        /// The sheet has moved. Once it stops, what's shown is fitted to the room that's left, unless someone has the map in hand.
        private func settle(_ g: Ground) {
            settling?.cancel()
            settling = Task {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled, !held, let now, now.chase == nil, now.focus == nil else { return }
                aim(g, seconds: 0.7)
            }
        }

        /// The share of the view that a sheet hides. Past a point there's nothing left worth looking at.
        private var covered: Float {
            guard let view, let now, view.bounds.height > 0 else { return 0 }
            return min(0.66, Float(now.inset / view.bounds.height))
        }

        /// Shifts the picture up inside its frame, so the middle of the map is always the middle of what the sheet leaves open.
        /// Doing it in the lens leaves the camera alone, so it keeps up with a finger on the sheet.
        private func bend() {
            guard let view, let eye = view.pointOfView?.camera, view.bounds.height > 0 else { return }
            let goal = covered > 0 ? covered - 0.06 : 0, was = lift ?? goal, next = abs(goal - was) < 0.0008 ? goal : was + (goal - was) * 0.3
            lift = next
            let shape = Float(view.bounds.width / view.bounds.height), f = 1 / tan(Float(20) * .pi / 180), near = Float(eye.zNear), far = Float(eye.zFar)
            var m = SCNMatrix4Identity
            (m.m11, m.m22, m.m33, m.m34) = (f / shape, f, -(far + near) / (far - near), -1)
            (m.m43, m.m44, m.m32) = (-2 * far * near / (far - near), 0, -next)
            guard !SCNMatrix4EqualToMatrix4(m, eye.projectionTransform) else { return }
            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            eye.projectionTransform = m
            SCNTransaction.commit()
        }

        /// Turns until north is up, still looking at the same place.
        func faceNorth() {
            guard var p = pose else { return }
            held = true
            p.turn = 0
            go(p, seconds: 0.6)
        }

        // MARK: Fingers

        weak var doubleTap: UIGestureRecognizer?

        /// Two fingers either tilt the map or do the rest. Which one is settled by how they set off, and holds until one lifts.
        private enum Sort { case unsure, tilt, zoom }
        private struct Hold { var grip: Int, start: Pose, anchor: SIMD3<Float>, sort = Sort.unsure, slack: Float?, away: Float, since: CFTimeInterval, leftover: Bool }
        private var hold: Hold?
        private var wasTwo = false
        /// Where the ground still slides to after a flick, in meters a second.
        private var glide = SIMD3<Float>.zero
        private var trail: [(at: SIMD3<Float>, when: CFTimeInterval)] = []
        /// How far back a ride-along stays. Pinching while it follows changes this.
        private var behind: Float = 1150

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        /// A double tap never starts on a name, or while a line is being drawn, so those answer to the first tap right away.
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard g === doubleTap, let now else { return true }
            return now.draws == false && (now.onName == nil || name(at: touch.location(in: view)) == nil)
        }

        /// Takes the camera out of the hands of whatever was steering it.
        private func seize() {
            held = true
            (flight, chasing, glide) = (nil, nil, .zero)
            settling?.cancel()
            now?.onGrab()
        }

        @objc func handled(_ g: MapHands) {
            guard let now, painted, g.state != .failed else { return }
            if g.state == .ended || g.state == .cancelled {
                if let h = hold, h.sort != .zoom, !h.leftover, CACurrentMediaTime() - h.since > 0.03, g.state == .ended, !UIAccessibility.isReduceMotionEnabled, let a = trail.first, let b = trail.last, b.when - a.when > 0.01, CACurrentMediaTime() - b.when < 0.05 {
                    glide = (b.at - a.at) / Float(b.when - a.when)
                    if let most = pose.map({ $0.away * 2.5 }), simd_length(glide) > most { glide *= most / simd_length(glide) }
                }
                (hold, wasTwo) = (nil, false)
                return
            }
            let points = g.points
            if hold?.grip != g.grip {
                // Riding along, two fingers only change how close it follows. One finger takes over.
                if now.chase == nil || points.count == 1 { seize() }
                guard let p = pose, !g.from.isEmpty else { return }
                let start = now.chase == nil || points.count == 1 ? grounded(p) : p
                trail = []
                hold = Hold(grip: g.grip, start: start, anchor: ground(under: Self.middle(g.from), start) ?? level(under: Self.middle(g.from), start) ?? start.at, slack: nil, away: behind, since: CACurrentMediaTime(), leftover: wasTwo && points.count == 1)
                wasTwo = points.count > 1
            }
            guard var h = hold, let now = self.now else { return }
            defer { hold = h }
            let a = g.from, b = points
            guard a.count == b.count else { return }
            if b.count == 1 {
                // Two fingers never lift together. The one left behind only counts once it clearly sets off on its own.
                if h.leftover {
                    guard CACurrentMediaTime() - h.since > 0.12, hypot(b[0].x - a[0].x, b[0].y - a[0].y) > 14 else { return }
                    h.leftover = false
                    g.again()
                    return
                }
                guard let p = moved(h.start, h.anchor, under: b[0]) else { return }
                put(clear(p))
                note()
                return
            }
            let was = CGVector(dx: a[1].x - a[0].x, dy: a[1].y - a[0].y), new = CGVector(dx: b[1].x - b[0].x, dy: b[1].y - b[0].y)
            let grown = Float(max(20, hypot(new.dx, new.dy)) / max(20, hypot(was.dx, was.dy)))
            if now.chase != nil {
                behind = min(5000, max(350, h.away / grown))
                if let c = now.chase { follow(c, now.ground) }
                return
            }
            var turned = Float(remainder(atan2(new.dy, new.dx) - atan2(was.dy, was.dx), 2 * .pi))
            if h.sort == .unsure {
                let one = CGVector(dx: b[0].x - a[0].x, dy: b[0].y - a[0].y), two = CGVector(dx: b[1].x - a[1].x, dy: b[1].y - a[1].y)
                let together = one.dy * two.dy > 0 && abs(one.dy) > abs(one.dx) * 1.7 && abs(two.dy) > abs(two.dx) * 1.7 && min(abs(one.dy), abs(two.dy)) > 5
                // Side by side and moving as one means tilting. One finger above the other is a pinch.
                if together, abs(was.dx) > abs(was.dy) * 0.8, abs(grown - 1) < 0.12, !now.overhead { h.sort = .tilt }
                else if max(hypot(one.dx, one.dy), hypot(two.dx, two.dy)) > 14 || abs(grown - 1) > 0.06 { h.sort = .zoom }
                else { return }
            }
            if h.sort == .tilt {
                var p = h.start
                p.down = min(1.5, max(0.24, p.down + Float(Self.middle(b).y - Self.middle(a).y) * 0.0065))
                put(clear(p))
                return
            }
            // A pinch is never quite straight, so it takes a real twist before the map turns.
            if h.slack == nil, abs(turned) > 0.14 { h.slack = turned }
            turned = h.slack.map { turned - $0 } ?? 0
            let reach = simd_length(h.start.eye - h.anchor)
            guard let p = moved(orbit(h.start, h.anchor, closer: limited(grown, reach), turned: -turned), h.anchor, under: Self.middle(b)) else { return }
            put(clear(p))
        }

        @objc func zoomedIn(_ g: UITapGestureRecognizer) { zoom(by: 2.2, at: g.location(in: view)) }

        /// Moves in on a spot on the screen, which stays where it is.
        func zoom(by times: Float, at point: CGPoint? = nil) {
            guard let now, let p = pose else { return }
            if now.chase != nil {
                behind = min(5000, max(350, behind / times))
                follow(now.chase!, now.ground)
                return
            }
            seize()
            let start = grounded(p), anchor = point.flatMap { ground(under: $0, start) ?? level(under: $0, start) } ?? start.at
            go(clear(orbit(start, anchor, closer: limited(times, simd_length(start.eye - anchor)), turned: 0)), seconds: 0.35)
        }

        private static func middle(_ p: [CGPoint]) -> CGPoint { CGPoint(x: p.reduce(0) { $0 + $1.x } / CGFloat(max(1, p.count)), y: p.reduce(0) { $0 + $1.y } / CGFloat(max(1, p.count))) }

        /// Near enough to read one trail, far enough to see the whole mountain and what's around it.
        private func limited(_ times: Float, _ reach: Float) -> Float {
            let near = min(reach, 420), most = max(reach, whole * 1.15)
            return reach / min(most, max(near, reach / times))
        }

        /// The camera swung around a spot and brought nearer to it, with that spot staying put on the screen.
        private func orbit(_ p: Pose, _ a: SIMD3<Float>, closer: Float, turned: Float) -> Pose {
            let d = (p.eye - a) / closer, c = cos(turned), s = sin(turned)
            let eye = a + SIMD3(d.x * c - d.z * s, d.y, d.x * s + d.z * c)
            var out = p
            (out.turn, out.away) = (p.turn + turned, p.away / closer)
            out.at = eye - Pose(at: .zero, turn: out.turn, down: out.down, away: out.away).eye
            return out
        }

        /// The camera slid sideways until a spot on the ground is under the finger.
        private func moved(_ p: Pose, _ a: SIMD3<Float>, under finger: CGPoint) -> Pose? {
            guard let ray = ray(finger, p), ray.y < -0.03 else { return nil }
            let hit = p.eye + ray * ((a.y - p.eye.y) / ray.y)
            var out = p, by = a - hit
            by.y = 0
            // Near the horizon a hair's width is a kilometer.
            let most = p.away * 3
            if simd_length(by) > most { by *= most / simd_length(by) }
            out.at += by
            return out
        }

        private func slide(_ p: Pose, by step: SIMD3<Float>) {
            var out = p
            out.at += step
            put(clear(out))
        }

        /// Remembers the last moments of a drag, to tell how fast it was let go.
        private func note() {
            guard let p = pose else { return }
            let t = CACurrentMediaTime()
            trail.append((SIMD3(p.at.x, 0, p.at.z), t))
            trail.removeAll { t - $0.when > 0.09 }
        }

        /// Kept over this mountain and out of the ground.
        private func clear(_ p: Pose) -> Pose {
            guard let g = now?.ground else { return p }
            var out = p
            let x = Float(g.size.wide) * 0.46, z = Float(g.size.deep) * 0.46
            out.at.x = min(x, max(-x, out.at.x))
            out.at.z = min(z, max(-z, out.at.z))
            if let floor = surface(out.eye.x, out.eye.z, g), out.eye.y < floor + 90 { out.at.y += floor + 90 - out.eye.y }
            return out
        }

        /// The way from the camera through a spot on the screen, for the lens `bend` makes.
        private func ray(_ s: CGPoint, _ p: Pose) -> SIMD3<Float>? {
            guard let view, view.bounds.width > 0, view.bounds.height > 0 else { return nil }
            let half = tan(Float(20) * .pi / 180), shape = Float(view.bounds.width / view.bounds.height)
            let x = (Float(s.x / view.bounds.width) * 2 - 1) * half * shape, y = (1 - Float(s.y / view.bounds.height) * 2 - (lift ?? 0)) * half
            let ahead = SIMD3(sin(p.turn) * cos(p.down), -sin(p.down), -cos(p.turn) * cos(p.down)), right = SIMD3(cos(p.turn), 0, sin(p.turn))
            return simd_normalize(ahead + right * x + simd_cross(right, ahead) * y)
        }

        /// Past the edge of the land there's no ground, so this takes the same height as the middle of the view.
        private func level(under s: CGPoint, _ p: Pose) -> SIMD3<Float>? {
            guard let ray = ray(s, p), ray.y < -0.03 else { return nil }
            return p.eye + ray * ((p.at.y - p.eye.y) / ray.y)
        }

        /// Where the ground is under a spot on the screen.
        private func ground(under s: CGPoint, _ p: Pose) -> SIMD3<Float>? { ray(s, p).flatMap { hit(p.eye, $0, upTo: max(12_000, p.away * 3)) } }

        private func hit(_ eye: SIMD3<Float>, _ ray: SIMD3<Float>, upTo most: Float) -> SIMD3<Float>? {
            guard let g = now?.ground else { return nil }
            var before: Float = 0, at: Float = 60
            while at < most {
                let c = eye + ray * at
                if let floor = surface(c.x, c.z, g), c.y <= floor {
                    var (low, high) = (before, at)
                    for _ in 0..<12 {
                        let half = (low + high) / 2, m = eye + ray * half
                        if let f = surface(m.x, m.z, g), m.y <= f { high = half } else { low = half }
                    }
                    return eye + ray * high
                }
                (before, at) = (at, at + max(20, at * 0.02))
            }
            return nil
        }

        /// The same view, said by the spot on the snow in the middle of it, so turning and tilting go around what you're looking at.
        private func grounded(_ p: Pose) -> Pose {
            let ahead = simd_normalize(p.at - p.eye)
            guard let at = hit(p.eye, ahead, upTo: p.away * 3) else { return p }
            var out = p
            (out.at, out.away) = (at, simd_length(at - p.eye))
            return out
        }

        /// Moves closer to a place, still facing the same way.
        private func fly(to c: Coordinate, _ g: Ground, from: Pose? = nil) {
            guard let at = MountainModel.position(c, g), let p = from ?? pose else { return }
            // Someone already closer than this has chosen to be.
            go(Pose(at: SIMD3(at.x, at.y, at.z), turn: p.turn, down: now?.overhead == true ? 1.5 : 0.62, away: min(2080, max(600, p.away))), seconds: 0.9)
        }

        /// Rides behind you, looking the way you're going.
        private func follow(_ c: Chase, _ g: Ground) {
            guard let at = MountainModel.position(c.at, g) else { return }
            var p = Pose(at: SIMD3(at.x, at.y, at.z), turn: Float(c.heading * .pi / 180), down: 0.6, away: behind)
            // Never from inside the hill behind.
            while p.down < 1.3, let floor = surface(p.eye.x, p.eye.z, g), p.eye.y < floor + 160 { p.down += 0.06 }
            if chasing == nil, flight == nil { go(p, seconds: 0.9); return }
            if flight != nil { flight?.to = p } else { chasing = p }
            if c.jump { go(p, seconds: 0.7) }
        }

        private func surface(_ x: Float, _ z: Float, _ g: Ground) -> Float? {
            g.height(g.middle.latitude - Double(z) / Geo.metersPerDegree, g.middle.longitude + Double(x) / g.metersPerDegreeEast).map { Float($0 * MountainModel.stretch) }
        }

        // MARK: Lines

        private func node(_ line: Line, _ g: Ground, order: Int) -> SCNNode {
            let node = SCNNode()
            // The white edge goes down first and leaves no depth behind, so the color always lands on top of it.
            for (half, color, place) in [(line.half * 1.6, UIColor.white, 0), (line.half, line.color, 1)] where place == 1 || line.cased {
                guard let strip = MountainModel.ribbon(line.path, g, half: half, lift: 14, heat: place == 1 ? line.heat : nil, dashed: line.dashed && place == 1) else { continue }
                strip.firstMaterial = Self.flat(place == 1 && line.heat != nil ? UIColor.white : color)
                strip.firstMaterial!.writesToDepthBuffer = false
                strip.firstMaterial!.blendMode = .alpha
                let part = SCNNode(geometry: strip)
                part.renderingOrder = order + place
                node.addChildNode(part)
            }
            return node
        }

        private func redraw(_ next: [Line], _ before: [Line], _ g: Ground) {
            for i in max(next.count, 0)..<max(next.count, drawn.childNodes.count) { _ = i; drawn.childNodes.last?.removeFromParentNode() }
            for (i, line) in next.enumerated() where i >= before.count || before[i] != line || i >= drawn.childNodes.count {
                let new = node(line, g, order: line.heat != nil ? 5 : line.cased ? 3 : 1)
                if i < drawn.childNodes.count { drawn.replaceChildNode(drawn.childNodes[i], with: new) } else { drawn.addChildNode(new) }
            }
        }

        /// The line being drawn, with a dot at each tap.
        private func draw(_ draft: RouteDraft, held: Int?, _ g: Ground) {
            let path = draft.path
            drawing.childNodes.forEach { $0.removeFromParentNode() }
            // Nothing else on the mountain is purple, so the line stands out from trails, lifts and runs.
            drawing.addChildNode(node(Line(path: path, color: Self.planned, half: 14), g, order: 8))
            for (i, c) in draft.points.enumerated() {
                guard let p = MountainModel.position(c, g, lift: 14) else { continue }
                for (size, color) in [(i == held ? 44.0 : 26.0, i == held ? Self.planned : UIColor.white), (i == held ? 26.0 : 18.0, i == held ? UIColor.white : Self.planned)] {
                    let dot = SCNNode(geometry: SCNSphere(radius: size))
                    dot.geometry!.firstMaterial = Self.flat(color)
                    // Without this the white rim hides the purple dot inside it.
                    dot.geometry!.firstMaterial!.writesToDepthBuffer = false
                    dot.position = p
                    dot.renderingOrder = size == 26 && i != held || size == 44 ? 9 : 10
                    drawing.addChildNode(dot)
                }
            }
        }

        static let planned = UIColor(red: 0.49, green: 0.23, blue: 0.93, alpha: 1)

        // MARK: Pins

        private func repin(_ next: [Pin]) {
            guard let view else { return }
            // One that only moved keeps its view, so it slides there instead of blinking.
            var old = pins
            pins = next.map { pin in
                if let i = old.firstIndex(where: { $0.pin.kind == pin.kind && $0.pin.id == pin.id }) { return (pin, old.remove(at: i).view) }
                let badge = PinView(pin.kind)
                view.addSubview(badge)
                badge.arrive()
                return (pin, badge)
            }
            for (_, badge) in old { badge.leave() }
            // The skier stands in front of everything else.
            pins.filter { $0.pin.kind == .you || $0.pin.kind == .riding }.forEach { view.bringSubviewToFront($0.view) }
        }

        // MARK: Names

        private func relabel() {
            labels.forEach { $0.view.removeFromSuperview() }
            labels = []
            guard let view, let now, let map = now.paint.map else { return }
            func add(_ label: UIView, _ pick: Mountain.Pick, _ c: Coordinate, _ weight: Double) {
                guard now.ground.holds(c), let p = MountainModel.position(c, now.ground, lift: 16) else { return }
                label.alpha = 0
                label.isAccessibilityElement = false
                view.insertSubview(label, at: 0)
                labels.append(Name(view: label, at: p, weight: weight, pick: pick))
            }
            func text(_ s: String, _ color: UIColor, bold: Bool = false) -> UIView { HaloLabel(s, color, bold: bold, dark: now.paint.dark) }
            func wanted(_ name: String) -> Bool { now.names?.contains(name) ?? true }
            let ink = now.paint.dark ? UIColor.white : UIColor(white: 0.08, alpha: 1)

            if now.names == nil {
                for (i, peak) in map.spots.filter({ $0.kind == .peak }).sorted(by: { ($0.height ?? 0) > ($1.height ?? 0) }).enumerated() {
                    add(text("▲ " + peak.name, ink, bold: true), .spot(peak.id), peak.place, i == 0 ? 0 : 3.5)
                }
            }
            for item in now.paint.saved where !item.isHidden && !item.path.isEmpty {
                let n = Double(item.path.count), middle = item.shape == .area ? Coordinate(item.path.reduce(0) { $0 + $1.latitude } / n, item.path.reduce(0) { $0 + $1.longitude } / n) : item.path[item.path.count / 2]
                add(SavedLabel(item, dark: now.paint.dark), .saved(item.id), middle, 0.5)
            }
            func length(_ path: [Coordinate]) -> Double { zip(path, path.dropFirst()).reduce(0) { $0 + Geo.distance($1.0.latitude, $1.0.longitude, $1.1.latitude, $1.1.longitude) } }
            // The longest lifts and trails are the ones people steer by, so they get their names first, taking turns.
            let lifts = map.lifts.filter { $0.name.map(wanted) ?? false }.map { ($0, length($0.path)) }.sorted { $0.1 > $1.1 }
            for (i, l) in lifts.enumerated() {
                add(LiftLabel(l.0.name!, state: now.paint.states?[l.0.id], dark: now.paint.dark), .lift(l.0.id), l.0.path[l.0.path.count / 2].between(l.0.path.first!, l.0.path.last!), now.paint.picked.contains(l.0.id) ? -1 : 1 + Double(i) * 0.12)
            }
            // A trail in several pieces gets one name, on its longest.
            let trails = Dictionary(grouping: map.trails.filter { $0.name.map(wanted) ?? false }, by: { $0.name! })
                .map { name, parts in (name, parts.max { length($0.path) < length($1.path) }!, parts.reduce(0) { $0 + length($1.path) }) }
                .sorted { $0.2 > $1.2 }
            for (i, t) in trails.enumerated() {
                let own = MountainModel.trailColor(t.1.difficulty, dark: now.paint.dark), state = now.paint.states?[t.1.id], black = t.1.difficulty.isBlack
                let full = (t.1.number.map { $0 + " " } ?? "") + t.0, picked = now.paint.picked.contains(t.1.id), place = t.1.path[t.1.path.count / 2]
                if let state, state != .open {
                    // Gray, with no word on how hard it is. Still there up close, but never in the way of what's open.
                    add(HaloLabel((state == .closed ? "✕ " : "") + full, UIColor(white: now.paint.dark ? 0.66 : 0.42, alpha: 1), bold: picked, dark: now.paint.dark), .trail(t.0), place, picked ? -1 : 20 + Double(i) * 0.06)
                    continue
                }
                let sign = !black ? "" : t.1.difficulty == .advanced ? "◆ " : "◆◆ "
                add(HaloLabel((state == .open ? "✓ " : "") + sign + full, own, bold: state == .open, dark: now.paint.dark && !black), .trail(t.0), place, picked ? -1 : 1.3 + Double(i) * 0.06)
            }
            labels.sort { $0.weight < $1.weight }
            tick = 0
        }

        /// Keeps names over their spots as the mountain turns. Which ones show is only decided a few times a second,
        /// so they don't flicker.
        @objc private func place() {
            advance()
            bend()
            if let view, let now {
                if let front = view.pointOfView?.presentation.worldFront { now.compass?.turn(to: Double(atan2(front.x, -front.z)) * 180 / .pi) }
                for (pin, badge) in pins {
                    guard painted, let at = MountainModel.position(pin.at, now.ground, lift: 14) else { badge.isHidden = true; continue }
                    let p = view.projectPoint(at)
                    badge.isHidden = p.z >= 1 || p.z <= 0
                    badge.stand(at: CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)))
                    if let way = pin.facing, !badge.isHidden {
                        // A spot a little way ahead, so it points right however the map is turned and tilted.
                        let r = way * .pi / 180, ahead = Coordinate(pin.at.latitude + 60 * cos(r) / Geo.metersPerDegree, pin.at.longitude + 60 * sin(r) / now.ground.metersPerDegreeEast)
                        let flat = view.projectPoint(MountainModel.position(ahead, now.ground, lift: 14).map { SCNVector3($0.x, at.y, $0.z) } ?? at)
                        badge.point(CGFloat(atan2(flat.y - p.y, flat.x - p.x)))
                    } else { badge.point(nil) }
                }
            }
            guard let view, let now, !labels.isEmpty, painted, view.window != nil else { return }
            let choosing = tick % 14 == 0
            tick += 1
            var taken: [CGRect] = []
            let eye = view.pointOfView?.presentation.worldPosition ?? SCNVector3Zero, away = pose?.away ?? far
            let room = Int(min(44, max(9, 13 * pow(far / max(200, away), 1.6))))
            // No names under the clock, the buttons or the sheet.
            let floor = view.bounds.height - (covered > 0 ? now.inset : 0), wide = view.bounds.width
            let open = CGRect(x: 6, y: view.safeAreaInsets.top, width: wide - 12, height: max(0, floor - view.safeAreaInsets.top - (covered > 0 ? 24 : 4)))
            let buttons = covered > 0 ? [CGRect(x: 0, y: floor - 164, width: 72, height: 164), CGRect(x: wide - 72, y: floor - 208, width: 72, height: 208)] + (now.keys > 0 ? [CGRect(x: 72, y: floor - 38 - 42 * CGFloat(now.keys), width: wide - 144, height: 38 + 42 * CGFloat(now.keys))] : [])
                + (now.hasCorner ? [CGRect(x: 0, y: 0, width: 72, height: view.safeAreaInsets.top + 66)] : []) : []
            for l in choosing ? labels.sorted(by: { $0.weight - ($0.shown ? 0.5 : 0) < $1.weight - ($1.shown ? 0.5 : 0) }) : labels.filter(\.shown) {
                let p = view.projectPoint(l.at), size = l.view.bounds.size
                let frame = CGRect(x: CGFloat(p.x) - size.width / 2, y: CGFloat(p.y) - size.height - 3, width: size.width, height: size.height)
                if choosing {
                    let clear = frame.insetBy(dx: -14, dy: -9)
                    let fits = p.z < 1 && p.z > 0 && taken.count < room && open.contains(frame)
                        && !buttons.contains { $0.intersects(frame) }
                        && !taken.contains { $0.intersects(clear) } && !hidden(l.at, from: eye, now.ground)
                    if fits { taken.append(frame) }
                    if fits != l.shown {
                        l.shown = fits
                        UIView.animate(withDuration: 0.2) { l.view.alpha = fits ? 1 : 0 }
                    }
                }
                if l.shown { l.view.center = CGPoint(x: frame.midX, y: frame.midY) }
            }
        }

        /// Whether a ridge is in the way.
        private func hidden(_ p: SCNVector3, from eye: SCNVector3, _ g: Ground) -> Bool {
            (1...22).contains { i in
                let f = Float(i) / 23.5, y = eye.y + (p.y - eye.y) * f
                guard let floor = surface(eye.x + (p.x - eye.x) * f, eye.z + (p.z - eye.z) * f, g) else { return false }
                return floor > y + 12
            }
        }

        private func name(at p: CGPoint) -> Name? { labels.first { $0.shown && $0.view.frame.insetBy(dx: -5, dy: -5).contains(p) } }

        @objc func tapped(_ g: UITapGestureRecognizer) {
            guard let view, let now else { return }
            let finger = g.location(in: view)
            // A dot is small, so anywhere near it counts.
            let dots = now.draft.points.enumerated().compactMap { i, c in
                MountainModel.position(c, now.ground, lift: 14).map { p in (i, hypot(CGFloat(view.projectPoint(p).x) - finger.x, CGFloat(view.projectPoint(p).y) - finger.y)) }
            }
            if !now.moving, let near = dots.min(by: { $0.1 < $1.1 }), near.1 < 20 { now.onPoint(near.0); return }
            if let open = now.onName, let name = name(at: finger) { open(name.pick); return }
            guard let hit = view.hitTest(finger, options: [.rootNode: mountain]).first else { return }
            let p = hit.worldCoordinates, ground = now.ground, eye = view.pointOfView?.presentation.worldPosition ?? p
            let away = Double(hypot(hypot(eye.x - p.x, eye.y - p.y), eye.z - p.z)), wide = Double(view.pointOfView?.camera?.fieldOfView ?? 60) * .pi / 180
            let reach = 20 * 2 * away * tan(wide / 2) / Double(max(1, view.bounds.height))
            now.onTap(Coordinate(ground.middle.latitude - Double(p.z) / Geo.metersPerDegree, ground.middle.longitude + Double(p.x) / ground.metersPerDegreeEast), reach)
        }
    }
}

private extension Coordinate {
    /// Itself, unless a lift is mapped with only its two ends, where this would be one of them.
    func between(_ a: Coordinate, _ b: Coordinate) -> Coordinate {
        self == a || self == b ? Coordinate((a.latitude + b.latitude) / 2, (a.longitude + b.longitude) / 2) : self
    }
}

/// Which way the map is turned, kept apart so only the compass redraws as it spins.
@MainActor @Observable final class Compass {
    private(set) var heading = 0.0
    @ObservationIgnored weak var keeper: MountainView.Keeper?
    func turn(to h: Double) { if abs(h - heading) > 0.5 { heading = h } }
    func faceNorth() { keeper?.faceNorth() }
}

/// A round badge on the mountain. Yours stands on a stem, so it never covers the snow you're on.
private final class PinView: UIView {
    private let kind: MountainView.Pin.Kind
    private let face = UIView(), stem = UIView(), foot = UIView(), beam = CAGradientLayer()

    init(_ kind: MountainView.Pin.Kind) {
        self.kind = kind
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        let (size, color, symbol): (CGFloat, UIColor, String) = switch kind {
        case .you: (36, UIColor(Color.accentColor), "figure.skiing.downhill")
        case .riding: (36, UIColor(Color.accentColor), "cablecar.fill")
        case .start: (20, UIColor(OpenState.open.color), "play.fill")
        case .end: (20, UIColor(Color.riding), "flag.fill")
        case .fast: (20, UIColor(red: 0.93, green: 0.45, blue: 0.05, alpha: 1), "flame.fill")
        case .photo: (28, UIColor(Color.accentColor), "photo.fill")
        }
        let stands = kind == .you || kind == .riding
        if stands {
            stem.backgroundColor = .white
            stem.frame = CGRect(x: -1.5, y: -20, width: 3, height: 18)
            foot.frame = CGRect(x: -5.5, y: -5.5, width: 11, height: 11)
            foot.backgroundColor = color
            foot.layer.cornerRadius = 5.5
            (foot.layer.borderWidth, foot.layer.borderColor) = (2, UIColor.white.cgColor)
            // Bright at your feet and gone a little way out, like a headlamp.
            let reach: CGFloat = 34, fan = UIBezierPath(arcCenter: CGPoint(x: reach, y: reach), radius: reach, startAngle: -.pi / 6, endAngle: .pi / 6, clockwise: true)
            fan.addLine(to: CGPoint(x: reach, y: reach))
            fan.close()
            let shape = CAShapeLayer()
            shape.path = fan.cgPath
            (beam.bounds, beam.position) = (CGRect(x: 0, y: 0, width: reach * 2, height: reach * 2), .zero)
            (beam.type, beam.startPoint, beam.endPoint, beam.locations) = (.radial, CGPoint(x: 0.5, y: 0.5), CGPoint(x: 1, y: 1), [0.15, 1])
            (beam.colors, beam.mask, beam.isHidden) = ([color.cgColor, color.withAlphaComponent(0).cgColor], shape, true)
            layer.addSublayer(beam)
            addSubview(stem)
            addSubview(foot)
        }
        face.frame = CGRect(x: -size / 2, y: stands ? -size - 16 : -size / 2, width: size, height: size)
        face.backgroundColor = color
        face.layer.cornerRadius = size / 2
        (face.layer.borderWidth, face.layer.borderColor) = (stands ? 2.5 : 1.5, UIColor.white.cgColor)
        (face.layer.shadowOpacity, face.layer.shadowRadius, face.layer.shadowOffset) = (0.25, 4, CGSize(width: 0, height: 2))
        let icon = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size * (stands ? 0.5 : 0.46), weight: .bold)))
        icon.tintColor = stands ? UIColor(Color(0xFFFFFF, 0x0B1117)) : .white
        icon.contentMode = .center
        icon.frame = face.bounds
        face.addSubview(icon)
        addSubview(face)
    }
    required init?(coder: NSCoder) { nil }

    func stand(at p: CGPoint) { layer.position = p }
    /// Turns the beam at your feet, or puts it out.
    func point(_ angle: CGFloat?) {
        guard beam.mask != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        beam.isHidden = angle == nil
        if let angle { beam.setAffineTransform(CGAffineTransform(rotationAngle: angle)) }
        CATransaction.commit()
    }

    func arrive() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        (transform, alpha) = (CGAffineTransform(scaleX: 0.2, y: 0.2), 0)
        UIView.animate(withDuration: 0.45, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0) { (self.transform, self.alpha) = (.identity, 1) }
    }
    func leave() { UIView.animate(withDuration: 0.2) { self.alpha = 0 } completion: { _ in self.removeFromSuperview() } }
}

/// Text with an edge the color of snow, so names stay readable over lines of any color.
private final class HaloLabel: UILabel {
    private var edge = UIColor.white

    convenience init(_ s: String, _ color: UIColor, bold: Bool, dark: Bool) {
        self.init(frame: .zero)
        text = s
        textColor = color
        edge = dark ? UIColor(white: 0.06, alpha: 1) : .white
        font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 11.5, weight: bold ? .bold : .semibold), maximumPointSize: 20)
        textAlignment = .center
        sizeToFit()
        bounds = bounds.insetBy(dx: -4, dy: -3)
    }

    override func drawText(in rect: CGRect) {
        guard let c = UIGraphicsGetCurrentContext() else { return }
        let ink = textColor
        c.saveGState()
        c.setLineWidth(4)
        c.setLineJoin(.round)
        c.setTextDrawingMode(.stroke)
        textColor = edge
        super.drawText(in: rect)
        c.restoreGState()
        textColor = ink
        super.drawText(in: rect)
    }
}

/// Something saved: its picture in its color, with the name above.
private final class SavedLabel: UIView {
    convenience init(_ item: SavedItem, dark: Bool) {
        self.init(frame: .zero)
        let color = UIColor(item.ink).resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light))
        let name = HaloLabel(item.name, color, bold: true, dark: dark), size: CGFloat = 24
        let wide = max(size, name.bounds.width), tall = name.bounds.height + size + 1
        bounds = CGRect(x: 0, y: 0, width: wide, height: tall)
        name.center = CGPoint(x: wide / 2, y: name.bounds.height / 2)
        let face = UIImageView(image: UIImage(systemName: item.icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)))
        face.frame = CGRect(x: (wide - size) / 2, y: tall - size, width: size, height: size)
        face.contentMode = .center
        face.tintColor = dark ? UIColor(white: 0.06, alpha: 1) : .white
        face.backgroundColor = color
        face.layer.cornerRadius = size / 2
        (face.layer.borderWidth, face.layer.borderColor) = (1.5, (dark ? UIColor(white: 0.06, alpha: 1) : .white).cgColor)
        addSubview(name)
        addSubview(face)
    }
}

/// Lifts get a solid tag, the way resort maps print them, so they're never mistaken for a black trail.
private final class LiftLabel: UILabel {
    convenience init(_ s: String, state: OpenState?, dark: Bool) {
        self.init(frame: .zero)
        text = state == .open ? "✓ " + s : state == .closed ? "✕ " + s : s
        textColor = dark ? UIColor(white: 0.08, alpha: 1) : .white
        backgroundColor = dark ? UIColor(white: 0.86, alpha: 1) : UIColor(red: 0.17, green: 0.2, blue: 0.25, alpha: 1)
        if let state, state != .open { (backgroundColor, textColor) = (UIColor(white: dark ? 0.3 : 0.78, alpha: 0.92), UIColor(white: dark ? 0.72 : 0.32, alpha: 1)) }
        else if let state { backgroundColor = MountainModel.stateColor(state, dark: dark) }
        font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 10.5, weight: .semibold), maximumPointSize: 18)
        textAlignment = .center
        sizeToFit()
        bounds = bounds.insetBy(dx: -6, dy: -3)
        layer.cornerRadius = 4
        layer.masksToBounds = true
    }
}
