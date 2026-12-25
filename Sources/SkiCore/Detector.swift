import Foundation

/// Splits a day's GPS track into lifts, runs and climbs on foot.
///
/// It looks at how fast the phone is rising or falling and how fast it moves over the ground, then picks
/// the most likely story for the whole day at once (a hidden Markov model), so one bad reading can't
/// start a run. The numbers below describe lifts and skiing in general. They aren't fitted to one day.
public enum Detector {
    /// Seconds between the evenly spaced samples the track is turned into.
    static let step = 5.0
    /// Vertical speed is measured over this many samples either side.
    static let reach = 3
    /// Longer than this without a reading and the phone is taken to have been off.
    static let longGap = 300.0
    static let smallestLift = 15.0
    static let smallestRun = 15.0
    /// Hiking for turns is more than a flight of stairs back to the room.
    static let smallestClimb = 30.0
    /// Meters per second gained or lost each second. Hard braking on skis is about 6.
    static let hardestPush = 7.0

    enum State: Int, CaseIterable { case still, run, lift, climb }

    struct Sample {
        var time, latitude, longitude, altitude: Double
        var rise = 0.0
        /// Ground covered per second, following the path.
        var pace = 0.0
        /// The same, but in a straight line, so GPS wobble while standing still comes to almost nothing.
        var drift = 0.0
    }

    public static func detect(_ track: [TrackPoint]) -> [Segment] {
        let points = clean(track)
        guard points.count > 2 else { return [] }

        // Each stretch between long gaps is worked out by itself.
        var stretches: [[TrackPoint]] = [[points[0]]]
        for (a, b) in zip(points, points.dropFirst()) {
            if b.time - a.time > longGap { stretches.append([b]) } else { stretches[stretches.count - 1].append(b) }
        }

        var found: [Segment] = []
        for (i, stretch) in stretches.enumerated() {
            if i > 0, let before = stretches[i - 1].last, let after = stretch.first,
               let ride = missedLift(from: before, to: after) {
                found.append(ride)
            }
            found += segments(in: stretch)
        }
        return found
    }

    /// Drops readings that can't be right.
    static func clean(_ track: [TrackPoint]) -> [TrackPoint] {
        var kept: [TrackPoint] = []
        for p in track.sorted(by: { $0.time < $1.time }) {
            guard p.horizontalAccuracy >= 0, p.horizontalAccuracy <= 50, p.altitude.isFinite,
                  p.latitude.isFinite, p.longitude.isFinite else { continue }
            if let last = kept.last {
                let gap = p.time - last.time
                // Faster than 60 m/s (216 km/h) is a GPS jump, not a skier.
                if gap < 0.5 || Geo.distance(last, p) / gap > 60 { continue }
            }
            kept.append(p)
        }
        return kept
    }

    /// The phone was off at the bottom and came back on higher up, so something carried it there.
    static func missedLift(from a: TrackPoint, to b: TrackPoint) -> Segment? {
        let climb = b.altitude - a.altitude
        guard climb > 60 else { return nil }
        return Segment(kind: .lift, start: a.time, end: b.time, vertical: climb, distance: Geo.distance(a, b),
                       topSpeed: 0, movingTime: 0, inferred: true)
    }

    // MARK: One unbroken stretch

    static func segments(in points: [TrackPoint]) -> [Segment] {
        let samples = resample(points)
        guard samples.count > reach * 2 else { return [] }
        var spans = spans(of: likeliestStates(samples))
        spans = joinStoppedLifts(spans, samples)
        spans = dropSmall(spans, samples)
        spans = trimLifts(spans, samples)
        spans = joinRuns(spans)
        spans = includeGlide(spans, samples)
        return spans.compactMap { segment($0, samples, points) }
    }

    /// Evenly spaced samples, with altitude smoothed and speeds measured over about 30 seconds.
    static func resample(_ points: [TrackPoint]) -> [Sample] {
        guard let first = points.first, let last = points.last, last.time - first.time > step else { return [] }
        var raw: [Sample] = []
        var j = 0
        var t = first.time
        while t <= last.time {
            while j + 1 < points.count - 1, points[j + 1].time < t { j += 1 }
            let a = points[j], b = points[min(j + 1, points.count - 1)]
            let f = b.time > a.time ? min(1, max(0, (t - a.time) / (b.time - a.time))) : 0
            raw.append(Sample(time: t, latitude: a.latitude + (b.latitude - a.latitude) * f,
                              longitude: a.longitude + (b.longitude - a.longitude) * f,
                              altitude: a.altitude + (b.altitude - a.altitude) * f))
            t += step
        }
        var out = raw
        for i in raw.indices {
            let near = raw[max(0, i - 1)...min(raw.count - 1, i + 1)]
            out[i].altitude = near.reduce(0) { $0 + $1.altitude } / Double(near.count)
        }
        for i in out.indices {
            let lo = max(0, i - reach), hi = min(out.count - 1, i + reach)
            let seconds = out[hi].time - out[lo].time
            guard seconds > 0 else { continue }
            out[i].rise = (out[hi].altitude - out[lo].altitude) / seconds
            var path = 0.0
            for k in lo..<hi {
                path += Geo.distance(out[k].latitude, out[k].longitude, out[k + 1].latitude, out[k + 1].longitude)
            }
            out[i].pace = path / seconds
            out[i].drift = Geo.distance(out[lo].latitude, out[lo].longitude, out[hi].latitude, out[hi].longitude) / seconds
        }
        return out
    }

