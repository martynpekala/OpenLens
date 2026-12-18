import Foundation
import Testing
@testable import OpenLens

@MainActor
struct ActivityMonitorTests {
    private func job(_ id: String, session: String, status: String = "running") -> OCV2Job {
        let json = #"{"kind":"shell","id":"\#(id)","sessionID":"\#(session)","status":"\#(status)","title":"t","command":"c","time":{"started":1000}}"#
        return try! JSONDecoder().decode(OCV2Job.self, from: Data(json.utf8))
    }

    private func entry(_ id: String, session: String, ending: BackgroundJobsService.JobEnding, at: TimeInterval) -> BackgroundJobsService.HistoryEntry {
        .init(job: job(id, session: session, status: "completed"), ending: ending, endedAt: Date(timeIntervalSince1970: at), isObservedOnly: ending == .unknown)
    }

    @Test func threeSessionsShowProgressDecisionsAndLastResultTogether() {
        let cards = ActivityMonitor.cards(
            runningJobs: [job("a", session: "s1"), job("b", session: "s2")],
            history: [entry("h", session: "s3", ending: .failed, at: 50)],
            pendingDecisionSessionIDs: ["s2"], parents: [:], pinned: []
        )
        #expect(cards.map(\.sessionID) == ["s2", "s1", "s3"])
        #expect(cards[0].runningJobs == 1 && cards[0].pendingDecisions == 1)
        #expect(cards[2].lastEnding == .failed)
    }

    @Test func subagentsAreFoldedIntoTheirRootOnce() {
        let cards = ActivityMonitor.cards(
            runningJobs: [job("a", session: "child"), job("b", session: "root")],
            history: [], pendingDecisionSessionIDs: ["child"], parents: ["child": "root"], pinned: []
        )
        #expect(cards.count == 1)
        #expect(cards[0].sessionID == "root")
        #expect(cards[0].runningJobs == 2)
        #expect(cards[0].pendingDecisions == 1)
    }

    @Test func pinnedSessionsStayFirstEvenWithoutActivity() {
        let cards = ActivityMonitor.cards(runningJobs: [job("a", session: "s1")], history: [], pendingDecisionSessionIDs: [], parents: [:], pinned: ["quiet"])
        #expect(cards.first?.sessionID == "quiet")
        #expect(cards.first?.hasActivity == false)
    }

    @Test func unknownEndingIsNotReportedAsSuccess() {
        let cards = ActivityMonitor.cards(runningJobs: [], history: [entry("h", session: "s", ending: .unknown, at: 1)], pendingDecisionSessionIDs: [], parents: [:], pinned: [])
        #expect(ActivityRootView.resultText(cards[0]).hasPrefix("Finished, result unknown"))
    }

    @Test func pinsRoundTrip() {
        #expect(ActivityMonitor.decodePins(ActivityMonitor.encodePins(["b", "a"])) == ["a", "b"])
        #expect(ActivityMonitor.decodePins("garbage").isEmpty)
    }
}
