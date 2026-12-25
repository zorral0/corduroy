import SceneKit
import SkiCore
import SwiftUI

/// A patch of ground: how high it is, and what grows on it.
struct Ground: Sendable {
    var name = ""
    var south, west, north, east: Double
    var cover: LandCover?
    /// Meters above sea level, or nil outside the patch.
    var height: @Sendable (Double, Double) -> Double?

    var middle: Coordinate { Coordinate((south + north) / 2, (west + east) / 2) }
    var metersPerDegreeEast: Double { Geo.metersPerDegree * cos(middle.latitude * .pi / 180) }
    /// Size in meters, west to east and north to south.
    var size: (wide: Double, deep: Double) { ((east - west) * metersPerDegreeEast, (north - south) * Geo.metersPerDegree) }
    func holds(_ c: Coordinate) -> Bool { c.latitude > south && c.latitude < north && c.longitude > west && c.longitude < east }
}

/// Loads everything the 3D mountain needs, and keeps the last few in memory so going back is instant.
actor MountainStore {
    struct Loaded: Sendable { var map: ResortMap; var terrain: Terrain; var ground: Ground }
    enum Problem: Error { case noMap, noTrails, noGround }

    /// How far the land goes on past the last trail. The outer part fades into the sky.
    static let margin = 1500.0
    /// Terrain and forest that come with the app, put where fetched ones go, so home needs no signal even the first time.
    static func unpack() {
        let files = FileManager.default
        guard let from = Bundle.main.resourceURL?.appending(path: "Data/Offline"), let all = files.enumerator(atPath: from.path) else { return }
        for case let name as String in all where all.fileAttributes?[.type] as? FileAttributeType == .typeRegular {
            let to = URL.applicationSupportDirectory.appending(path: name)
            guard !files.fileExists(atPath: to.path) else { continue }
            try? files.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? files.copyItem(at: from.appending(path: name), to: to)
        }
    }
    private var kept: [Loaded] = []

    func load(_ c: Coordinate, library: ResortLibrary) async throws -> Loaded {
        if let k = kept.first(where: { $0.ground.holds(c) }) { return k }
        guard let map = await library.map(near: c) else { throw Problem.noMap }
        let all = map.trails.flatMap(\.path) + map.lifts.flatMap(\.path)
        guard let south = all.map(\.latitude).min(), let north = all.map(\.latitude).max(),
              let west = all.map(\.longitude).min(), let east = all.map(\.longitude).max() else { throw Problem.noTrails }
        let box = GeoBox(south: south, west: west, north: north, east: east).grown(by: Self.margin)
        Self.unpack()
        async let trees = try? LandCoverLoader(cache: .applicationSupportDirectory.appending(path: "Land")).cover(for: box.grown(by: 100))
        guard let land = try? await TerrainLoader(cache: .applicationSupportDirectory.appending(path: "Terrain")).terrain(for: box) else { throw Problem.noGround }
        let grid = land.detail, b = grid.bounds
        let ground = Ground(name: map.name ?? "", south: b.south, west: b.west, north: b.north, east: b.east, cover: await trees) {
            grid.height(latitude: $0, longitude: $1)
        }
        let loaded = Loaded(map: map, terrain: land, ground: ground)
        kept = [loaded] + kept.prefix(1)
        return loaded
    }
}

/// Builds the pieces of the 3D mountain. Everything here is slow enough to belong off the main thread.
enum MountainModel {
    /// Vertices along each side.
    static let detail = 440
    /// Mountains look flat at true height on a small screen.
    static let stretch = 1.35

    static func position(_ c: Coordinate, _ g: Ground, lift: Double = 0) -> SCNVector3? {
        guard let h = g.height(c.latitude, c.longitude) else { return nil }
        return SCNVector3((c.longitude - g.middle.longitude) * g.metersPerDegreeEast, h * stretch + lift,
                          -(c.latitude - g.middle.latitude) * Geo.metersPerDegree)
    }

