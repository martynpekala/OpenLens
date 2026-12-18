import Testing
@testable import OpenLens

struct WorkspaceChangesBalanceTests {
    @Test func unavailableStatusIsUnknownNotClean() {
        #expect(WorkspaceChangesBalance.make(source: .unavailable, files: 0, additions: 0, deletions: 0) == .unknown)
    }

    @Test func emptyGitStatusIsClean() {
        #expect(WorkspaceChangesBalance.make(source: .gitStatus, files: 0, additions: 0, deletions: 0) == .clean)
    }

    @Test func changesCarryTheBalance() {
        #expect(
            WorkspaceChangesBalance.make(source: .sessionDiffFallback, files: 3, additions: 40, deletions: 7)
                == .changes(files: 3, additions: 40, deletions: 7)
        )
    }
}
