import Foundation

/// Something saved on the map: a pin, a route or an outlined area.
public struct SavedItem: Codable, Hashable, Identifiable, Sendable {
    public enum Shape: String, Codable, Sendable { case place, route, area }

    public var id: UUID
    public var name: String
    public var notes: String
    public var shape: Shape
    /// One point for a place, the line for a route, the outline for an area.
    public var path: [Coordinate]
    /// The collection it belongs to, if any.
    public var collection: String?
    public var isHidden: Bool
    /// The name of the color it's drawn in, and of its picture. Nil for the usual ones.
    public var color: String?
    public var symbol: String?

    public init(id: UUID = UUID(), name: String, notes: String = "", shape: Shape, path: [Coordinate],
                collection: String? = nil, isHidden: Bool = false) {
        self.id = id
        self.name = name
        self.notes = notes
        self.shape = shape
        self.path = path
        self.collection = collection
        self.isHidden = isHidden
    }

    /// Meters along the line.
    public var length: Double {
        zip(path, path.dropFirst()).reduce(0) {
            $0 + Geo.distance($1.0.latitude, $1.0.longitude, $1.1.latitude, $1.1.longitude)
        }
    }

    /// The part of a line between two distances from its start, in meters.
    public static func part(of path: [Coordinate], from: Double, to: Double) -> [Coordinate] {
        var out: [Coordinate] = [], gone = 0.0
        func between(_ a: Coordinate, _ b: Coordinate, _ f: Double) -> Coordinate {
            Coordinate(a.latitude + (b.latitude - a.latitude) * f, a.longitude + (b.longitude - a.longitude) * f)
        }
        for (a, b) in zip(path, path.dropFirst()) {
            let d = Geo.distance(a.latitude, a.longitude, b.latitude, b.longitude)
            defer { gone += d }
            guard d > 0, gone + d >= from, gone <= to else { continue }
            if out.isEmpty { out.append(between(a, b, max(0, (from - gone) / d))) }
            out.append(between(a, b, min(1, (to - gone) / d)))
        }
        return out
    }
}

/// Reads and writes the files other map and sports apps use.
public enum MapFile {
    public enum Problem: Error { case unreadable, empty }

    /// What was in a file: things to save on the map, and recordings with times that could be ski days.
    public struct Contents: Sendable {
        public var items: [SavedItem] = []
        public var recordings: [(name: String, track: [TrackPoint])] = []
    }

    /// GPX, KML or GeoJSON, told apart by what's inside rather than the file's name.
    public static func read(_ data: Data) throws -> Contents {
        if data.first(where: { !($0 == 32 || (9...13).contains($0)) }) == UInt8(ascii: "{") { return try readGeoJSON(data) }
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse(), reader.known else { throw Problem.unreadable }
        guard !reader.out.items.isEmpty || !reader.out.recordings.isEmpty else { throw Problem.empty }
        return reader.out
    }

    public static func gpx(_ items: [SavedItem]) -> String {
        var body = ""
        for i in items {
            let about = "<name>\(escape(i.name))</name>" + (i.notes.isEmpty ? "" : "<desc>\(escape(i.notes))</desc>")
            if i.shape == .place, let p = i.path.first {
                body += "<wpt \(place(p))>\(about)</wpt>\n"
            } else {
                // GPX has no areas, so an outline goes out as a closed route.
                let ring = i.shape == .area && i.path.first != i.path.last ? i.path + i.path.prefix(1) : i.path
                body += "<rte>\(about)\n" + ring.map { "<rtept \(place($0))/>" }.joined(separator: "\n") + "\n</rte>\n"
            }
        }
        return wrap(body)
    }

    /// A whole day, or part of one, as a GPX recording other apps can open.
    public static func gpx(track: [TrackPoint], name: String) -> String {
        let clock = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return wrap("<trk><name>\(escape(name))</name><trkseg>\n" + track.map { p in
            "<trkpt \(place(Coordinate(p.latitude, p.longitude)))><ele>\(String(format: "%.1f", p.altitude))</ele>"
                + "<time>\(Date(timeIntervalSince1970: p.time).formatted(clock))</time></trkpt>"
        }.joined(separator: "\n") + "\n</trkseg></trk>\n")
    }

    // MARK: GeoJSON

