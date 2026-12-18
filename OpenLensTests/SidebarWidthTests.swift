import CoreGraphics
import Testing
@testable import OpenLens

struct SidebarWidthTests {
    @Test func staysInsideTheAbsoluteLimits() {
        #expect(SidebarWidth.clamped(100, containerWidth: 1400) == SidebarWidth.minimum)
        #expect(SidebarWidth.clamped(900, containerWidth: 1400) == SidebarWidth.maximum)
        #expect(SidebarWidth.clamped(340, containerWidth: 1400) == 340)
    }

    @Test func detailKeepsItsMinimumWhenTheWindowShrinks() {
        // 800 wide: 800 - 420 = 380 left for the sidebar.
        #expect(SidebarWidth.clamped(480, containerWidth: 800) == 380)
        // Too small for both minimums: the sidebar keeps its own minimum.
        #expect(SidebarWidth.clamped(400, containerWidth: 600) == SidebarWidth.minimum)
    }

    @Test func unknownContainerWidthOnlyUsesAbsoluteLimits() {
        #expect(SidebarWidth.clamped(450, containerWidth: 0) == 450)
    }

    @Test func presetsAreValid() {
        for preset in [SidebarWidth.narrow, SidebarWidth.defaultWidth, SidebarWidth.wide] {
            #expect(SidebarWidth.clamped(preset, containerWidth: 1400) == preset)
        }
    }
}
