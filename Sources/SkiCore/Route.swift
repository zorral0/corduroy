import Foundation

/// Finds a way across the mountain on its trails and lifts: down the trails, up the lifts, and on foot only where nothing else goes.
public struct TrailRouter: Sendable {
    /// A trail or lift, by its place in the resort's map.
    public enum Stretch: Hashable, Sendable { case trail(Int), lift(Int) }

    /// What a step of the way is on.
    private enum Way: UInt8, Sendable { case easy, black, lift, gap }
    private struct Edge: Sendable { var to: Int32; var cost: Float; var way: Way }

    private var at: [Coordinate] = []
    private var edges: [[Edge]] = []
    /// Points on trails, by a square of ground each, for finding the nearest one.
    private var squares: [Int64: [Int32]] = [:]
    private var liftSquares: [Int64: [Int32]] = [:]
    /// Which trail or lift each point is on.
    private var owner: [Int32] = []
    private var things: [Stretch] = []
    private var east = 1.0

    private static let step = 12.0, square = 40.0

    public init(map: ResortMap, height: (Double, Double) -> Double?) {
        let trails = map.trails.filter { !$0.isArea && $0.path.count > 1 }
        guard let first = trails.first?.path.first else { return }
        east = Geo.metersPerDegree * cos(first.latitude * .pi / 180)
        things = trails.map { .trail($0.id) } + map.lifts.map { .lift($0.id) }
        var ends: [Int32] = []
        func add(_ path: [Coordinate], as id: Int32) -> Range<Int> {
            let start = at.count
            for (a, b) in zip(path, path.dropFirst()) {
                let n = max(1, Int((Geo.distance(a.latitude, a.longitude, b.latitude, b.longitude) / Self.step).rounded()))
                for i in 0..<n { at.append(a.toward(b, Double(i) / Double(n))) }
            }
            at.append(path.last!)
            edges += [[Edge]](repeating: [], count: at.count - start)
            owner += [Int32](repeating: id, count: at.count - start)
            return start..<at.count
        }
        for (k, t) in trails.enumerated() {
            let nodes = add(t.path, as: Int32(k)), hard = [.advanced, .expert, .freeride].contains(t.difficulty)
            ends += [Int32(nodes.lowerBound), Int32(nodes.upperBound - 1)]
            let heights = nodes.map { height(at[$0].latitude, at[$0].longitude) ?? 0 }
            for (i, n) in nodes.dropLast().enumerated() {
                let long = Float(away(at[n], at[n + 1])), drop = heights[i] - heights[i + 1]
                // Down or level is as long as it is. Going up means walking, which nobody does for more than a moment.
                func cost(_ drop: Double) -> Float { long * (drop > -0.6 ? 1 : 9) }
                edges[n].append(Edge(to: Int32(n + 1), cost: cost(drop), way: hard ? .black : .easy))
                edges[n + 1].append(Edge(to: Int32(n), cost: cost(-drop), way: hard ? .black : .easy))
            }
            for n in nodes { squares[key(at[n]), default: []].append(Int32(n)) }
        }
        // Trails meet wherever they come close, which on the map they often do without quite touching.
        for n in at.indices {
            for m in near(at[n], within: 16) where owner[Int(m)] != owner[n] {
                edges[n].append(Edge(to: m, cost: Float(away(at[n], at[Int(m)])) * 2 + 3, way: .gap))
            }
        }
        // One that ends short of the next still leads there.
        for n in ends {
            let own = owner[Int(n)]
            guard let m = near(at[Int(n)], within: 70).filter({ owner[Int($0)] != own }).min(by: { away(at[Int($0)], at[Int(n)]) < away(at[Int($1)], at[Int(n)]) }) else { continue }
            let cost = Float(away(at[Int(n)], at[Int(m)])) * 4 + 10
            edges[Int(n)].append(Edge(to: m, cost: cost, way: .gap))
            edges[Int(m)].append(Edge(to: n, cost: cost, way: .gap))
        }
        for (k, l) in map.lifts.enumerated() where l.path.count > 1 {
            let a = l.path.first!, b = l.path.last!, up = (height(a.latitude, a.longitude) ?? 0) <= (height(b.latitude, b.longitude) ?? 0)
            let nodes = add(up ? l.path : l.path.reversed(), as: Int32(trails.count + k))
            // Waiting and riding count for something, so a lift is only taken when it helps.
            for n in nodes.dropLast() { edges[n].append(Edge(to: Int32(n + 1), cost: Float(away(at[n], at[n + 1])) * 0.7, way: .lift)) }
            for n in nodes { liftSquares[key(at[n]), default: []].append(Int32(n)) }
            for m in near(at[nodes.lowerBound], within: 110) { edges[Int(m)].append(Edge(to: Int32(nodes.lowerBound), cost: Float(away(at[Int(m)], at[nodes.lowerBound])) * 2 + 250, way: .lift)) }
            for m in near(at[nodes.upperBound - 1], within: 110) { edges[nodes.upperBound - 1].append(Edge(to: m, cost: Float(away(at[Int(m)], at[nodes.upperBound - 1])) * 2, way: .gap)) }
        }
    }

