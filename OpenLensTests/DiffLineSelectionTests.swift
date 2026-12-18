import Testing
@testable import OpenLens

struct DiffLineSelectionTests {
    private func line(_ id: String, _ kind: UnifiedDiffLine.Kind, old: Int?, new: Int?, _ text: String) -> UnifiedDiffLine {
        UnifiedDiffLine(id: id, kind: kind, oldLineNumber: old, newLineNumber: new, text: text)
    }

    @Test func addedLinesDescribeTheNewSide() {
        let selection = DiffLineSelection(filePath: "A/B.swift", lines: [
            line("1", .added, old: nil, new: 12, "let a = 1"),
            line("2", .added, old: nil, new: 13, "let b = 2"),
        ])
        #expect(selection.side == .added)
        #expect(selection.locationDescription == "added, new lines 12–13")
        #expect(selection.draftText.contains("`A/B.swift`"))
        #expect(selection.draftText.contains("+let a = 1\n+let b = 2"))
    }

    @Test func removedLinesDescribeTheOldSide() {
        let selection = DiffLineSelection(filePath: "x", lines: [line("1", .removed, old: 7, new: nil, "gone")])
        #expect(selection.side == .removed)
        #expect(selection.locationDescription == "removed, old lines 7")
        #expect(selection.summary == "1 line")
    }

    @Test func mixedSelectionNamesBothRanges() {
        let selection = DiffLineSelection(filePath: "x", lines: [
            line("1", .removed, old: 5, new: nil, "old"),
            line("2", .added, old: nil, new: 5, "new"),
            line("3", .context, old: 6, new: 6, "same"),
        ])
        #expect(selection.side == .mixed)
        #expect(selection.locationDescription == "changed, old lines 5–6 → new lines 5–6")
        #expect(selection.summary == "3 lines")
    }

    @Test func pickerSelectsRangeBetweenTwoTaps() {
        var picker = DiffLinePicker()
        let ids = ["a", "b", "c", "d"]
        picker.tap("b", in: ids)
        #expect(picker.selectedIDs == ["b"])
        picker.tap("d", in: ids)
        #expect(picker.selectedIDs == ["b", "c", "d"])
        // A finished range starts over with the next tap.
        picker.tap("a", in: ids)
        #expect(picker.selectedIDs == ["a"])
    }

    @Test func pickerRangeWorksBackwardsAndTappingTheAnchorClears() {
        var picker = DiffLinePicker()
        let ids = ["a", "b", "c"]
        picker.tap("c", in: ids)
        picker.tap("a", in: ids)
        #expect(picker.selectedIDs == ["a", "b", "c"])
        picker.clear()
        picker.tap("b", in: ids)
        picker.tap("b", in: ids)
        #expect(picker.isEmpty)
    }

    @Test func pickerNeverSpansHunks() {
        var picker = DiffLinePicker()
        picker.tap("a", in: ["a", "b"])
        picker.tap("x", in: ["x", "y"])
        #expect(picker.selectedIDs == ["x"])
    }

    @Test func stagedDraftKeepsWhatWasAlreadyThere() {
        #expect(ChatClient.appendingDraft(nil, "Q") == "Q")
        #expect(ChatClient.appendingDraft("  ", "Q") == "Q")
        #expect(ChatClient.appendingDraft("half typed\n", "Q") == "half typed\n\nQ")
    }

    @MainActor
    @Test func stagingForAnotherSessionDoesNotTouchTheComposer() {
        let chat = ChatClient(demoMode: true)
        chat.currentSession = OCSession(id: "current", title: "c", time: .init(created: 0, updated: 0))
        chat.inputText = "my draft"
        chat.stageDraft("Question", forSessionID: "other")
        #expect(chat.inputText == "my draft")
        chat.stageDraft("More", forSessionID: "current")
        #expect(chat.inputText == "my draft\n\nMore")
    }
}
