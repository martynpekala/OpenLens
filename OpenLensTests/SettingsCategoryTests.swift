import Testing
@testable import OpenLens

struct SettingsCategoryTests {
    @Test func resolvesCategoriesByNameIgnoringCase() {
        #expect(SettingsCategory.resolve("Appearance") == .appearance)
        #expect(SettingsCategory.resolve("about") == .about)
        #expect(SettingsCategory.resolve("nonsense") == nil)
        #expect(SettingsCategory.resolve(nil) == nil)
    }

    @Test func everyCategoryHasATitleAndIcon() {
        for category in SettingsCategory.available {
            #expect(!category.title.isEmpty)
            #expect(!category.icon.isEmpty)
        }
    }

    @Test func developerIsOnlyAvailableInDebugBuilds() {
        #if DEBUG
        #expect(SettingsCategory.available.contains(.developer))
        #else
        #expect(!SettingsCategory.available.contains(.developer))
        #endif
    }
}