    /// How well a sample fits each state, as a log likelihood.
    static func fit(_ s: Sample, _ state: State) -> Double {
        func bell(_ x: Double, _ middle: Double, _ width: Double) -> Double {
            // The floor keeps one odd reading from ruling a state out.
            max(-8, -0.5 * pow((x - middle) / width, 2) - log(width))
        }
        switch state {
        case .still: return bell(s.rise, 0, 0.12) + bell(s.pace, 0.2, 0.6)
        case .run:
            // Fast on the flat still counts as skiing. Going up fast doesn't.
            let falling = s.rise > 0 ? bell(s.rise, -0.2, 0.25) : bell(max(s.rise, -2), -1.6, 1.2)
            return falling + bell(min(s.pace, 9), 8, 3.5)
        case .lift: return bell(min(s.rise, 1.4), 1.2, 0.5) + bell(s.pace, 4, 2)
        case .climb: return bell(s.rise, 0.2, 0.12) + bell(s.pace, 0.9, 0.4)
        }
    }

    /// Chance of moving from one state to another within one sample.
    static func change(_ a: State, _ b: State) -> Double {
        switch (a, b) {
        case _ where a == b: return 0.96
        case (.run, .lift), (.climb, .lift), (.lift, .climb): return 0.004
        default: return 0.015
        }
    }

    static func likeliestStates(_ samples: [Sample]) -> [State] {
        let all = State.allCases
        var score = all.map { fit(samples[0], $0) }
        var cameFrom: [[Int]] = []
        for s in samples.dropFirst() {
            var next = [Double](repeating: 0, count: all.count)
            var from = [Int](repeating: 0, count: all.count)
            for b in all {
                var best = -Double.infinity
                for a in all {
                    let v = score[a.rawValue] + log(change(a, b))
                    if v > best { best = v; from[b.rawValue] = a.rawValue }
                }
                next[b.rawValue] = best + fit(s, b)
            }
            score = next
            cameFrom.append(from)
        }
        var state = score.indices.max { score[$0] < score[$1] } ?? 0
        var path = [State(rawValue: state)!]
        for from in cameFrom.reversed() {
            state = from[state]
            path.append(State(rawValue: state)!)
        }
        return path.reversed()
    }

    // MARK: Tidying up

    struct Span { var state: State; var first: Int; var last: Int }

    static func spans(of states: [State]) -> [Span] {
        var out: [Span] = []
        for (i, s) in states.enumerated() {
            if let l = out.last, l.state == s { out[out.count - 1].last = i } else { out.append(Span(state: s, first: i, last: i)) }
        }
        return out
    }

    /// A chair that stops for a while and carries on in the same direction is one ride.
    static func joinStoppedLifts(_ spans: [Span], _ s: [Sample]) -> [Span] {
        var out: [Span] = []
        for span in spans {
            if span.state == .lift, let i = out.lastIndex(where: { $0.state == .lift }),
               out[(i + 1)...].allSatisfy({ $0.state == .still || $0.state == .climb }),
               s[span.first].time - s[out[i].last].time < 1200 {
                let a = out[i]
                // Chairs also creep along while they're "stopped", so staying put isn't the test. Being on
                // one straight line from the bottom of the first part to the top of the second is.
                let hang = Geo.distance(s[a.last].latitude, s[a.last].longitude, s[span.first].latitude, s[span.first].longitude)
                let sag = s[a.last].altitude - s[span.first].altitude
                if hang < 300, sag < 10, isStraight(s[a.first...span.last]) {
                    out.removeSubrange((i + 1)...)
                    out[i].last = span.last
                    continue
                }
            }
            out.append(span)
        }
        return out
    }

    /// Whether every sample is within 25 m of the straight line between the ends.
    static func isStraight(_ part: ArraySlice<Sample>) -> Bool {
        guard let a = part.first, let b = part.last else { return false }
        let across = cos(a.latitude * .pi / 180)
        let x = (b.longitude - a.longitude) * across, y = b.latitude - a.latitude
        let length = (x * x + y * y).squareRoot()
        guard length > 0 else { return false }
        return part.allSatisfy { p in
            let px = (p.longitude - a.longitude) * across, py = p.latitude - a.latitude
            return abs(px * y - py * x) / length * Geo.metersPerDegree < 25
        }
    }

    /// Too little up or down to be a real ride or run. Altitude drifts by several meters indoors, so a
    /// piece of a run has to cover ground too.
    static func dropSmall(_ spans: [Span], _ s: [Sample]) -> [Span] {
        spans.filter { span in
            let a = s[span.first], b = s[span.last]
            let change = b.altitude - a.altitude
            let ground = Geo.distance(a.latitude, a.longitude, b.latitude, b.longitude)
            switch span.state {
            case .lift: return change >= smallestLift
            case .run:
                // The drive home goes down too. Nobody averages over 72 km/h down a whole run, stops and turns included.
                let long = b.time - a.time, pace = s[span.first...span.last].reduce(0) { $0 + $1.pace } / Double(span.last - span.first + 1)
                return -change >= 5 && ground >= 50 && !(long > 60 && pace > 20)
            case .climb: return change >= smallestClimb
            case .still: return false
            }
        }
    }

