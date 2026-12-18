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

    @Test func paginationReusesCanonicalOrderAndRefreshReplacesIndexedRows() throws {
        let chat = ChatClient(demoMode: true)
        let context = try JSONDecoder().decode(SessionContextEntry.self, from: Data(
            #"{"id":"c","type":"compaction","title":"Compacted"}"#.utf8
        ))
        let first = ChatMessage(id: "a", role: .user, content: "first")
        let last = ChatMessage(id: "b", role: .user, content: "last")
        chat.displayLimit = 2
        chat.replaceTranscript(SessionTranscript(messages: [first, last], contextEntries: [context],
                                                 entryOrder: ["a", "removed", "c", "b", "b"]))
        #expect(chat.displayedEntryOrder == ["c", "b"])
        #expect(chat.displayedMessages.map(\.id) == ["b"])
        chat.loadEarlierMessages()
        #expect(chat.displayedEntryOrder == ["a", "c", "b"])
        let replacement = ChatMessage(id: "b", role: .user, content: "edited")
        chat.messages = [replacement]
        #expect(chat.displayedEntryOrder == ["c", "b"])
        #expect(chat.displayedMessages.first === replacement)
    }

    @Test func expansionStoreRemembersAndEvictsOldestEntries() {
        let list = UUID()
        func key(_ row: String, session: String = "s") -> MarkdownExpansionKey {
            MarkdownExpansionKey(scope: MarkdownRowScope(list: list, session: session, row: row), document: 1)
        }
        let first = key("row")
        MarkdownExpansionStore.set(32, for: first)
        #expect(MarkdownExpansionStore.count(for: first) == 32)
        #expect(MarkdownExpansionStore.count(for: key("second")) == nil)
        #expect(MarkdownExpansionStore.count(for: key("row", session: "other")) == nil)
        #expect(MarkdownExpansionStore.count(for: first.block(0)) == nil)
        for index in 0..<300 { MarkdownExpansionStore.set(index, for: first.block(index)) }
        #expect(MarkdownExpansionStore.count(for: first) == nil)
        #expect(MarkdownExpansionStore.count(for: first.block(299)) == 299)
    }
}
