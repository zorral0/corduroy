import Foundation

/// Reads a list of lifts and trails that someone copied from their resort's own report, in English or French.
///
/// Such a list reads "CHARRON", "OPEN", "TASCHEREAU", "CLOSED", one after the other, with opening hours in between and headings around it.
public enum ReportText {
    /// Nil when the text isn't such a list.
    public static func read(_ text: String, resort: String, now: Date = Date()) -> LiftReport? {
        enum Part { case any, lifts, trails, other }
        var part = Part.any, name: String?
        var lifts: [LiftReport.Item] = [], trails: [LiftReport.Item] = []
        func add(_ name: String, _ state: OpenState) {
            let item = LiftReport.Item(name: name, state: state)
            // The first mention counts. Walkers' trails further down can have the same names.
            if part != .trails, part != .other, !lifts.contains(where: { $0.name == name }) { lifts.append(item) }
            if part != .lifts, part != .other, !trails.contains(where: { $0.name == name }) { trails.append(item) }
        }
        for raw in text.split(whereSeparator: { $0.isNewline || $0 == "\t" }) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines), plain = TrailName.folded(line)
            guard plain.contains(where: \.isLetter), !plain.contains(#/\d{1,2} ?[:h] ?\d{2}/#) else { continue }
            switch plain {
            case "lifts", "remontees", "remontees mecaniques": (part, name) = (.lifts, nil); continue
            case "trails", "pistes": (part, name) = (.trails, nil); continue
            case "activities", "activites": (part, name) = (.other, nil); continue
            default: break
            }
            // "Alpine Touring Only" is a switch above the list. The heading of its own part has more to say.
            if part == .trails, plain.hasPrefix("alpine touring &") || plain.hasPrefix("randonnee alpine") { (part, name) = (.other, nil); continue }
            if let state = state(plain) {
                if let n = name { add(n, state) }
                name = nil
            } else if let cut = line.lastIndex(where: { $0 == " " }), let state = state(TrailName.folded(String(line[line.index(after: cut)...]))), let own = Optional(line[..<cut].trimmingCharacters(in: CharacterSet(charactersIn: " :-–—"))) {
                // "Charron Open", all on one line. "2/4 Open" is a count, and "Show Closed" a switch.
                if own.contains(where: \.isLetter), !["show", "afficher", "voir"].contains(TrailName.folded(own)) { add(own, state) }
                name = nil
            } else { name = line }
        }
        guard lifts.count + trails.count >= 3 else { return nil }
        return LiftReport(resort: resort, lifts: lifts, trails: trails, checked: now, credit: "")
    }

    private static func state(_ plain: String) -> OpenState? {
        switch plain {
        case "open", "ouvert", "ouverte", "ouverts", "ouvertes": .open
        case "closed", "ferme", "fermee", "fermes", "fermees": .closed
        case "hold", "on hold", "en attente", "wind hold": .hold
        case "scheduled", "prevu", "prevue", "a venir": .scheduled
        // Only for lessons, so not for the rest of us.
        case _ where plain.hasPrefix("open ") && plain.hasSuffix(" only"): .closed
        case _ where plain.hasPrefix("ouvert") && plain.contains(" seulement"): .closed
        default: nil
        }
    }
}

extension MountainStatus {
    /// What a copied report says about the names on a map. Whatever it leaves out counts as closed, since reports often list only what's open.
    public static func named(in report: LiftReport, trails: [String], lifts: [String]) -> (trails: Set<String>, lifts: Set<String>) {
        let first = MountainStatus(trails: trails, lifts: lifts, report: report)
        func open(_ lines: [String: Line], _ names: [String], _ items: [LiftReport.Item], isLift: Bool) -> Set<String> {
            var out = Set(lines.filter { $0.value.state == .open }.keys)
            // The report's "Lowell Thomas" is both "Lowell Thomas Haut" and "Lowell Thomas Bas", unless it lists those too.
            let whole = Dictionary(items.map { (TrailName($0.name, isLift: isLift).words, $0.state) }, uniquingKeysWith: { a, b in a == b ? a : .unknown })
            for name in Set(names) where lines[name] == nil {
                let words = TrailName(name, isLift: isLift).words
                for half in [" upper", " lower"] where words.hasSuffix(half) && whole[String(words.dropLast(half.count))] == .open { out.insert(name) }
            }
            return out
        }
        return (open(first.trails, trails, report.trails ?? [], isLift: false), open(first.lifts, lifts, report.lifts, isLift: true))
    }
}
