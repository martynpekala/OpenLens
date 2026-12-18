import Foundation
import Testing
@testable import OpenLens

@MainActor
struct SinceLastVisitTests {
    private func entry(_ id: String, assistant: Bool, failed: Int = 0, streaming: Bool = false, t: TimeInterval) -> SinceLastVisitReport.Entry {
        .init(id: id, isAssistant: assistant, isStreaming: streaming, failedSteps: failed, createdAt: Date(timeIntervalSince1970: t))
    }

    private let marker = SessionVisitStore.Marker(lastSeenMessageID: "m2", seenAt: Date(timeIntervalSince1970: 20))

    @Test func countsRepliesAndFailuresAfterTheMarker() {
        let entries = [entry("m1", assistant: false, t: 10), entry("m2", assistant: true, t: 20),
                       entry("m3", assistant: false, t: 30), entry("m4", assistant: true, failed: 2, t: 40),
                       entry("m5", assistant: true, streaming: true, t: 50)]
        let report = SinceLastVisitReport.make(entries: entries, marker: marker, waitingForYou: true)
        #expect(report.newReplies == 1)
        #expect(report.failedSteps == 2)
        #expect(report.waitingForYou)
        #expect(report.firstNewMessageID == "m3")
        #expect(!report.historyIncomplete)
    }

    @Test func nothingNewAfterTheMarkerIsEmpty() {
        let report = SinceLastVisitReport.make(entries: [entry("m2", assistant: true, t: 20)], marker: marker, waitingForYou: false)
        #expect(report.isEmpty)
    }

    @Test func noMarkerReportsLastActivityOnly() {
        let report = SinceLastVisitReport.make(entries: [entry("m1", assistant: true, t: 10)], marker: nil, waitingForYou: false)
        #expect(report.boundary == .unknown(lastActivity: Date(timeIntervalSince1970: 10)))
        #expect(report.newReplies == 0)
    }

    @Test func boundaryOutsideLoadedHistoryIsMarkedIncomplete() {
        let report = SinceLastVisitReport.make(entries: [entry("m9", assistant: true, t: 90)], marker: marker, waitingForYou: false)
        #expect(report.historyIncomplete)
        #expect(report.newReplies == 1)
    }

    @Test func markingSeenTwiceKeepsTheFirstTimeAndPersists() {
        let defaults = UserDefaults(suiteName: "SinceLastVisitTests-\(UUID().uuidString)")!
        let store = SessionVisitStore(defaults: defaults)
        store.markSeen(sessionID: "s", lastMessageID: "m1", at: Date(timeIntervalSince1970: 1))
        store.markSeen(sessionID: "s", lastMessageID: "m1", at: Date(timeIntervalSince1970: 99))
        #expect(store.marker(for: "s")?.seenAt == Date(timeIntervalSince1970: 1))
        #expect(SessionVisitStore(defaults: defaults).marker(for: "s")?.lastSeenMessageID == "m1")
    }
}
