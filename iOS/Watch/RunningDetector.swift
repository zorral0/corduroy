import Foundation
import SkiCore

/// Finds lifts and runs as a day goes on without going over the whole day again each time, which would cost the watch battery.
/// Once you're well into a lift, everything before it can't change any more, so it's put aside.
struct RunningDetector {
    private(set) var settled: [Segment] = []
    private var tail: [TrackPoint] = []
    private var open: [Segment] = []

    var segments: [Segment] { settled + open }

    mutating func add(_ p: TrackPoint) { tail.append(p) }

    mutating func look() {
        open = Detector.detect(tail.alongSlope())
        guard let i = open.lastIndex(where: { $0.kind == .lift }), i > 0, open[i].duration > 120, !open[i].inferred,
              open[i - 1].kind == .run else { return }
        // Cut in the lift line, between the end of the run and the start of the ride.
        let cut = (open[i - 1].end + open[i].start) / 2
        settled += open[..<i]
        open.removeFirst(i)
        tail.removeAll { $0.time < cut }
    }
}