    struct Built: @unchecked Sendable { var mesh: SCNGeometry }

    static func build(_ g: Ground) -> Built? {
        let n = detail, (wide, deep) = g.size
        var points = [SIMD3<Float>](repeating: .zero, count: n * n), places = [SIMD2<Float>](repeating: .zero, count: n * n)
        var last: Float?
        for r in 0..<n {
            let v = (Double(r) + 0.001) / (Double(n) - 0.998), lat = g.north - (g.north - g.south) * v
            for c in 0..<n {
                let u = (Double(c) + 0.001) / (Double(n) - 0.998)
                // A missing reading takes its neighbor's height instead of leaving a pit.
                let h = g.height(lat, g.west + (g.east - g.west) * u).map { Float($0 * stretch) } ?? last
                guard let h else { return nil }
                last = h
                points[r * n + c] = SIMD3(Float((u - 0.5) * wide), h, Float((v - 0.5) * deep))
                places[r * n + c] = SIMD2(Float(u), Float(v))
            }
        }
        var triangles = [UInt32]()
        triangles.reserveCapacity((n - 1) * (n - 1) * 6)
        for r in 0..<(n - 1) {
            for c in 0..<(n - 1) {
                let a = UInt32(r * n + c), b = a + 1, d = a + UInt32(n), e = d + 1
                triangles += [a, d, b, b, d, e]
            }
        }
        func source<T>(_ v: [T], _ kind: SCNGeometrySource.Semantic, _ parts: Int) -> SCNGeometrySource {
            SCNGeometrySource(data: v.withUnsafeBytes { Data($0) }, semantic: kind, vectorCount: v.count, usesFloatComponents: true,
                              componentsPerVector: parts, bytesPerComponent: 4, dataOffset: 0, dataStride: MemoryLayout<T>.stride)
        }
        let element = SCNGeometryElement(data: triangles.withUnsafeBytes { Data($0) }, primitiveType: .triangles,
                                         primitiveCount: triangles.count / 3, bytesPerIndex: 4)
        return Built(mesh: SCNGeometry(sources: [source(points, .vertex, 3), source(places, .texcoord, 2)], elements: [element]))
    }

    /// A strip lying on the snow along a path, `half` meters to each side. `heat` colors it along the way, one value for each
    /// point from 0 for slow to 1 for fast. A dashed one is broken up every 35 m.
    static func ribbon(_ path: [Coordinate], _ g: Ground, half: Double, lift: Double, heat: [Double]? = nil, dashed: Bool = false) -> SCNGeometry? {
        var points: [SCNVector3] = [], warmth: [Double] = []
        func add(_ c: Coordinate, _ h: Double) { if let p = position(c, g, lift: lift) { points.append(p); warmth.append(h) } }
        for (i, (a, b)) in zip(path, path.dropFirst()).enumerated() {
            let steps = max(1, Int(Geo.distance(a.latitude, a.longitude, b.latitude, b.longitude) / 15))
            let from = heat?[i] ?? 0, to = heat?[i + 1] ?? 0
            for s in 0..<steps {
                let f = Double(s) / Double(steps)
                add(Coordinate(a.latitude + (b.latitude - a.latitude) * f, a.longitude + (b.longitude - a.longitude) * f), from + (to - from) * f)
            }
        }
        if let end = path.last { add(end, heat?.last ?? 0) }
        guard points.count > 1 else { return nil }
        var edges: [SCNVector3] = [], corners: [UInt32] = [], along: Float = 0
        edges.reserveCapacity(points.count * 2)
        let half = Float(half)
        for i in points.indices {
            let a = points[max(0, i - 1)], b = points[min(points.count - 1, i + 1)]
            let dx = b.x - a.x, dz = b.z - a.z, long = max(0.01, hypot(dx, dz))
            edges.append(SCNVector3(points[i].x - dz / long * half, points[i].y, points[i].z + dx / long * half))
            edges.append(SCNVector3(points[i].x + dz / long * half, points[i].y, points[i].z - dx / long * half))
            guard i > 0 else { continue }
            let n = UInt32(i * 2)
            if !dashed || Int(along / 35) % 2 == 0 { corners += [n - 2, n - 1, n, n - 1, n + 1, n] }
            along += hypot(points[i].x - points[i - 1].x, points[i].z - points[i - 1].z)
        }
        var sources = [SCNGeometrySource(vertices: edges)]
        if heat != nil {
            let colors = warmth.flatMap { h -> [SIMD4<Float>] in let c = SpeedColor.linear(h); return [c, c] }
            sources.append(SCNGeometrySource(data: colors.withUnsafeBytes { Data($0) }, semantic: .color, vectorCount: colors.count, usesFloatComponents: true,
                                             componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16))
        }
        return SCNGeometry(sources: sources, elements: [SCNGeometryElement(indices: corners, primitiveType: .triangles)])
    }

