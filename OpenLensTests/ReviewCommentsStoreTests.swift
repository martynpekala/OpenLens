import Foundation
import Testing
@testable import OpenLens

@MainActor
struct ReviewCommentsStoreTests {
    private let key = ReviewCommentsStore.Key(connectionID: "c1", sessionID: "s1")

    private func comment(_ file: String, _ body: String, fingerprint: String = "f1") -> ReviewCommentsStore.Comment {
        .init(id: UUID(), filePath: file, location: "added, new lines 1", body: body, fingerprint: fingerprint)
    }

    private func filled() -> ReviewCommentsStore {
        let store = ReviewCommentsStore()
        store.add(comment("A.swift", "one"), to: key)
        store.add(comment("A.swift", "two"), to: key)
        store.add(comment("B.swift", "three"), to: key)
        return store
    }

    private struct Boom: Error {}

    @Test func threeCommentsInTwoFilesGoOutAsOneMessage() async {
        let store = filled()
        var sent: [(String, String)] = []
        await store.send(key) { sessionID, text, _ in sent.append((sessionID, text)) }

        #expect(sent.count == 1)
        #expect(sent[0].0 == "s1")
        #expect(sent[0].1.contains("3 comments"))
        for word in ["one", "two", "three"] { #expect(sent[0].1.contains(word)) }
        #expect(store.comments(for: key).isEmpty)
        #expect(store.sendState(for: key) == .sent)
    }

    @Test func commentsBelongToTheirSession() {
        let store = filled()
        let other = ReviewCommentsStore.Key(connectionID: "c1", sessionID: "s2")
        #expect(store.comments(for: other).isEmpty)
        #expect(store.comments(for: key).count == 3)
        store.add(comment("C.swift", "x"), to: other)
        #expect(store.comments(for: key).count == 3)
    }

    @Test func rejectedSendKeepsCommentsAndDoesNotRetry() async {
        let store = filled()
        var attempts = 0
        await store.send(key) { _, _, _ in
            attempts += 1
            throw OpenCodeError.notConnected
        }
        #expect(attempts == 1)
        #expect(store.comments(for: key).count == 3)
        if case .failed = store.sendState(for: key) {} else { Issue.record("expected failed") }
    }

    @Test func lostConfirmationIsUnconfirmedAndKeepsComments() async {
        let store = filled()
        var attempts = 0
        await store.send(key) { _, _, _ in
            attempts += 1
            throw Boom()
        }
        #expect(attempts == 1)
        #expect(store.comments(for: key).count == 3)
        if case .unconfirmed = store.sendState(for: key) {} else { Issue.record("expected unconfirmed") }
    }

    @Test func manualResendReusesMessageIDUntilTextChanges() async {
        let store = filled()
        var ids: [String] = []
        await store.send(key) { _, _, id in ids.append(id); throw Boom() }
        await store.send(key) { _, _, id in ids.append(id); throw Boom() }
        #expect(ids[0] == ids[1])

        let first = store.comments(for: key)[0]
        store.update(first.id, body: "changed", in: key)
        #expect(store.sendState(for: key) == .idle)
        await store.send(key) { _, _, id in ids.append(id) }
        #expect(ids[2] != ids[0])
    }

    @Test func editAndDelete() {
        let store = filled()
        let first = store.comments(for: key)[0]
        store.update(first.id, body: "edited", in: key)
        #expect(store.comments(for: key)[0].body == "edited")
        store.remove(first.id, from: key)
        #expect(store.comments(for: key).count == 2)
    }

    @Test func changedOrMissingFilesMarkCommentsStale() {
        let store = filled()
        let stale = store.staleCommentIDs(for: key, currentFingerprints: ["A.swift": "f1", "B.swift": "f2"])
        #expect(stale.count == 1)
        let gone = store.staleCommentIDs(for: key, currentFingerprints: ["A.swift": "f1"])
        #expect(gone.count == 1)
        let id = store.comments(for: key)[2].id
        store.markChecked(id, fingerprint: "f2", in: key)
        #expect(store.staleCommentIDs(for: key, currentFingerprints: ["A.swift": "f1", "B.swift": "f2"]).isEmpty)
    }
}
