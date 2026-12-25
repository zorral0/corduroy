import Foundation

/// Picks the best height there is: the phone's own when it's sure of it, or the pressure sensor to get through a gap.
///
/// iOS already mixes the pressure sensor into a good GPS height and allows for the weather. The bare sensor doesn't:
/// measured against the ground on a December day at Tremblant it read 4% too much, because cold air is denser, and came about
/// five seconds late. So it's only used while GPS is unsure, and only after learning how far off it is.
public struct AltitudeBlend: Sendable {
    /// A GPS height said to be right to within this many meters is taken as it is.
    static let sure = 10.0
    /// Meters up or down that it takes to learn how far off the sensor is.
    static let enough = 80.0

    private struct Mark { var gps, relative: Double }
    /// The last time both were known, and where learning last began.
    private var last: Mark?
    private var from: Mark?
    private var scale = 1.0

    public init() {}

    /// - Parameter relative: meters up or down since the sensor started, or nil on a phone without one.
    public mutating func altitude(gps: Double, accuracy: Double, relative: Double?) -> Double {
        guard let relative else { return gps }
        let now = Mark(gps: gps, relative: relative)
        guard (accuracy <= 0 || accuracy > Self.sure), let last else {
            last = now
            if let start = from, abs(relative - start.relative) >= Self.enough {
                scale = min(1.05, max(0.85, (gps - start.gps) / (relative - start.relative)))
                from = now
            } else if from == nil { from = now }
            return gps
        }
        // Whatever is learned across a gap would be learned from a guess.
        from = nil
        return last.gps + (relative - last.relative) * scale
    }
}