    // MARK: Snow, trees and water

    typealias Ink = SIMD3<Float>
    static func ink(_ hex: UInt32) -> Ink { Ink(Float(hex >> 16 & 255), Float(hex >> 8 & 255), Float(hex & 255)) }

    /// The colors of a painted trail map, by day and by moonlight.
    struct Palette: Sendable {
        var sky, snow, shade, floor, tree, treeShade, water, built: Ink
        static let day = Palette(sky: ink(0xDCE6ED), snow: ink(0xFFFFFF), shade: ink(0x93AECB), floor: ink(0xC4D3DB),
                                 tree: ink(0x86A096), treeShade: ink(0x2F4C4B), water: ink(0xB4D2E4), built: ink(0xE4DDD3))
        static let night = Palette(sky: ink(0x10161B), snow: ink(0x8398AE), shade: ink(0x27364A), floor: ink(0x33424F),
                                   tree: ink(0x35494D), treeShade: ink(0x131D22), water: ink(0x1A2938), built: ink(0x5B5F63))
    }

    /// Lets rows be filled at the same time. Each row only touches its own part.
    private struct Rows<T>: @unchecked Sendable {
        let base: UnsafeMutablePointer<T>
        subscript(i: Int) -> T { get { base[i] } nonmutating set { base[i] = newValue } }
    }
    private static func filled<T>(_ count: Int, _ blank: T, rows: Int, _ fill: @escaping @Sendable (Rows<T>, Int) -> Void) -> [T] {
        var out = [T](repeating: blank, count: count)
        out.withUnsafeMutableBufferPointer { b in
            let cells = Rows(base: b.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: rows) { fill(cells, $0) }
        }
        return out
    }

    private struct Tree { var x: Float = 0, y: Float = 0, r: Float = 0, tone: Float = 0 }

