import Foundation
import Testing
@testable import OpenLens

@MainActor
struct IntentSupportTests {
    private let now = Date(timeIntervalSince1970: 10_000)

    @Test func freshSnapshotIsSpokenWithoutAnAge() {
        let s = IntentSnapshot(working: 2, waiting: 1, updatedAt: now.addingTimeInterval(-30), serverName: "Laptop")
        #expect(IntentStore.spokenSummary(s, now: now) == "2 sessions are working and 1 decision is waiting.")
    }

    @Test func oldSnapshotStatesItsAgeAndIsNotPresentedAsCurrent() {
        let s = IntentSnapshot(working: 1, waiting: 0, updatedAt: now.addingTimeInterval(-3 * 3600), serverName: nil)
        let text = IntentStore.spokenSummary(s, now: now)
        #expect(text.contains("3 hours ago"))
        #expect(text.contains("Open OpenLens to refresh"))
    }

    @Test func missingSnapshotSaysThereIsNoInformation() {
        #expect(IntentStore.spokenSummary(nil, now: now).contains("no recent activity information"))
    }

    @Test func spokenTextNeverContainsAnythingButCounts() {
        let s = IntentSnapshot(working: 1, waiting: 1, updatedAt: now, serverName: "secret-host")
        #expect(!IntentStore.spokenSummary(s, now: now).contains("secret-host"))
    }

    @Test func sameProjectNameOnTwoServersAreDifferentEntities() {
        let a = SavedConnection(id: "a", serverURL: "10.0.0.1:4096", username: "u", password: "p")
        let b = SavedConnection(id: "b", serverURL: "10.0.0.2:4096", username: "u", password: "p")
        let one = ProjectEntity.make(connection: a, directory: "/work/app")
        let two = ProjectEntity.make(connection: b, directory: "/work/app")
        #expect(one.id != two.id)
        #expect(one.name == two.name)
        #expect(one.connectionID == "a" && one.directory == "/work/app")
        #expect(one.serverName != two.serverName)
    }

    @Test func pendingRequestIsConsumedOnceAndExpires() {
        let defaults = UserDefaults(suiteName: "IntentSupportTests-\(UUID().uuidString)")!
        IntentStore.savePending(PendingProjectOpen(connectionID: "a", directory: "/x", requestedAt: now), defaults: defaults)
        #expect(IntentStore.takePending(now: now.addingTimeInterval(5), defaults: defaults)?.directory == "/x")
        #expect(IntentStore.takePending(now: now.addingTimeInterval(5), defaults: defaults) == nil)
        IntentStore.savePending(PendingProjectOpen(connectionID: "a", directory: "/x", requestedAt: now), defaults: defaults)
        #expect(IntentStore.takePending(now: now.addingTimeInterval(3600), defaults: defaults) == nil)
    }
}