    /// The colors and pictures go along too, in the names most map apps look for.
    public static func geoJSON(_ items: [SavedItem]) throws -> Data {
        let features = items.map { i -> [String: Any] in
            func pair(_ c: Coordinate) -> [Double] { [c.longitude, c.latitude] }
            let ring = i.path.first == i.path.last ? i.path : i.path + i.path.prefix(1)
            let shape: [String: Any] = switch i.shape {
            case .place: ["type": "Point", "coordinates": i.path.first.map(pair) ?? []]
            case .route: ["type": "LineString", "coordinates": i.path.map(pair)]
            case .area: ["type": "Polygon", "coordinates": [ring.map(pair)]]
            }
            var about: [String: Any] = ["name": i.name]
            if !i.notes.isEmpty { about["description"] = i.notes }
            if let c = i.collection { about["folder"] = c }
            if let c = i.color { about["color"] = c }
            if let s = i.symbol { about["symbol"] = s }
            return ["type": "Feature", "geometry": shape, "properties": about]
        }
        return try JSONSerialization.data(withJSONObject: ["type": "FeatureCollection", "features": features], options: [.prettyPrinted, .sortedKeys])
    }

    private static func readGeoJSON(_ data: Data) throws -> Contents {
        guard let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Problem.unreadable }
        let features = top["features"] as? [[String: Any]] ?? (top["type"] as? String == "Feature" ? [top] : top["coordinates"] != nil ? [["geometry": top]] : [])
        var out = Contents()
        func spot(_ any: Any?) -> Coordinate? {
            guard let v = any as? [NSNumber], v.count >= 2, abs(v[1].doubleValue) <= 90, abs(v[0].doubleValue) <= 180 else { return nil }
            return Coordinate(v[1].doubleValue, v[0].doubleValue)
        }
        func line(_ any: Any?) -> [Coordinate] { (any as? [Any])?.compactMap(spot) ?? [] }
        for f in features {
            let about = f["properties"] as? [String: Any] ?? [:]
            func add(_ shape: SavedItem.Shape, _ path: [Coordinate]) {
                guard path.count > (shape == .place ? 0 : 1) else { return }
                func word(_ keys: String...) -> String? { keys.lazy.compactMap { about[$0] as? String }.first { !$0.isEmpty } }
                var item = SavedItem(name: word("name", "title") ?? (shape == .place ? "Place" : shape == .route ? "Route" : "Area"),
                                     notes: word("description", "notes", "desc") ?? "", shape: shape, path: path, collection: word("folder", "collection"))
                (item.color, item.symbol) = (word("color"), word("symbol"))
                out.items.append(item)
            }
            func take(_ g: [String: Any]?) {
                guard let g, let type = g["type"] as? String else { return }
                let c = g["coordinates"]
                switch type {
                case "Point": add(.place, spot(c).map { [$0] } ?? [])
                case "MultiPoint": for p in line(c) { add(.place, [p]) }
                case "LineString": add(.route, line(c))
                case "MultiLineString": for l in c as? [Any] ?? [] { add(.route, line(l)) }
                // Only the first ring is the outline. The rest are holes.
                case "Polygon": add(.area, line((c as? [Any])?.first))
                case "MultiPolygon": for p in c as? [Any] ?? [] { add(.area, line((p as? [Any])?.first)) }
                case "GeometryCollection": for inner in g["geometries"] as? [[String: Any]] ?? [] { take(inner) }
                default: break
                }
            }
            take(f["geometry"] as? [String: Any])
        }
        guard !out.items.isEmpty else { throw Problem.empty }
        return out
    }

    private static func wrap(_ body: String) -> String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<gpx version=\"1.1\" creator=\"Corduroy\" xmlns=\"http://www.topografix.com/GPX/1/1\">\n\(body)</gpx>\n"
    }
    private static func place(_ c: Coordinate) -> String {
        String(format: "lat=\"%.6f\" lon=\"%.6f\"", c.latitude, c.longitude)
    }
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var out = Contents()
        var known = false

        private var text = "", name = "", notes = ""
        private var folders: [String?] = []
        private var path: [Coordinate] = [], shape = SavedItem.Shape.place
        private var track: [TrackPoint] = []
        private var at: Coordinate?, height: Double?, time: TimeInterval?
        /// Names inside a point belong to the point, not to the line it's part of.
        private var inPoint = false
        /// Inside a place or line. Outside one, a name belongs to the folder.
        private var inThing = false

        private let plain = Date.ISO8601FormatStyle()
        private let precise = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
            text = ""
            switch Self.plainName(e) {
            case "gpx", "kml": known = true
            case "wpt", "trk", "rte", "Placemark":
                name = ""; notes = ""; path = []; track = []; shape = .place
                inThing = true
                if e == "wpt" { startPoint(a) }
            case "trkpt", "rtept": startPoint(a); inPoint = true
            case "Folder": folders.append(nil)
            case "LineString": shape = .route
            case "Polygon": shape = .area
            default: break
            }
        }

        func parser(_ p: XMLParser, foundCharacters s: String) { text += s }
        func parser(_ p: XMLParser, foundCDATA d: Data) { text += String(decoding: d, as: UTF8.self) }

        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            text = ""
            switch Self.plainName(e) {
            case "name" where !inPoint:
                if inThing { name = value } else if let last = folders.indices.last { folders[last] = value }
            case "desc" where !inPoint, "description" where !inPoint: notes = value
            case "ele": height = Double(value)
            case "time": time = date(value)
            case "trkpt", "rtept":
                if let at {
                    path.append(at)
                    if let time { track.append(TrackPoint(time: time, latitude: at.latitude, longitude: at.longitude, altitude: height ?? 0)) }
                }
                inPoint = false
            case "coordinates":
                // Only the first ring of an area is its outline. The rest are holes.
                if path.isEmpty { path = Self.coordinates(value) }
            case "wpt": if let at { save(.place, [at]) }
            case "trk":
                // Times on nearly every point make it a recording rather than a drawn line.
                if track.count > 10, track.count * 10 >= path.count * 9 {
                    out.recordings.append((name.isEmpty ? "Imported day" : name, withSpeeds(track)))
                } else { save(.route, path) }
            case "rte": save(.route, path)
            case "Placemark": save(shape, path)
            case "Folder": folders.removeLast()
            default: break
            }
            if ["wpt", "trk", "rte", "Placemark"].contains(Self.plainName(e)) { inThing = false }
        }

        private func startPoint(_ a: [String: String]) {
            at = a["lat"].flatMap(Double.init).flatMap { lat in a["lon"].flatMap(Double.init).map { Coordinate(lat, $0) } }
            height = nil
            time = nil
        }

        private func save(_ shape: SavedItem.Shape, _ path: [Coordinate]) {
            guard let first = path.first, path.count > (shape == .place ? 0 : 1) else { return }
            let fallback = shape == .place ? "Place" : shape == .route ? "Route" : "Area"
            out.items.append(SavedItem(name: name.isEmpty ? fallback : name, notes: notes, shape: shape,
                                       path: shape == .place ? [first] : path, collection: folders.last ?? nil))
        }

        private func date(_ s: String) -> TimeInterval? {
            // Some apps write more than three decimals, which Apple's reader refuses.
            let tidy = s.replacing(#/\.(\d{3})\d+/#) { "." + $0.output.1 }
            return ((try? precise.parse(tidy)) ?? (try? plain.parse(tidy)))?.timeIntervalSince1970
        }

        /// GPX has no speed, so it's worked out from one point to the next.
        private func withSpeeds(_ track: [TrackPoint]) -> [TrackPoint] {
            var out = track
            for i in out.indices.dropFirst() where out[i].time > out[i - 1].time {
                out[i].speed = Geo.distance(out[i - 1], out[i]) / (out[i].time - out[i - 1].time)
            }
            return out
        }

        /// KML writes "longitude,latitude,height", the other way round from everything else.
        static func coordinates(_ s: String) -> [Coordinate] {
            s.split(whereSeparator: \.isWhitespace).compactMap { part in
                let v = part.split(separator: ",").compactMap { Double($0) }
                guard v.count >= 2, abs(v[1]) <= 90, abs(v[0]) <= 180 else { return nil }
                return Coordinate(v[1], v[0])
            }
        }

        static func plainName(_ e: String) -> String { e.split(separator: ":").last.map(String.init) ?? e }
    }
}