    /// The mountain itself, without anything written on it: lit from the northwest the way printed maps are.
    static func base(_ g: Ground, _ map: ResortMap?, dark: Bool, longest: Double = 4096) -> CGImage? {
        let (wide, deep) = g.size, scale = longest / max(wide, deep), w = Int(wide * scale), h = Int(deep * scale)
        let p = dark ? Palette.night : .day
        @Sendable func place(_ x: Double, _ y: Double) -> (Double, Double) { (g.north - y / Geo.metersPerDegree, g.west + x / g.metersPerDegreeEast) }

        // Light, forest and water every 6 m, blended between when painting.
        let step = 6.0, lw = Int(wide / step) + 2, lh = Int(deep / step) + 2
        let heights = filled(lw * lh, Float(0), rows: lh) { out, r in
            var last: Float = 0
            for c in 0..<lw {
                let (lat, lon) = place(min(Double(c) * step, wide - 1), min(Double(r) * step, deep - 1))
                if let h = g.height(lat, lon) { last = Float(h) }
                out[r * lw + c] = last
            }
        }
        let light = filled(lw * lh, Float(0), rows: lh) { out, r in
            for c in 0..<lw {
                let l = heights[r * lw + max(0, c - 2)], e = heights[r * lw + min(lw - 1, c + 2)]
                let u = heights[max(0, r - 2) * lw + c], d = heights[min(lh - 1, r + 2) * lw + c]
                let n = simd_normalize(SIMD3<Float>((l - e) / 24 * 1.7, (u - d) / 24 * 1.7, 1))
                let t = min(1, max(0, (simd_dot(n, SIMD3(-0.5, -0.5, 0.7071)) / 0.7071 - 0.35) / 0.8))
                out[r * lw + c] = t * t * (3 - 2 * t)
            }
        }
        let wood = filled(lw * lh, Float(0), rows: lh) { out, r in
            guard let cover = g.cover else { return }
            for c in 0..<lw { let (lat, lon) = place(Double(c) * step, Double(r) * step); out[r * lw + c] = Float(cover.forest(latitude: lat, longitude: lon)) }
        }
        // 1 is water, 2 is buildings and roads.
        let kind = filled(lw * lh, UInt8(0), rows: lh) { out, r in
            guard let cover = g.cover else { return }
            for c in 0..<lw {
                let (lat, lon) = place(Double(c) * step, Double(r) * step), k = cover.kind(latitude: lat, longitude: lon)
                out[r * lw + c] = k == .water ? 1 : k == .built ? 2 : 0
            }
        }
        let cleared = corridors(g, map, lw, lh, step)

        // One tree to a square, nudged off center so they don't line up.
        let gap = 13.0, tw = Int(wide / gap) + 1, th = Int(deep / gap) + 1
        let trees = filled(tw * th, Tree(), rows: th) { out, r in
            for c in 0..<tw {
                var k = UInt64(truncatingIfNeeded: r &* 73_856_093 ^ c &* 19_349_663) &* 0x9E37_79B9_7F4A_7C15
                func random() -> Float { k ^= k >> 29; k = k &* 0xBF58_476D_1CE4_E5B9; k ^= k >> 32; return Float(k & 0xFFFF) / 65_535 }
                let x = (Float(c) + 0.15 + random() * 0.7) * Float(gap), y = (Float(r) + 0.15 + random() * 0.7) * Float(gap)
                let i = min(lh - 1, Int(y / Float(step))) * lw + min(lw - 1, Int(x / Float(step)))
                guard wood[i] > 0.35 + random() * 0.3, cleared[i] < 100 else { continue }
                out[r * tw + c] = Tree(x: x, y: y, r: 5.2 + random() * 3, tone: random() * 0.24 - 0.12)
            }
        }

        let fade = Float(margin(of: g))
        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        pixels.withUnsafeMutableBufferPointer { buffer in
            let out = Rows(base: buffer.baseAddress!)
            light.withUnsafeBufferPointer { light in wood.withUnsafeBufferPointer { wood in kind.withUnsafeBufferPointer { kind in trees.withUnsafeBufferPointer { trees in cleared.withUnsafeBufferPointer { cleared in
                nonisolated(unsafe) let (light, wood, kind, trees, cleared) = (light, wood, kind, trees, cleared)
                DispatchQueue.concurrentPerform(iterations: h) { row in
                    let y = Float((Double(row) + 0.5) / scale), ly = y / Float(step), r0 = min(lh - 2, Int(ly)), fy = ly - Float(r0)
                    let cj = Int(y / Float(gap)), edgeY = smooth(min(y, Float(deep) - y) / fade)
                    for col in 0..<w {
                        let x = Float((Double(col) + 0.5) / scale), lx = x / Float(step), c0 = min(lw - 2, Int(lx)), fx = lx - Float(c0), i = r0 * lw + c0
                        func blend(_ v: UnsafeBufferPointer<Float>) -> Float {
                            (v[i] * (1 - fx) + v[i + 1] * fx) * (1 - fy) + (v[i + lw] * (1 - fx) + v[i + lw + 1] * fx) * fy
                        }
                        let t = blend(light)
                        var color = p.shade + (p.snow - p.shade) * t
                        let k = kind[i]
                        if k == 1 { color = p.water * (0.93 + 0.07 * t) } else if k == 2, cleared[i] < 100 { color += (p.built - color) * 0.45 }
                        let deepness = blend(wood) * (cleared[i] < 100 ? 1 : 0)
                        if deepness > 0.02 { color += (p.floor * (0.72 + 0.28 * t) - color) * (deepness * 0.75) }
                        // The tree this spot belongs to, and whether another one shades it.
                        let ci = Int(x / Float(gap))
                        var front: Tree?, shaded = false
                        for r in max(0, cj - 1)...min(th - 1, cj + 1) {
                            for c in max(0, ci - 1)...min(tw - 1, ci + 1) {
                                let tree = trees[r * tw + c]
                                guard tree.r > 0 else { continue }
                                let dx = x - tree.x, dy = y - tree.y, rr = tree.r * tree.r
                                if dx * dx + dy * dy < rr { if front == nil || tree.y > front!.y { front = tree } }
                                let sx = dx - tree.r * 0.75, sy = dy - tree.r * 0.75
                                if sx * sx + sy * sy < rr { shaded = true }
                            }
                        }
                        if let tree = front {
                            let lit = min(1, max(0, 0.5 - ((x - tree.x) + (y - tree.y)) / tree.r * 0.42 + tree.tone)) * (0.45 + 0.55 * t)
                            color = p.treeShade + (p.tree - p.treeShade) * lit
                        } else if shaded { color += (p.shade * 0.86 - color) * 0.5 }
                        let edge = edgeY * smooth(min(x, Float(wide) - x) / fade)
                        color = p.sky + (color - p.sky) * edge
                        let o = (row * w + col) * 4
                        out[o] = UInt8(min(255, max(0, color.x))); out[o + 1] = UInt8(min(255, max(0, color.y))); out[o + 2] = UInt8(min(255, max(0, color.z)))
                    }
                }
            } } } } }
        }
        guard let data = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func margin(of g: Ground) -> Double { min(MountainStore.margin * 0.85, min(g.size.wide, g.size.deep) * 0.25) }
    private static func smooth(_ x: Float) -> Float { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }

    /// Where the trails are cut through the trees. Satellite pictures at 10 m miss the narrow ones.
    private static func corridors(_ g: Ground, _ map: ResortMap?, _ w: Int, _ h: Int, _ step: Double) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: w * h)
        guard let map else { return out }
        out.withUnsafeMutableBytes { raw in
            guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1 / step, y: -1 / step)
            c.setStrokeColor(gray: 1, alpha: 1); c.setFillColor(gray: 1, alpha: 1); c.setLineCap(.round); c.setLineJoin(.round)
            func add(_ path: [Coordinate]) {
                c.addLines(between: path.map { CGPoint(x: ($0.longitude - g.west) * g.metersPerDegreeEast, y: (g.north - $0.latitude) * Geo.metersPerDegree) })
            }
            for t in map.trails {
                if t.isArea, !t.gladed { add(t.path); c.fillPath() }
                c.setLineWidth(t.gladed ? 14 : 42); add(t.path); c.strokePath()
            }
            c.setLineWidth(16)
            for l in map.lifts { add(l.path); c.strokePath() }
        }
        return out
    }

    // MARK: What's written on it

    struct Paint: Sendable {
        var map: ResortMap?
        /// Your own tracks, drawn on top of the trails.
        var tracks: [[Coordinate]] = []
        var saved: [SavedItem] = []
        /// An Explore overlay covering the same patch.
        var overlay: CGImage?
        var overlayStrength = 0.65
        /// The pieces to make stand out, or empty when nothing is picked.
        var picked: Set<Int> = []
        /// Whether each piece is open, or nil when that's not what's being shown.
        var states: [Int: OpenState]?
        /// Quiets the trails, so your own lines stand out.
        var faint = false
        var dark = false
        /// Shown in place of the painted land.
        var photo: CGImage?
    }

    /// The bare mountain takes longest and never changes, so it's kept.
    private actor Kept {
        private var images: [(key: String, image: CGImage)] = []
        func base(_ g: Ground, _ map: ResortMap?, dark: Bool) -> CGImage? {
            let key = "\(g.south) \(g.west) \(g.cover != nil) \(dark)"
            if let i = images.first(where: { $0.key == key }) { return i.image }
            guard let new = MountainModel.base(g, map, dark: dark) else { return nil }
            images = [(key, new)] + images.prefix(1)
            return new
        }
    }
    private static let kept = Kept()

    static func paint(_ g: Ground, _ p: Paint) async -> CGImage? {
        let land = if let photo = p.photo { photo } else { await kept.base(g, p.map, dark: p.dark) }
        guard let base = land else { return nil }
        return await Task.detached { draw(g, p, base) }.value
    }

    private static func draw(_ g: Ground, _ p: Paint, _ base: CGImage) -> CGImage? {
        let size = CGSize(width: base.width, height: base.height), scale = size.width / g.size.wide
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        func line(_ path: [Coordinate]) -> CGPath {
            let out = CGMutablePath()
            out.addLines(between: path.map {
                CGPoint(x: ($0.longitude - g.west) / (g.east - g.west) * size.width, y: (g.north - $0.latitude) / (g.north - g.south) * size.height)
            })
            return out
        }
        return UIGraphicsImageRenderer(size: size, format: format).image { drawing in
            let c = drawing.cgContext, whole = CGRect(origin: .zero, size: size)
            func picture(_ image: CGImage, _ strength: Double = 1, soft: Bool = false) {
                c.saveGState()
                // Core Graphics draws images bottom up.
                c.translateBy(x: 0, y: size.height)
                c.scaleBy(x: 1, y: -1)
                if soft, let mask = softEdge(g) { c.clip(to: whole, mask: mask) }
                c.setAlpha(strength)
                c.interpolationQuality = .medium
                c.draw(image, in: whole)
                c.restoreGState()
            }
            func stroke(_ path: CGPath, _ color: UIColor, meters: Double, dash: [CGFloat] = []) {
                c.saveGState()
                c.setLineCap(dash.isEmpty ? .round : .butt)
                c.setLineJoin(.round)
                c.setStrokeColor(color.cgColor)
                c.setLineWidth(max(2, meters * scale))
                if !dash.isEmpty { c.setLineDash(phase: 0, lengths: dash.map { $0 * scale }) }
                c.addPath(path)
                c.strokePath()
                c.restoreGState()
            }
            if p.photo != nil {
                c.setFillColor(UIColor(MountainView.sky(p.dark)).cgColor)
                c.fill(whole)
                picture(base, soft: true)
            } else { picture(base) }
            if let overlay = p.overlay { picture(overlay, p.overlayStrength, soft: true) }
            let quiet = p.faint || !p.tracks.isEmpty ? 0.38 : 1.0
            // Edges go down first, all of them, so no line's edge cuts through another where trails meet.
            // With what's open showing, only open trails have a color. They go on top, bolder and always edged, and everything else is gray.
            let trails = (p.map?.trails ?? []).filter { !$0.isArea }.sorted { (p.states?[$0.id] == .open ? 1 : 0) < (p.states?[$1.id] == .open ? 1 : 0) }
            for edges in [true, false] {
                for t in trails {
                    let on = p.picked.contains(t.id), state = p.states?[t.id], (color, dash) = look(state, otherwise: trailColor(t.difficulty, dark: p.dark), dark: p.dark)
                    let own = state == nil || state == .open, black = own && t.difficulty.isBlack, double = black && t.difficulty != .advanced
                    let wide: Double = on ? 22 : state == .open ? 27 : state != nil ? 9 : double ? 17 : black ? 14 : 13
                    let ink = p.picked.isEmpty || on ? quiet : 0.3, path = line(t.path)
                    if edges {
                        if on { stroke(path, p.dark ? .black : .white, meters: 40) }
                        if state == .open || (black && (p.dark || p.photo != nil)) { stroke(path, UIColor(white: 0.97, alpha: ink), meters: wide + (state == .open ? 16 : 9)) }
                    } else {
                        stroke(path, color.withAlphaComponent(ink * color.cgColor.alpha), meters: wide, dash: dash)
                        // Two lines side by side, for two diamonds.
                        if double { stroke(path, UIColor(white: 0.97, alpha: ink), meters: wide * 0.3) }
                    }
                }
            }
            let steel = p.dark ? UIColor(white: 0.86, alpha: 1) : UIColor(red: 0.17, green: 0.2, blue: 0.25, alpha: 1)
            for l in p.map?.lifts ?? [] {
                let on = p.picked.contains(l.id), (tint, dash) = look(p.states?[l.id], otherwise: steel, dark: p.dark)
                let color = tint.withAlphaComponent(p.picked.isEmpty || on ? quiet * tint.cgColor.alpha : 0.3)
                stroke(line(l.path), color, meters: on ? 13 : 6, dash: dash)
                for end in [l.path.first, l.path.last].compactMap({ $0 }) { stroke(line([end, end]), color, meters: on ? 40 : 26) }
            }
            if !p.tracks.isEmpty, let glow = heatmap(g, p.tracks) { picture(glow, min(1, p.overlayStrength + 0.2)) }
            for item in p.saved where !item.isHidden && item.shape != .place {
                let accent = UIColor(item.ink).resolvedColor(with: UITraitCollection(userInterfaceStyle: p.dark ? .dark : .light))
                if item.shape == .area {
                    c.setFillColor(accent.withAlphaComponent(0.16).cgColor)
                    c.addPath(line(item.path))
                    c.fillPath()
                    stroke(line(item.path + item.path.prefix(1)), accent, meters: 9)
                } else { stroke(line(item.path), accent, meters: 13, dash: [34, 22]) }
            }
        }.cgImage
    }

    /// Where you've skied, from purple at the edges to pale yellow where you've been the most.
    private static func heatmap(_ g: Ground, _ tracks: [[Coordinate]]) -> CGImage? {
        let w = 1600, h = max(1, Int(Double(w) * g.size.deep / g.size.wide)), step = g.size.wide / Double(w)
        var heat = [Float](repeating: 0, count: w * h)
        heat.withUnsafeMutableBytes { raw in
            guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.linearGray)!,
                                    bitmapInfo: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
            c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1 / step, y: -1 / step)
            c.setLineCap(.round); c.setLineJoin(.round); c.setBlendMode(.plusLighter)
            // Each run adds a little, most along its middle, and never so much that a long season runs out of room.
            c.setStrokeColor(gray: 1, alpha: 0.9 / Double(tracks.count * 7))
            for t in tracks where t.count > 1 {
                for wide in stride(from: 14.0, through: 98, by: 14) {
                    c.setLineWidth(wide)
                    c.addLines(between: t.map { CGPoint(x: ($0.longitude - g.west) * g.metersPerDegreeEast, y: (g.north - $0.latitude) * Geo.metersPerDegree) })
                    c.strokePath()
                }
            }
        }
        let some = heat.filter { $0 > 0 }.sorted()
        guard let most = some.isEmpty ? nil : some[some.count * 96 / 100], most > 0 else { return nil }
        let stops: [Ink] = [ink(0x4A1F85), ink(0xB52A7A), ink(0xF0622E), ink(0xFFB534), ink(0xFFF7D0)]
        var out = [UInt8](repeating: 0, count: w * h * 4)
        for i in heat.indices where heat[i] > 0 {
            let t = min(1, heat[i] / most).squareRoot(), at = t * Float(stops.count - 1), k = min(stops.count - 2, Int(at))
            let color = stops[k] + (stops[k + 1] - stops[k]) * (at - Float(k)), clear = min(1, t * 2.4)
            for j in 0..<3 { out[i * 4 + j] = UInt8(max(0, min(255, color[j] * clear))) }
            out[i * 4 + 3] = UInt8(clear * 255)
        }
        return CGDataProvider(data: Data(out) as CFData).flatMap {
            CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
    }

    /// Fades an overlay out where the land itself fades out.
    /// Open keeps its own color. Anything you can't ski is faint and broken up, so it reads without color vision.
    private static func look(_ state: OpenState?, otherwise own: UIColor, dark: Bool) -> (UIColor, [CGFloat]) {
        switch state {
        case nil, .open: (own, [])
        default: (UIColor(white: dark ? 0.62 : 0.5, alpha: 0.75), [])
        }
    }

    static func stateColor(_ s: OpenState, dark: Bool) -> UIColor { UIColor(s.color).resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light)) }

    private static func softEdge(_ g: Ground) -> CGImage? {
        let n = 256, fade = Float(margin(of: g)), wide = Float(g.size.wide), deep = Float(g.size.deep)
        var gray = [UInt8](repeating: 0, count: n * n)
        for r in 0..<n {
            for c in 0..<n {
                let x = (Float(c) + 0.5) / Float(n) * wide, y = (Float(r) + 0.5) / Float(n) * deep
                gray[r * n + c] = UInt8(smooth(min(x, wide - x) / fade) * smooth(min(y, deep - y) / fade) * 255)
            }
        }
        guard let data = CGDataProvider(data: Data(gray) as CFData) else { return nil }
        return CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: n, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    static func trailColor(_ d: Difficulty?, dark: Bool = false) -> UIColor {
        switch d {
        case .novice, .easy: dark ? UIColor(red: 0.24, green: 0.77, blue: 0.42, alpha: 1) : UIColor(red: 0.05, green: 0.56, blue: 0.25, alpha: 1)
        case .intermediate: dark ? UIColor(red: 0.36, green: 0.61, blue: 1, alpha: 1) : UIColor(red: 0.07, green: 0.37, blue: 0.88, alpha: 1)
        // Black at night too. A pale edge keeps it off the dark land.
        case .advanced, .expert, .freeride: UIColor(white: 0.05, alpha: 1)
        case nil: UIColor(white: dark ? 0.7 : 0.42, alpha: 1)
        }
    }
}

/// Slow is yellow and fast is red, on the mountain and in the key that explains it.
enum SpeedColor {
    static let stops: [SIMD3<Float>] = [SIMD3(0.99, 0.86, 0.20), SIMD3(1.00, 0.62, 0.13), SIMD3(0.96, 0.30, 0.16), SIMD3(0.78, 0.07, 0.30)]
    static func at(_ x: Double) -> SIMD3<Float> {
        let f = Float(min(1, max(0, x))) * Float(stops.count - 1), i = min(stops.count - 2, Int(f))
        return stops[i] + (stops[i + 1] - stops[i]) * (f - Float(i))
    }
    /// SceneKit reads colors at corners without the curve screens use, so it's taken off first.
    static func linear(_ x: Double) -> SIMD4<Float> { let c = at(x); return SIMD4(pow(c.x, 2.2), pow(c.y, 2.2), pow(c.z, 2.2), 1) }
    static let gradient = LinearGradient(colors: stops.map { Color(red: Double($0.x), green: Double($0.y), blue: Double($0.z)) }, startPoint: .leading, endPoint: .trailing)
}
