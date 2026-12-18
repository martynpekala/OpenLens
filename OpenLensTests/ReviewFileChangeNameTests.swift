import Testing
@testable import OpenLens

struct ReviewFileChangeNameTests {
    private func file(_ path: String) -> ReviewFileChange {
        ReviewFileChange(path: path, status: "M", additions: 1, deletions: 2, beforeText: nil, afterText: nil)
    }

    @Test func splitsNameAndDirectory() {
        let change = file("OpenLens/Views/Review/ReviewRootView.swift")
        #expect(change.fileName == "ReviewRootView.swift")
        #expect(change.directoryPath == "OpenLens/Views/Review")
    }

    @Test func rootFileHasNoDirectory() {
        let change = file("README.md")
        #expect(change.fileName == "README.md")
        #expect(change.directoryPath == nil)
    }

    @Test func identicalNamesStayDistinguishable() {
        let a = file("App/Views/Index.swift")
        let b = file("App/Models/Index.swift")
        #expect(a.fileName == b.fileName)
        #expect(a.directoryPath != b.directoryPath)
        #expect(a.path != b.path)
    }
}
