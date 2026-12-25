import Foundation

/// What the snow is probably like underfoot, worked out from the weather and nothing else. Snowmaking, grooming and
/// other skiers change it too, so it's a guess to plan around, never a report.
public struct SnowSurface: Hashable, Sendable {
    public enum Kind: String, Sendable { case icy, firm, soft, wet }

    public var kind: Kind
    /// Where it sits between bare ice (0) and slush (1).
    public var place: Double
    /// The last day before this one that it thawed while the lifts ran.
    public var thaw: SnowDay?
    /// Meters of snow since that thaw, or in all when there was none.
    public var since: Double
    /// Meters over the last two days, this one's night included.
    public var fresh: Double

    /// One for each day of a forecast, in the same order.
    public static func over(_ days: [SnowDay]) -> [SnowSurface] {
        var thaw: SnowDay?, since = 0.0, before = 0.0
        return days.map { d in
            let night = d.overnight?.expected ?? 0, all = d.total?.expected ?? night
            let fresh = before + night, cover = since + night
            let melts = d.callouts.contains(.daytimeThaw)
            let place: Double = if melts {
                // Every degree over freezing makes it wetter, up to about ten.
                min(1, 0.72 + max(0, (d.warmest ?? 1) - 1) * 0.03)
            } else if thaw != nil {
                // It melted and froze. New snow on top hides that, and about 25 cm buries it.
                min(0.6, 0.08 + cover / 0.25 * 0.42 + min(0.1, fresh))
            } else { min(0.66, 0.42 + fresh * 1.6) }
            let kind: Kind = place < 0.2 ? .icy : place < 0.5 ? .firm : place < 0.7 ? .soft : .wet
            let made = SnowSurface(kind: kind, place: place, thaw: thaw, since: cover, fresh: fresh)
            if melts { (thaw, since) = (d, 0) } else { since += all }
            before = all
            return made
        }
    }
}
