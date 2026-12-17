import Testing
@testable import OpenLens

struct ChatTextScaleTests {
    @Test func defaultIsUnscaled() {
        #expect(ChatTextScale.defaultValue == 1)
        #expect(ChatTextScale.range.contains(ChatTextScale.defaultValue))
    }

    @Test(arguments: [(0.2, 0.8), (1.25, 1.25), (5.0, 1.8)])
    func clampsStoredValuesToTheSliderRange(stored: Double, expected: Double) {
        #expect(ChatTextScale.clamped(stored) == expected)
    }

    @Test func labelsShowWholePercentages() {
        #expect(ChatTextScale.percentLabel(1) == "100%")
        #expect(ChatTextScale.percentLabel(1.3000000000000003) == "130%")
        #expect(ChatTextScale.percentLabel(9) == "180%")
    }
}
