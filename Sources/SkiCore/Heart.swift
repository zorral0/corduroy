import Foundation

/// One heartbeat reading.
public struct HeartReading: Codable, Hashable, Sendable {
    public var time: TimeInterval
    /// Beats per minute.
    public var rate: Double

    public init(time: TimeInterval, rate: Double) {
        self.time = time
        self.rate = rate
    }
}

/// What a Bluetooth heart rate strap sends, in the format every maker shares.
public enum HeartSensor {
    /// Beats per minute, or nil when the strap says it isn't touching skin.
    public static func rate(_ data: Data) -> Double? {
        let bytes = [UInt8](data)
        guard bytes.count >= 2 else { return nil }
        let flags = bytes[0], tellsContact = flags & 0b100 != 0, touches = flags & 0b010 != 0
        if tellsContact, !touches { return nil }
        let rate: Double
        if flags & 1 == 0 { rate = Double(bytes[1]) } else {
            guard bytes.count >= 3 else { return nil }
            rate = Double(UInt16(bytes[1]) | UInt16(bytes[2]) << 8)
        }
        return (25...250).contains(rate) ? rate : nil
    }
}

/// How hard your heart worked, as shares of the fastest it goes.
public enum HeartZone: Int, CaseIterable, Sendable {
    case resting, easy, steady, hard, allOut

    /// Where this one starts, as a share of the highest heart rate.
    public var floor: Double { [0, 0.6, 0.7, 0.8, 0.9][rawValue] }

    public static func of(_ rate: Double, most: Double) -> HeartZone { allCases.last { rate >= $0.floor * most } ?? .resting }

    /// The first and last whole beat in this zone. The lowest has no first and the highest no last.
    public func range(most: Double) -> (from: Int?, to: Int?) {
        let next = HeartZone(rawValue: rawValue + 1)
        return (self == .resting ? nil : Int((floor * most).rounded(.up)), next.map { Int(($0.floor * most).rounded(.up)) - 1 })
    }
}

extension Array where Element == HeartReading {
    /// Readings between two moments. They have to be in order of time.
    public func between(_ start: TimeInterval, _ end: TimeInterval) -> ArraySlice<HeartReading> {
        func first(_ past: (HeartReading) -> Bool) -> Int {
            var low = 0, high = count
            while low < high { let mid = (low + high) / 2; if past(self[mid]) { high = mid } else { low = mid + 1 } }
            return low
        }
        let from = first { $0.time >= start }, to = first { $0.time > end }
        return self[from..<Swift.max(from, to)]
    }

    public func average(_ start: TimeInterval, _ end: TimeInterval) -> Double? {
        let some = between(start, end)
        return some.isEmpty ? nil : some.reduce(0) { $0 + $1.rate } / Double(some.count)
    }
}

/// A day of heart rate, set beside the runs and lifts it belongs to.
public struct HeartDay: Equatable, Sendable {
    public var average, highest: Double
    /// Seconds in each zone.
    public var zones: [HeartZone: TimeInterval]
    public var onRuns, onLifts: Double?
    /// How many beats it slows in the first minute after a run, on average. Nil until a few runs could be measured.
    public var recovery: Double?
    /// The run with the highest average.
    public var hardestRun: Int?

    /// A reading stands for the time until the next one, but not for longer than this.
    private static let longest = 30.0

    public init?(_ readings: [HeartReading], legs: [SkiDay.Leg], most: Double) {
        guard readings.count > 5, most > 0 else { return nil }
        func weighed(_ some: ArraySlice<HeartReading>, _ body: (HeartReading, TimeInterval) -> Void) {
            for i in some.indices {
                let next = i + 1 < some.endIndex ? some[i + 1].time - some[i].time : 1
                body(some[i], Swift.min(Self.longest, Swift.max(0, next)))
            }
        }
        func average(_ kind: Segment.Kind) -> Double? {
            var sum = 0.0, time = 0.0
            for leg in legs where leg.segment.kind == kind && !leg.segment.inferred {
                weighed(readings.between(leg.segment.start, leg.segment.end)) { sum += $0.rate * $1; time += $1 }
            }
            return time > 60 ? sum / time : nil
        }
        var sum = 0.0, time = 0.0, zones: [HeartZone: TimeInterval] = [:]
        weighed(readings[...]) { r, s in
            sum += r.rate * s
            time += s
            zones[.of(r.rate, most: most), default: 0] += s
        }
        guard time > 0 else { return nil }
        self.average = sum / time
        highest = readings.map(\.rate).max() ?? 0
        self.zones = zones
        onRuns = average(.run)
        onLifts = average(.lift)
        let runs = legs.filter { $0.segment.kind == .run }
        let drops = runs.compactMap { leg -> Double? in
            let end = leg.segment.end
            guard let then = readings.average(end - 15, end), let after = readings.average(end + 50, end + 70) else { return nil }
            return then - after
        }
        recovery = drops.count >= 3 ? drops.reduce(0, +) / Double(drops.count) : nil
        hardestRun = runs.compactMap { leg in readings.average(leg.segment.start, leg.segment.end).map { (leg.id, $0) } }.max { $0.1 < $1.1 }?.0
    }
}

extension SkiDay {
    /// Energy burned skiing, on top of what the body uses anyway, in kilocalories. Only an estimate: 6.3 times the energy of sitting still,
    /// from the 2024 Compendium of Physical Activities (19160, moderate effort, active time only).
    public func energy(weight kilograms: Double) -> Double { (6.3 - 1) * kilograms * skiingTime / 3600 }
}
