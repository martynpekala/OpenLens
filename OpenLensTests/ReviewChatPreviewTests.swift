import Testing
@testable import OpenLens

struct ReviewChatPreviewTests {
    @Test func emptyMessagesAreSkipped() {
        let result = ReviewChatPreview.previewMessages(from: [("1", true, "hi"), ("2", false, "  \n"), ("3", false, "ok")])
        #expect(result.map(\.id) == ["1", "3"])
    }

    @Test func onlyTheLatestMessagesAreKept() {
        let many = (0..<100).map { ("m\($0)", $0 % 2 == 0, "text \($0)") }
        let result = ReviewChatPreview.previewMessages(from: many)
        #expect(result.count == ReviewChatPreview.visibleMessageLimit)
        #expect(result.last?.id == "m99")
    }

    @Test func rolesAreKept() {
        let result = ReviewChatPreview.previewMessages(from: [("1", true, "q"), ("2", false, "a")])
        #expect(result.map(\.isUser) == [true, false])
    }
}
