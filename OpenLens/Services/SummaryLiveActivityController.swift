import ActivityKit
import Foundation

/// Keeps at most one summary Live Activity, and only while the user has switched it on in Settings.
/// Updates come from the running app; there is no push channel, so after the app is suspended the
/// activity goes stale (the stale date marks it) and is refreshed or ended when the app next runs.
@MainActor
final class SummaryLiveActivityController {
    static let staleAfter: TimeInterval = 15 * 60

    /// What to do for a state, separated from ActivityKit so it can be tested.
    enum Action: Equatable { case end, upsert }

    static func action(for state: OpenLensSummaryAttributes.ContentState, enabled: Bool, authorized: Bool) -> Action {
        guard enabled, authorized, state.hasContent else { return .end }
        return .upsert
    }

    func update(_ state: OpenLensSummaryAttributes.ContentState) async {
        let existing = Activity<OpenLensSummaryAttributes>.activities
        let action = Self.action(
            for: state,
            enabled: AppPreferences.summaryLiveActivityEnabled,
            authorized: ActivityAuthorizationInfo().areActivitiesEnabled
        )
        switch action {
        case .end:
            for activity in existing { await activity.end(nil, dismissalPolicy: .immediate) }
        case .upsert:
            let content = ActivityContent(state: state, staleDate: state.updatedAt.addingTimeInterval(Self.staleAfter))
            if let first = existing.first {
                // Never keep two: extra ones from an earlier launch are ended.
                for extra in existing.dropFirst() { await extra.end(nil, dismissalPolicy: .immediate) }
                await first.update(content)
            } else {
                _ = try? Activity.request(attributes: OpenLensSummaryAttributes(), content: content)
            }
        }
    }

    func end() async {
        for activity in Activity<OpenLensSummaryAttributes>.activities { await activity.end(nil, dismissalPolicy: .immediate) }
    }
}