    /// A lift is over at the top of it. Speeds are measured over half a minute, so it seems to go on while you slide off the ramp.
    static func trimLifts(_ spans: [Span], _ s: [Sample]) -> [Span] {
        spans.map { span in
            guard span.state == .lift, let high = s[span.first...span.last].map(\.altitude).max() else { return span }
            var out = span
            // Only the end: a chair that rises over a hump early on still has the rest of the way to go.
            while out.last - out.first > 2, span.last - out.last < reach * 2, s[out.last - 1].altitude >= high - 2 { out.last -= 1 }
            return out
        }
    }

    /// Runs often begin with a flat glide away from the lift. Take the start back to where that began.
    static func includeGlide(_ spans: [Span], _ s: [Sample]) -> [Span] {
        var out = spans
        for i in out.indices where out[i].state == .run {
            let earliest = i > 0 ? out[i - 1].last + 1 : 0
            var at = out[i].first, start = at, pause = 0.0
            while at > earliest, pause <= 30 {
                at -= 1
                if s[at].drift > 0.8 { start = at; pause = 0 } else { pause += step }
            }
            out[i].first = start
        }
        return out
    }

    /// Everything skied between two lifts is one run, however many times you stopped.
    static func joinRuns(_ spans: [Span]) -> [Span] {
        var out: [Span] = []
        for span in spans {
            if span.state == .run, let l = out.last, l.state == .run { out[out.count - 1].last = span.last } else { out.append(span) }
        }
        return out
    }

    static func segment(_ span: Span, _ s: [Sample], _ points: [TrackPoint]) -> Segment? {
        let kind: Segment.Kind
        switch span.state {
        case .lift: kind = .lift
        case .run: kind = .run
        case .climb: kind = .climb
        case .still: return nil
        }
        let part = s[span.first...span.last]
        let heights = part.map(\.altitude)
        guard let high = heights.max(), let low = heights.min() else { return nil }
        if kind == .run, high - low < smallestRun { return nil }

        let start = part.first!.time, end = part.last!.time
        let inside = points.filter { $0.time >= start && $0.time <= end }
        let (distance, moving) = ground(inside, s)
        return Segment(kind: kind, start: start, end: end, vertical: high - low, distance: distance,
                       topSpeed: topSpeed(inside), movingTime: moving)
    }

    /// Meters covered and seconds spent moving. GPS wanders while you stand still, so only ground covered while really going somewhere counts.
    private static func ground(_ inside: [TrackPoint], _ s: [Sample]) -> (distance: Double, moving: Double) {
        var distance = 0.0, moving = 0.0
        for (a, b) in zip(inside, inside.dropFirst()) {
            let i = min(s.count - 1, max(0, Int(((a.time + b.time) / 2 - s[0].time) / step)))
            guard s[i].drift > 0.8 else { continue }
            let far = Geo.distance(a, b), seconds = b.time - a.time
            distance += far
            // Slower than a walk is waiting for someone, even in the middle of a run.
            if max(a.speed ?? 0, b.speed ?? 0, a.speed == nil && b.speed == nil ? far / max(0.1, seconds) : 0) > 1.4 { moving += seconds }
        }
        return (distance, moving)
    }

    /// A stretch someone picked out by hand, measured the same way as the ones found by themselves.
    static func measure(_ kind: Segment.Kind, from start: TimeInterval, to end: TimeInterval, in track: [TrackPoint]) -> Segment {
        // A little either side, so speeds at the ends aren't measured against a wall.
        let points = clean(track.filter { $0.time >= start - 30 && $0.time <= end + 30 })
        let inside = points.filter { $0.time >= start && $0.time <= end }, s = resample(points)
        let heights = s.filter { $0.time >= start - step && $0.time <= end + step }.map(\.altitude)
        let (distance, moving) = s.isEmpty ? (0, 0) : ground(inside, s)
        return Segment(kind: kind, start: start, end: end, vertical: (heights.max() ?? 0) - (heights.min() ?? 0),
                       distance: distance, topSpeed: topSpeed(inside), movingTime: moving)
    }

    /// The fastest reading that a skier could really have reached. A GPS spike jumps up and back faster
    /// than anyone can speed up or brake.
    static func topSpeed(_ points: [TrackPoint]) -> Double {
        let good = points.filter { $0.horizontalAccuracy <= 15 && $0.speed != nil }
        var best = 0.0
        for i in good.indices {
            let v = good[i].speed!
            guard v > best else { continue }
            let near = [i - 1, i + 1].filter(good.indices.contains)
            let believable = near.allSatisfy { k in
                v - good[k].speed! <= hardestPush * max(1, abs(good[k].time - good[i].time))
            }
            if believable, !near.isEmpty { best = v }
        }
        return best
    }
}
