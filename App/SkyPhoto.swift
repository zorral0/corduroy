import MapKit

/// The mountain photographed from above, by Apple Maps. Apple lets apps show these pictures but not store them,
/// so they stay in memory and need a signal.
enum SkyPhoto {
    static func take(_ g: Ground) async -> CGImage? {
        #if DEBUG
        if CommandLine.arguments.contains("--no-signal") { return nil }
        #endif
        let a = MKMapPoint(CLLocationCoordinate2D(latitude: g.north, longitude: g.west)), b = MKMapPoint(CLLocationCoordinate2D(latitude: g.south, longitude: g.east))
        let box = MKMapRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
        guard box.width > 0, box.height > 0 else { return nil }
        let long = 2048.0, scale = long / max(box.width, box.height)
        let options = MKMapSnapshotter.Options()
        options.mapRect = box
        options.size = CGSize(width: (box.width * scale).rounded(), height: (box.height * scale).rounded())
        options.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .flat)
        options.traitCollection = UITraitCollection(displayScale: 2)
        guard let shot = try? await MKMapSnapshotter(options: options).start(), let whole = shot.image.cgImage else { return nil }
        // What comes back can reach a little past what was asked for.
        let from = shot.point(for: a.coordinate), to = shot.point(for: b.coordinate), dots = Double(whole.width) / shot.image.size.width
        let part = CGRect(x: from.x * dots, y: from.y * dots, width: (to.x - from.x) * dots, height: (to.y - from.y) * dots).intersection(CGRect(x: 0, y: 0, width: whole.width, height: whole.height))
        return part.width > 64 && part.height > 64 ? whole.cropping(to: part) : nil
    }
}
