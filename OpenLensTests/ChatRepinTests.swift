import Foundation
import Testing
@testable import OpenLens

@MainActor
struct ChatRepinTests {
    private func state(_ offset: CGFloat, height: CGFloat = 600, inset: CGFloat = 0) -> ChatScrollState {
        ChatScrollPolicy.state(contentHeight: 1000, containerHeight: height, contentOffsetY: offset,
                               topInset: 0, bottomInset: inset, settledBottomTolerance: 8, visibilityThreshold: 56)
    }

    @Test func scrollingOnlyPublishesThresholdCrossings() {
        #expect(state(10) == state(300))
        #expect(state(350) != state(300))
        #expect(state(391) != state(392))
        #expect(state(400) == state(408))
        #expect(state(409) != state(408))
        #expect(state(10) == state(10, height: 600.2))
        #expect(state(10) != state(10, inset: 100))
    }

    @Test func repeatedTargetsAreBlockedUntilReset() {
        var guardState = ChatRepinGuard()
        let attempts = [1000, 1000, 1040, 1000].map { guardState.allowRepin(target: $0) }
        #expect(attempts == [true, false, true, false])
        guardState.reset()
        let allowed = guardState.allowRepin(target: 1000)
        #expect(allowed)
    }

    @Test func transientBottomSamplesDoNotRearmCorrections() {
        var guardState = ChatRepinGuard()
        var corrections = 0
        for step in 0..<100 {
            for sample in [state(400), state(0, height: CGFloat(600 - step))] {
                if !sample.isAtBottom, guardState.allowRepin(target: sample.bottomTarget) { corrections += 1 }
            }
        }
        #expect(corrections == ChatRepinGuard.maximumRepins)
    }
}