    private func away(_ a: Coordinate, _ b: Coordinate) -> Double { Geo.distance(a.latitude, a.longitude, b.latitude, b.longitude) }
    private func key(_ c: Coordinate, _ dx: Int = 0, _ dy: Int = 0) -> Int64 {
        let x = Int64((c.longitude * east / Self.square).rounded(.down)) + Int64(dx), y = Int64((c.latitude * Geo.metersPerDegree / Self.square).rounded(.down)) + Int64(dy)
        return x + y << 32
    }

    private func near(_ c: Coordinate, within reach: Double, lifts: Bool = false) -> [Int32] {
        let r = Int((reach / Self.square).rounded(.up))
        var out: [Int32] = []
        for dx in -r...r { for dy in -r...r { for n in (lifts ? liftSquares : squares)[key(c, dx, dy)] ?? [] where away(c, at[Int(n)]) <= reach { out.append(n) } } }
        return out
    }

    private func nearest(_ c: Coordinate, within reach: Double) -> Int? {
        near(c, within: reach).min { away(c, at[Int($0)]) < away(c, at[Int($1)]) }.map(Int.init)
    }

    /// The closest place on a trail, or nil when none is within reach.
    public func snapped(_ c: Coordinate, within reach: Double = 80) -> Coordinate? { nearest(c, within: reach).map { at[$0] } }

    /// The best way from one place to another, both of them near a trail. Nil when there isn't one.
    public func way(from a: Coordinate, to b: Coordinate, avoidingBlack: Bool = false, within reach: Double = 150) -> [Coordinate]? {
        guard let start = nearest(a, within: reach), let goal = nearest(b, within: reach) else { return nil }
        var cost = [Float](repeating: .infinity, count: at.count), before = [Int32](repeating: -1, count: at.count)
        var heap = Heap()
        cost[start] = 0
        heap.push(0, Int32(start))
        while let (c, n) = heap.pop() {
            if Int(n) == goal { break }
            guard c <= cost[Int(n)] else { continue }
            for e in edges[Int(n)] {
                let next = c + e.cost * (avoidingBlack && e.way == .black ? 12 : 1)
                if next < cost[Int(e.to)] {
                    cost[Int(e.to)] = next
                    before[Int(e.to)] = n
                    heap.push(next, e.to)
                }
            }
        }
        guard cost[goal].isFinite else { return nil }
        var path = [at[goal]], n = goal
        while n != start { n = Int(before[n]); path.append(at[n]) }
        return path.reversed()
    }

    /// The trails and lifts a line runs along, in order. Ones it only crosses are left out.
    public func stretches(of path: [Coordinate]) -> [Stretch] {
        var out: [(owner: Int32, long: Double)] = [], last: Coordinate?
        for (a, b) in zip(path, path.dropFirst()) {
            let n = max(1, Int((away(a, b) / Self.step).rounded()))
            for i in 0..<n {
                let c = a.toward(b, Double(i) / Double(n)), step = last.map { away($0, c) } ?? 0
                last = c
                let trails = near(c, within: 18), lifts = near(c, within: 4, lifts: true)
                // Where two run side by side, it stays with the one it was on.
                if let on = out.last?.owner, lifts.contains(where: { owner[Int($0)] == on }) || (lifts.isEmpty && trails.contains { owner[Int($0)] == on && away(at[Int($0)], c) < 14 }) { out[out.count - 1].long += step; continue }
                guard let n = (lifts.isEmpty ? trails : lifts).min(by: { away(at[Int($0)], c) < away(at[Int($1)], c) }) else { continue }
                out.append((owner[Int(n)], step))
            }
        }
        var kept: [Stretch] = []
        for o in out where o.long >= 60 && kept.last != things[Int(o.owner)] { kept.append(things[Int(o.owner)]) }
        return kept
    }

    private struct Heap {
        private var items: [(Float, Int32)] = []

        mutating func push(_ cost: Float, _ node: Int32) {
            items.append((cost, node))
            var i = items.count - 1
            while i > 0, items[(i - 1) / 2].0 > items[i].0 { items.swapAt(i, (i - 1) / 2); i = (i - 1) / 2 }
        }

        mutating func pop() -> (Float, Int32)? {
            guard let top = items.first else { return nil }
            let last = items.removeLast()
            guard !items.isEmpty else { return top }
            items[0] = last
            var i = 0
            while true {
                var least = i
                for c in [2 * i + 1, 2 * i + 2] where c < items.count && items[c].0 < items[least].0 { least = c }
                guard least != i else { return top }
                items.swapAt(i, least)
                i = least
            }
        }
    }
}

