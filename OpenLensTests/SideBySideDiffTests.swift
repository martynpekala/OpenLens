import CoreGraphics
import Testing
@testable import OpenLens

struct SideBySideDiffTests {
    private func rows(before: String, after: String) -> [SideBySideRow] {
        SideBySideBuilder.rows(from: UnifiedDiffBuilder.makeHunks(before: before, after: after, contextSize: 1))
            .filter { $0.header == nil }
    }

    @Test func replacedLinesFaceEachOther() {
        let result = rows(before: "a\nold\nz", after: "a\nnew\nz")
        let changed = result.first { $0.left?.kind == .removed }
        #expect(changed?.left?.text == "old")
        #expect(changed?.right?.text == "new")
    }

    @Test func manyInsertedLinesKeepFollowingCodeAligned() {
        let result = rows(before: "a\nb\nc", after: "a\nx1\nx2\nx3\nb\nc")
        let context = result.filter { $0.left != nil && $0.left?.kind == .context }
        for row in context {
            #expect(row.left?.text == row.right?.text)
            #expect(row.left?.oldLineNumber != nil && row.right?.newLineNumber != nil)
        }
        let inserted = result.filter { $0.left == nil }
        #expect(inserted.map { $0.right?.text } == ["x1", "x2", "x3"])
    }

    @Test func removedLinesFaceEmptyCells() {
        let result = rows(before: "a\nr1\nr2\nb", after: "a\nb")
        let removed = result.filter { $0.right == nil }
        #expect(removed.map { $0.left?.text } == ["r1", "r2"])
    }

    @Test func lineNumbersBelongToTheirSide() {
        let result = rows(before: "a\nold\nz", after: "a\nnew\nz")
        let changed = result.first { $0.left?.kind == .removed }
        #expect(changed?.left?.oldLineNumber == 2)
        #expect(changed?.right?.newLineNumber == 2)
    }

    @Test func sideBySideNeedsBothVersionsAndWidth() {
        let both = ReviewFileChange(path: "A.swift", status: "modified", additions: 1, deletions: 1, beforeText: "a", afterText: "b", patchHunks: [])
        let added = ReviewFileChange(path: "B.swift", status: "added", additions: 1, deletions: 0, beforeText: nil, afterText: "b", patchHunks: [])
        #expect(FileDiffDetailView.availableModes(for: both, width: 800).contains(.sideBySide))
        #expect(!FileDiffDetailView.availableModes(for: both, width: 500).contains(.sideBySide))
        #expect(!FileDiffDetailView.availableModes(for: both).contains(.sideBySide))
        #expect(!FileDiffDetailView.availableModes(for: added, width: 800).contains(.sideBySide))
    }
}
