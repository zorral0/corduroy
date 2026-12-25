import UIKit

/// One or two fingers on the map, told as a single gesture. Lifting or adding a finger carries on from there instead of ending it.
final class MapHands: UIGestureRecognizer {
    private(set) var fingers: [UITouch] = []
    /// Where each finger was when this many of them came down.
    private(set) var from: [CGPoint] = []
    /// Changes with every finger that comes or goes, so whoever's listening knows to start over.
    private(set) var grip = 0

    /// Two fingers came down and up again without going anywhere.
    var onTwoTap: () -> Void = {}
    private var most = 0
    private var start: TimeInterval = 0

    var points: [CGPoint] { fingers.map { $0.location(in: view) } }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if fingers.isEmpty { start = event.timestamp }
        for t in touches { if fingers.count < 2 { fingers.append(t) } else { ignore(t, for: event) } }
        most = max(most, fingers.count)
        regrip()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard state == .possible else { state = .changed; return }
        // A finger that only rolls a little is a tap.
        let far = zip(points, from).map { hypot($0.x - $1.x, $0.y - $1.y) }.max() ?? 0
        if far > (fingers.count > 1 ? 5 : 8) { regrip(); state = .began }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches, .ended, event) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches, .cancelled, event) }

    private func lift(_ touches: Set<UITouch>, _ end: State, _ event: UIEvent) {
        fingers.removeAll(where: touches.contains)
        if fingers.isEmpty {
            if state == .possible, end == .ended, most == 2, event.timestamp - start < 0.4 { onTwoTap() }
            state = state == .possible ? .failed : end
            return
        }
        regrip()
        if state != .possible { state = .changed }
    }

    /// Starts over from where the fingers are now.
    func again() { regrip() }

    private func regrip() {
        from = points
        grip += 1
    }

    override func reset() {
        super.reset()
        (fingers, from, most) = ([], [], 0)
    }
}
