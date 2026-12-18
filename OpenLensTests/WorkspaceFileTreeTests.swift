import Foundation
import Testing
@testable import OpenLens

@MainActor
struct WorkspaceFileTreeTests {
    private func entry(_ path: String, dir: Bool = false) -> RepositoryEntry {
        RepositoryEntry(path: path, name: (path as NSString).lastPathComponent, isDirectory: dir)
    }

    private func makeTree(files: [String: [RepositoryEntry]] = [:], content: [String: String] = [:]) -> WorkspaceFileTree {
        let tree = WorkspaceFileTree()
        tree.listEntries = { path in files[path] ?? [] }
        tree.readFile = { path in
            guard let text = content[path] else { throw OpenCodeError.httpError(statusCode: 404) }
            return text
        }
        tree.bind(directory: "/p", revision: 1)
        return tree
    }

    @Test func foldersOpenOnDemandAndStayOpenWhenMovingBetweenFiles() async {
        let tree = makeTree(
            files: ["": [entry("src", dir: true), entry("README.md")], "src": [entry("src/a.swift"), entry("src/b.swift")]],
            content: ["src/a.swift": "A", "src/b.swift": "B"]
        )
        await tree.loadRootIfNeeded()
        #expect(tree.visibleRows().map(\.id) == ["src", "README.md"])
        await tree.toggle("src")
        #expect(tree.visibleRows().map(\.id) == ["src", "src/a.swift", "src/b.swift", "README.md"])
        await tree.select("src/a.swift")
        await tree.select("src/b.swift")
        #expect(tree.file == .text("B"))
        #expect(tree.expanded.contains("src"))
    }

    @Test func projectSwitchDropsEverythingAndLateAnswers() async {
        let tree = WorkspaceFileTree()
        tree.listEntries = { _ in [] }
        tree.readFile = { _ in
            try await Task.sleep(for: .milliseconds(80))
            return "old project"
        }
        tree.bind(directory: "/a", revision: 1)
        let pending = Task { await tree.select("x.txt") }
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(10))
        tree.bind(directory: "/b", revision: 2)
        await pending.value
        #expect(tree.selectedPath == nil)
        #expect(tree.file == nil)
    }

    @Test func fileStatesForBinaryLargeMissingAndFailure() async {
        #expect(WorkspaceFileTree.state(for: OpenCodeError.invalidPayload(AppText.repositoryFileNotText)) == .binary)
        #expect(WorkspaceFileTree.state(for: OpenCodeError.httpError(statusCode: 404)) == .missing)
        if case .failed = WorkspaceFileTree.state(for: OpenCodeError.httpError(statusCode: 500)) {} else { Issue.record("expected failed") }
        let big = String(repeating: "x", count: WorkspaceFileTree.maximumCharacters + 1)
        let state = await WorkspaceFileTree.readState { big }
        #expect(state == .tooLarge(big.count))
    }

    @Test func failedFolderCanBeRetried() async {
        var attempts = 0
        let tree = WorkspaceFileTree()
        tree.listEntries = { _ in
            attempts += 1
            if attempts == 1 { throw OpenCodeError.notConnected }
            return [RepositoryEntry(path: "a.txt", name: "a.txt", isDirectory: false)]
        }
        tree.bind(directory: "/p", revision: 1)
        await tree.loadRootIfNeeded()
        if case .failed? = tree.folders[""] {} else { Issue.record("expected failed") }
        await tree.retry(folder: "")
        #expect(tree.visibleRows().map(\.id) == ["a.txt"])
    }
}
