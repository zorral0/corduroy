import HealthKit
import SwiftUI
import WatchKit

@main struct CorduroyWatchApp: App {
    @WKApplicationDelegateAdaptor private var delegate: WatchDelegate

    var body: some Scene {
        WindowGroup {
            WatchView().environment(WatchRecorder.shared).environment(Outbox.shared).environment(Companion.shared).tint(Color(red: 1, green: 0.541, blue: 0.239))
        }
    }
}

final class WatchDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() { Outbox.shared.start() }

    /// watchOS reopens the app here if it crashed or was closed in the middle of a day.
    func handleActiveWorkoutRecovery() {
        Task { @MainActor in if Recording.unfinished() != nil { await WatchRecorder.shared.recover() } else { await Companion.shared.recover() } }
    }

    /// Recording was pressed on the phone.
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) { Task { @MainActor in await Companion.shared.start(workoutConfiguration) } }
}
