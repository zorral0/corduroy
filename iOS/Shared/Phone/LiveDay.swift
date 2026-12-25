import ActivityKit
import SkiCore
import UIKit

/// Keeps the Lock Screen and the Dynamic Island up to date while recording.
@MainActor final class LiveDay {
    static let shared = LiveDay()

    private var activity: Activity<OnTheHill>?
    private var sent: OnTheHill.ContentState?
    private var sentAt = Date.distantPast
    /// Swiping it away means "not today".
    private var dismissed = false

    func update(_ state: OnTheHill.ContentState) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled, !dismissed else { return }
        // After a restart, take over the one that's already showing.
        if activity == nil { activity = Activity<OnTheHill>.activities.first { $0.activityState == .active || $0.activityState == .stale } }
        switch activity?.activityState {
        case .dismissed: dismissed = true; activity = nil; return
        // iOS ends every one after eight hours, which a long day can reach.
        case .ended: activity = nil
        default: break
        }
        guard worthSending(state) else { return }
        // It says so if the app stops, so old numbers never pass for new ones. A paused day has nothing new to say.
        let content = ActivityContent(state: state, staleDate: state.doing == .paused ? nil : .now + 15 * 60)
        if let activity {
            Task { await activity.update(content) }
        } else {
            // Only an open app may start one. Otherwise the next update from the foreground does it.
            guard UIApplication.shared.applicationState == .active,
                  let new = try? Activity.request(attributes: OnTheHill(), content: content) else { return }
            activity = new
        }
        sent = state
        sentAt = .now
    }

    func end() {
        let showing = Activity<OnTheHill>.activities
        activity = nil
        sent = nil
        dismissed = false
        Task { for a in showing { await a.end(nil, dismissalPolicy: .immediate) } }
    }

    /// A new lift, trail or run shows at once. Vertical ticks over at most twice a minute.
    private func worthSending(_ s: OnTheHill.ContentState) -> Bool {
        guard let sent, activity != nil else { return true }
        if s.doing != sent.doing || s.name != sent.name || s.runs != sent.runs { return true }
        let wait = Date.now.timeIntervalSince(sentAt)
        return wait > 300 || (wait > 30 && (abs(s.vertical - sent.vertical) >= 20 || s.topSpeed - sent.topSpeed >= 0.5))
    }
}
