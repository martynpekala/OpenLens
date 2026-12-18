import Foundation
import Testing
@testable import OpenLens

@MainActor
struct SummaryLiveActivityTests {
    private func state(working: Int = 0, waiting: Int = 0, outcome: OpenLensSummaryAttributes.ContentState.Outcome? = nil, disconnected: Bool = false) -> OpenLensSummaryAttributes.ContentState {
        .init(working: working, waiting: waiting, lastOutcome: outcome, updatedAt: Date(timeIntervalSince1970: 0), isDisconnected: disconnected)
    }

    @Test func headlineHasCountsOnly() {
        #expect(state(working: 2, waiting: 1).headline == "2 sessions working · 1 decision waiting")
        #expect(state(working: 1).headline == "1 session working")
        #expect(state(outcome: .failed).headline == "Last job failed")
        #expect(state(outcome: .completed).headline == "Last job finished")
        #expect(state(disconnected: true).headline == "Disconnected")
        #expect(state().headline == "Nothing running")
    }

    @Test func offByDefaultAndWhenActivitiesAreDisabled() {
        #expect(SummaryLiveActivityController.action(for: state(working: 1), enabled: false, authorized: true) == .end)
        #expect(SummaryLiveActivityController.action(for: state(working: 1), enabled: true, authorized: false) == .end)
        #expect(SummaryLiveActivityController.action(for: state(working: 1), enabled: true, authorized: true) == .upsert)
    }

    @Test func emptyStateEndsTheActivity() {
        #expect(SummaryLiveActivityController.action(for: state(), enabled: true, authorized: true) == .end)
        #expect(SummaryLiveActivityController.action(for: state(outcome: .completed), enabled: true, authorized: true) == .upsert)
    }

    @Test func tappingLeadsToActivity() {
        #expect(OpenLensSummaryAttributes.isActivityLink(URL(string: "openlens://activity")!))
        #expect(!OpenLensSummaryAttributes.isActivityLink(URL(string: "openlens://session?id=1")!))
    }

    @Test func settingIsOffUnlessTheUserTurnsItOn() {
        UserDefaults.standard.removeObject(forKey: AppPreferenceKeys.summaryLiveActivityEnabled)
        #expect(AppPreferences.summaryLiveActivityEnabled == false)
    }
}
