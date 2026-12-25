import Foundation
import WatchConnectivity

/// Receives days recorded on the watch and tells the watch once each is safely saved.
@MainActor final class WatchInbox: NSObject {
    static let shared = WatchInbox()

    private var keep: ((WatchDay) async -> Bool)?
    private var working = false
    nonisolated private static let folder = URL.documentsDirectory.appending(path: "FromWatch")

    /// - Parameter keep: saves the day and says whether that worked. It's asked again later if not.
    func start(_ keep: @escaping (WatchDay) async -> Bool) {
        self.keep = keep
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
        Task { await empty() }
    }

    private func empty() async {
        guard let keep, !working else { return }
        working = true
        defer { working = false }
        for file in (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? [] {
            let day = await Task.detached { try? WatchDay(packed: Data(contentsOf: file)) }.value
            guard let day else {
                // Damaged on the way. The watch still has it and sends it again.
                try? FileManager.default.removeItem(at: file)
                continue
            }
            if await keep(day) {
                try? FileManager.default.removeItem(at: file)
                WCSession.default.transferUserInfo([Wire.saved: day.id.uuidString])
            }
        }
    }
}

extension WatchInbox: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // iOS deletes the file as soon as this returns, so it's moved first and read after.
        let name = (file.metadata?[Wire.id] as? String).flatMap(UUID.init) ?? UUID()
        let place = Self.folder.appending(path: name.uuidString)
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: place)
        try? FileManager.default.moveItem(at: file.fileURL, to: place)
        Task { @MainActor in await self.empty() }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) { Task { @MainActor in WristLink.shared.look() } }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) { Task { @MainActor in WristLink.shared.look() } }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    /// Happens when someone switches to another watch.
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}
