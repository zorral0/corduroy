import Foundation
import SkiCore

// Prints what our detector makes of a Slopes export, beside what Slopes made of it.
if CommandLine.arguments.count == 7, CommandLine.arguments[1] == "fetch" {
    // skiday fetch <south> <west> <north> <east> <file>: saves a resort's map, to ship with the app.
    let box = CommandLine.arguments[2...5].compactMap(Double.init)
    let (map, data) = try await ResortMap.fetch(south: box[0], west: box[1], north: box[2], east: box[3])
    guard !map.trails.isEmpty else { print("No trails there"); exit(1) }
    try data.write(to: URL(fileURLWithPath: CommandLine.arguments[6]))
    print(map.name ?? "No name", map.trails.count, "trail pieces,", map.lifts.count, "lifts,", Dictionary(grouping: map.spots, by: \.kind.rawValue).mapValues(\.count))
    exit(0)
}
if CommandLine.arguments.count == 6, CommandLine.arguments[1] == "cover" {
    // skiday cover <south> <west> <north> <east>: prints the forest and lakes as text.
    let v = CommandLine.arguments[2...5].compactMap(Double.init)
    let cover = try await LandCoverLoader(cache: .temporaryDirectory.appending(path: "cover")).cover(for: GeoBox(south: v[0], west: v[1], north: v[2], east: v[3]))
    for r in 0..<30 {
        print((0..<90).map { c in
            let lat = v[2] - (v[2] - v[0]) * (Double(r) + 0.5) / 30, lon = v[1] + (v[3] - v[1]) * (Double(c) + 0.5) / 90
            switch cover.kind(latitude: lat, longitude: lon) { case .forest: return "#"; case .water: return "~"; case .built: return "+"; case .open: return "." }
        }.joined())
    }
    exit(0)
}
if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "heights" {
    // skiday heights <track.csv> <terrain cache>: prints each reading's time, height and the height of the ground there.
    let track = SlopesFile.points(try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
    let box = GeoBox(south: track.map(\.latitude).min()! - 0.002, west: track.map(\.longitude).min()! - 0.002, north: track.map(\.latitude).max()! + 0.002, east: track.map(\.longitude).max()! + 0.002)
    let ground = try await TerrainLoader(cache: URL(fileURLWithPath: CommandLine.arguments[3])).grid(for: box, resolution: 5)
    for p in track { print(p.time, p.altitude, ground.height(latitude: p.latitude, longitude: p.longitude) ?? .nan) }
    exit(0)
}
if CommandLine.arguments.count == 6, CommandLine.arguments[1] == "remake" {
    // skiday remake <day folder> <file.slopes> <resort.json> <new folder>: measures a saved day again, with the heights the phone
    // gave another app that recorded the same day. Everything else about the day stays.
    let from = URL(fileURLWithPath: CommandLine.arguments[2]), to = URL(fileURLWithPath: CommandLine.arguments[5])
    let old = try JSONDecoder().decode(SkiDay.self, from: Data(contentsOf: from.appending(path: "day.json")))
    var track = SlopesFile.points(try Data(contentsOf: from.appending(path: "track.csv")))
    let theirs = try SlopesFile(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3])).raw
    var j = 0
    for i in track.indices {
        while j + 2 < theirs.count, theirs[j + 1].time < track[i].time { j += 1 }
        let a = theirs[j], b = theirs[j + 1], f = min(1, max(0, (track[i].time - a.time) / max(0.001, b.time - a.time)))
        track[i].altitude = a.altitude + (b.altitude - a.altitude) * f
    }
    track = track.alongSlope()
    var new = SkiDay(id: old.id, resort: old.resort, track: track, secondsFromGMT: old.secondsFromGMT, map: try ResortMap(overpass: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[4]))))
    (new.notes, new.gear) = (old.notes, old.gear)
    try DayStore(folder: to).save(new, track: track)
    print(new.runs.count, "runs", Int(new.vertical), "m", Int(new.distance), "m", String(format: "%.1f km/h", new.topSpeed * 3.6))
    exit(0)
}
guard CommandLine.arguments.count > 1 else {
    print("Usage: skiday <file.slopes> [resort.json], or skiday fetch <south> <west> <north> <east> <file>")
    exit(1)
}
let day = try SlopesFile(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let ours = Detector.detect(day.raw.alongSlope())

let clock = DateFormatter()
clock.dateFormat = "HH:mm:ss"
func time(_ t: TimeInterval) -> String { clock.string(from: Date(timeIntervalSince1970: t)) }
func line(_ s: Segment) -> String {
    let kind = s.kind.rawValue.padding(toLength: 5, withPad: " ", startingAt: 0)
    return "\(kind) \(time(s.start))-\(time(s.end))  "
        + String(format: "%4.0f m  %4.1f km  %3.0f km/h", s.vertical, s.distance / 1000, s.topSpeed * 3.6)
}

print(day.resort, "-", day.raw.count, "readings")
var unmatched = day.segments
for s in ours {
    // The Slopes segment of the same kind that overlaps this one most.
    let best = unmatched.indices
        .filter { unmatched[$0].kind == s.kind }
        .map { ($0, min(unmatched[$0].end, s.end) - max(unmatched[$0].start, s.start)) }
        .filter { $0.1 > 0 }
        .max { $0.1 < $1.1 }
    if let best {
        let theirs = unmatched.remove(at: best.0)
        print(line(s), " | Slopes", line(theirs).dropFirst(6),
              String(format: " start %+.0f s, end %+.0f s", s.start - theirs.start, s.end - theirs.end))
    } else {
        print(line(s), s.inferred ? " | not in Slopes (phone was off)" : " | not in Slopes")
    }
}
for s in unmatched { print("MISSED", line(s)) }

func total(_ all: [Segment], _ kind: Segment.Kind) -> String {
    let some = all.filter { $0.kind == kind }
    return "\(some.count) \(kind.rawValue)s, " + String(format: "%.0f m", some.reduce(0) { $0 + $1.vertical })
}
// With a resort map as well, name everything.
if CommandLine.arguments.count > 2 {
    let map = try ResortMap(overpass: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
    let matcher = TrailMatcher(map)
    print("\nNamed from \(map.trails.count) trail pieces and \(map.lifts.count) lifts")
    for s in ours {
        let name = s.kind == .lift
            ? (s.inferred ? "(phone was off)" : matcher.lift(for: s, in: day.raw)?.name ?? "unknown lift")
            : matcher.trails(for: s, in: day.raw).map { "\($0.name) \(Int($0.share * 100))%" }.joined(separator: " > ")
        print(s.kind.rawValue, time(s.start), name)
    }
    print()
}
print("Ours:  ", total(ours, .run), "/", total(ours, .lift))
print("Slopes:", total(day.segments, .run), "/", total(day.segments, .lift))

// Which runs went the same way, and who won.
let tracks = ours.filter { $0.kind == .run }.map { s in day.raw.filter { $0.time >= s.start && $0.time <= s.end } }
for i in tracks.indices {
    for j in tracks.indices where j > i {
        if let race = RunRace(tracks[i], tracks[j]) {
            print(String(format: "Run %d and run %d went the same way (%.0f%%): run %d finished %+.0f s", i + 1, j + 1, race.shared * 100, j + 1, race.finish))
        }
    }
}
