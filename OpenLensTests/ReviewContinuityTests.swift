import CoreGraphics
import Testing
@testable import OpenLens

@MainActor
struct ReviewContinuityTests {
    private func session(_ id: String) -> OCSession {
        OCSession(id: id, title: id, time: .init(created: 0, updated: 0))
    }

    private func populated() -> ReviewContinuity {
        let continuity = ReviewContinuity()
        continuity.bind(connectionID: "server-a")
        continuity.select(session: session("s1"))
        continuity.select(scopeID: "update-2", lastUpdateScopeID: "update-2")
        continuity.select(fileID: "a.swift", isViewing: true)
        continuity.recordOffset(420, forFile: "a.swift")
        return continuity
    }

    @Test func keepsFileScopeAndOffsetForTheSameSession() {
        let continuity = populated()
        let scope = continuity.restorableScope(sessionID: "s1", validScopeIDs: ["__session__", "update-2"])
        #expect(scope?.scopeID == "update-2")
        #expect(continuity.fileID == "a.swift")
        #expect(continuity.isViewingFile)
        #expect(continuity.offset(forFile: "a.swift") == 420)
    }

    @Test func otherSessionNeverRestoresScope() {
        let continuity = populated()
        #expect(continuity.restorableScope(sessionID: "s2", validScopeIDs: ["__session__", "update-2"]) == nil)
    }

    @Test func switchingSessionClearsFileAndOffsets() {
        let continuity = populated()
        continuity.select(session: session("s2"))
        #expect(continuity.fileID == nil)
        #expect(!continuity.isViewingFile)
        #expect(continuity.offset(forFile: "a.swift") == 0)
    }

    @Test func switchingServerClearsEverything() {
        let continuity = populated()
        continuity.bind(connectionID: "server-b")
        #expect(continuity.session == nil)
        #expect(continuity.fileID == nil)
        #expect(continuity.restorableScope(sessionID: "s1", validScopeIDs: ["update-2"]) == nil)
    }

    @Test func bindingTheSameServerKeepsState() {
        let continuity = populated()
        continuity.bind(connectionID: "server-a")
        #expect(continuity.fileID == "a.swift")
    }

    @Test func changingScopeDropsStaleFile() {
        let continuity = populated()
        continuity.select(scopeID: "__session__", lastUpdateScopeID: "update-2")
        #expect(continuity.fileID == nil)
        #expect(!continuity.isViewingFile)
    }

    @Test func vanishedScopeIsNotRestored() {
        let continuity = populated()
        #expect(continuity.restorableScope(sessionID: "s1", validScopeIDs: ["__session__"]) == nil)
    }
}
