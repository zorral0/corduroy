import CoreLocation
import HealthKit
import SkiCore

extension HKHealthStore {
    /// Attaches the track to a workout, so the Health and Fitness apps can draw it on a map.
    func save(route track: [TrackPoint], for workout: HKWorkout) async throws {
        let places = track.filter { $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= 50 }.map(\.location)
        guard !places.isEmpty else { return }
        let route = HKWorkoutRouteBuilder(healthStore: self, device: nil)
        for from in stride(from: 0, to: places.count, by: 500) {
            try await route.insertRouteData(Array(places[from..<min(from + 500, places.count)]))
        }
        try await route.finishRoute(with: workout, metadata: nil)
    }
}

extension TrackPoint {
    var location: CLLocation {
        CLLocation(coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude), altitude: altitude,
                   horizontalAccuracy: horizontalAccuracy, verticalAccuracy: verticalAccuracy, course: course ?? -1,
                   speed: speed ?? -1, timestamp: Date(timeIntervalSince1970: time))
    }
}
