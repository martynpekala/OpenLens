import Foundation
import Testing
@testable import OpenLens

@MainActor
struct ChatRowStabilityTests {
    @Test func timelineItemsAreEqualForTheSameObjectsAndDifferOtherwise() {
        let message = ChatMessage(id: "m1", role: .user, content: "hi")
        let other = ChatMessage(id: "m1", role: .user, content: "hi")

        let a = ChatTimelineItem(id: "message-m1", content: .message(message))
        let b = ChatTimelineItem(id: "message-m1", content: .message(message))

        #expect(a == b)
        #expect(a != ChatTimelineItem(id: "message-m1", content: .message(other)))
        #expect(a != ChatTimelineItem(id: "message-m2", content: .message(message)))
        #expect(a != ChatTimelineItem(id: "message-m1", content: .turnFileChanges(message: message)))
        #expect(
            ChatTimelineItem(id: "x", content: .message(message), animatesSubagentStatus: true)
                != ChatTimelineItem(id: "x", content: .message(message), animatesSubagentStatus: false)
        )
    }

    @Test func rebuildingAnUnchangedTranscriptYieldsEqualTimelines() {
        let messages = [
            ChatMessage(id: "u1", role: .user, content: "question"),
            ChatMessage(id: "a1", role: .assistant, content: "answer"),
        ]

        let first = ChatTimeline.items(from: messages, showsThinking: false)
        let second = ChatTimeline.items(from: messages, showsThinking: false)

        #expect(first == second)
        #expect(first != ChatTimeline.items(from: Array(messages.dropLast()), showsThinking: false))
    }

    @Test func contextEntryChangesMakeTheItemDiffer() throws {
        func entry(_ status: String) throws -> SessionContextEntry {
            try JSONDecoder().decode(SessionContextEntry.self, from: Data(
                #"{"id":"c1","type":"compaction","title":"Compacted","summary":"s","status":"\#(status)"}"#.utf8
            ))
        }
        let running = ChatTimelineItem(id: "context-c1", content: .context(try entry("running")))

        #expect(running == ChatTimelineItem(id: "context-c1", content: .context(try entry("running"))))
        #expect(running != ChatTimelineItem(id: "context-c1", content: .context(try entry("done"))))
    }

    @Test func expansionStoreRemembersAndEvictsOldestEntries() {
        MarkdownExpansionStore.set(32, for: "doc-1")
        #expect(MarkdownExpansionStore.count(for: "doc-1") == 32)
        MarkdownExpansionStore.set(52, for: "doc-1")
        #expect(MarkdownExpansionStore.count(for: "doc-1") == 52)

        for index in 0..<300 { MarkdownExpansionStore.set(index, for: "fill-\(index)") }

        #expect(MarkdownExpansionStore.count(for: "doc-1") == nil)
        #expect(MarkdownExpansionStore.count(for: "fill-299") == 299)
        #expect(MarkdownExpansionStore.count(for: "never-set") == nil)
    }
}