extension Coordinate {
    /// The point part of the way to another one.
    func toward(_ b: Coordinate, _ f: Double) -> Coordinate { Coordinate(latitude + (b.latitude - latitude) * f, longitude + (b.longitude - longitude) * f) }
}

/// A line being drawn from one tap to the next. Each point can still be moved or taken out, and only the parts beside it change.
public struct RouteDraft: Hashable, Sendable {
    /// Finds the way between two places. Without an answer the way is straight.
    public typealias Finder = (Coordinate, Coordinate) -> [Coordinate]?

    public private(set) var points: [Coordinate] = []
    /// The way from each point to the next, both ends included.
    private var ways: [[Coordinate]] = []

    public init() {}

    /// A finished line, with a point to hold on to wherever it bends.
    public init(path: [Coordinate], bend: Double = 30) {
        guard path.count > 1 else { points = path; return }
        let keep = Self.bends(path, bend)
        points = keep.map { path[$0] }
        ways = zip(keep, keep.dropFirst()).map { Array(path[$0...$1]) }
    }

    public var isEmpty: Bool { points.isEmpty }
    public var path: [Coordinate] { ways.isEmpty ? points : ways[0] + ways.dropFirst().flatMap { $0.dropFirst() } }

    private static func way(_ a: Coordinate, _ b: Coordinate, _ find: Finder?) -> [Coordinate] {
        guard let found = find?(a, b), found.count > 1 else { return [a, b] }
        return [a] + (found.first == a ? found.dropFirst() : found[...]).dropLast(found.last == b ? 1 : 0) + [b]
    }

    public mutating func add(_ c: Coordinate, by find: Finder? = nil) {
        if let last = points.last { ways.append(Self.way(last, c, find)) }
        points.append(c)
    }

    public mutating func move(_ i: Int, to c: Coordinate, by find: Finder? = nil) {
        guard points.indices.contains(i) else { return }
        points[i] = c
        if i > 0 { ways[i - 1] = Self.way(points[i - 1], c, find) }
        if i < ways.count { ways[i] = Self.way(c, points[i + 1], find) }
    }

    public mutating func remove(_ i: Int, by find: Finder? = nil) {
        guard points.indices.contains(i) else { return }
        points.remove(at: i)
        if ways.isEmpty { return }
        if i == 0 { ways.removeFirst() } else if i == ways.count { ways.removeLast() } else {
            ways[i - 1] = Self.way(points[i - 1], points[i], find)
            ways.remove(at: i)
        }
    }

    /// Puts a new point halfway along the way to the next one, and says which it is.
    public mutating func split(after i: Int) -> Int? {
        guard ways.indices.contains(i) else { return nil }
        let long = SavedItem(name: "", shape: .route, path: ways[i]).length
        let first = SavedItem.part(of: ways[i], from: 0, to: long / 2), rest = SavedItem.part(of: ways[i], from: long / 2, to: long)
        guard first.count > 1, rest.count > 1 else { return nil }
        points.insert(first.last!, at: i + 1)
        ways.replaceSubrange(i...i, with: [first, [first.last!] + rest.dropFirst()])
        return i + 1
    }

    public mutating func reverse() {
        points.reverse()
        ways = ways.reversed().map { $0.reversed() }
    }

    public mutating func returnTheSameWay() {
        points += points.dropLast().reversed()
        ways += ways.reversed().map { $0.reversed() }
    }

    public mutating func close(by find: Finder? = nil) {
        guard points.count > 2, let first = points.first, points.last != first else { return }
        add(first, by: find)
    }

    /// Meters from the start to a point.
    public func distance(to i: Int) -> Double { ways.prefix(i).reduce(0) { $0 + SavedItem(name: "", shape: .route, path: $1).length } }

    /// The points that matter to a line's shape: leaving one out would move it by more than the tolerance.
    private static func bends(_ path: [Coordinate], _ tolerance: Double) -> [Int] {
        var keep: Set<Int> = [0, path.count - 1], work = [(0, path.count - 1)]
        let across = cos(path[0].latitude * .pi / 180)
        while let (a, b) = work.popLast() {
            guard b - a > 1 else { continue }
            let ax = path[a].longitude * across, ay = path[a].latitude, vx = path[b].longitude * across - ax, vy = path[b].latitude - ay, long = vx * vx + vy * vy
            var worst = (0.0, a)
            for i in (a + 1)..<b {
                let px = path[i].longitude * across - ax, py = path[i].latitude - ay, t = long == 0 ? 0 : min(1, max(0, (px * vx + py * vy) / long))
                let d = hypot(px - t * vx, py - t * vy) * Geo.metersPerDegree
                if d > worst.0 { worst = (d, i) }
            }
            guard worst.0 > tolerance else { continue }
            keep.insert(worst.1)
            work += [(a, worst.1), (worst.1, b)]
        }
        return keep.sorted()
    }
}
