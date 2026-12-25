import Foundation
import WatchConnectivity

/// Sends finished days to the phone, and keeps each one here until the phone says it has saved it.
@MainActor @Observable final class Outbox: NSObject {
    static let shared = Outbox()

    private(set) var waiting = 0
    @ObservationIgnored private var packing = false
    @ObservationIgnored private var again = false

    func start() {
        count()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func send() {
        count()
        guard !packing else { again = true; return }
        packing = true
        Task {
            repeat { again = false; await deliver() } while again
            packing = false
        }
    }

    private func deliver() async {
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        let onTheWay = Set(session.outstandingFileTransfers.compactMap { $0.file.metadata?[Wire.id] as? String })
        for day in Recording.all() where day.about.finished && !onTheWay.contains(day.id.uuidString) {
            // Squeezing a whole day takes the watch a moment.
            guard let file = await Task.detached(operation: { try? day.packed() }).value else { continue }
            session.transferFile(file, metadata: [Wire.id: day.id.uuidString])
        }
    }

    /// A day that was cut off, with no workout left to go back to, is as finished as it will get.
    func closeCutOffDays() {
        guard !WatchRecorder.shared.isBusy else { return }
        for day in Recording.all() where !day.about.finished { day.finish() }
        send()
    }

    private func count() { waiting = Recording.all().filter(\.about.finished).count }

    private func letGo(_ id: UUID) {
        try? FileManager.default.removeItem(at: Recording.folder.appending(path: id.uuidString))
        count()
    }
}

extension Outbox: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in
            // Give watchOS a moment to hand back a workout that's still going before calling anything cut off.
            try? await Task.sleep(for: .seconds(10))
            self.closeCutOffDays()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo info: [String: Any]) {
        guard let id = (info[Wire.saved] as? String).flatMap(UUID.init) else { return }
        Task { @MainActor in self.letGo(id) }
    }
}
