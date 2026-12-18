import Foundation
import Testing
@testable import OpenLens

@MainActor
struct ChatRepinTests {
    @Test func repinGuardAllowsOneRepinPerContentHeight() {
        var guardState = ChatRepinGuard()

        let r1 = guardState.allowRepin(contentHeight: 1000)
        #expect(r1)
        let r2 = guardState.allowRepin(contentHeight: 1000)
        #expect(!r2)
        let r3 = guardState.allowRepin(contentHeight: 1000.2)
        #expect(!r3)
        let r4 = guardState.allowRepin(contentHeight: 1040)
        #expect(r4)
        // Oscillating back to a height that was already repinned must not loop.
        let r5 = guardState.allowRepin(contentHeight: 1000)
        #expect(!r5)
    }

    @Test func repinGuardCapsConsecutiveRepinsAsBackstop() {
        var guardState = ChatRepinGuard()
        for step in 0..<ChatRepinGuard.maxConsecutiveRepins {
            let allowed = guardState.allowRepin(contentHeight: CGFloat(1000 + step * 10))
            #expect(allowed)
        }
        let r7 = guardState.allowRepin(contentHeight: 5000)
        #expect(!r7)
    }

    @Test func repinGuardReachingBottomResetsCapButNotSeenHeights() {
        var guardState = ChatRepinGuard()
        for step in 0..<ChatRepinGuard.maxConsecutiveRepins {
            _ = guardState.allowRepin(contentHeight: CGFloat(1000 + step * 10))
        }
        guardState.noteReachedBottom()

        let r8 = guardState.allowRepin(contentHeight: 5000)
        #expect(r8)
        let r9 = guardState.allowRepin(contentHeight: 1000)
        #expect(!r9)
    }

    @Test func repinGuardResetAllowsRepinAtPreviouslySeenHeight() {
        var guardState = ChatRepinGuard()
        let r10 = guardState.allowRepin(contentHeight: 1000)
        #expect(r10)
        guardState.reset()
        let r11 = guardState.allowRepin(contentHeight: 1000)
        #expect(r11)
        #expect(guardState.consecutiveRepins == 1)
    }
}
