import Foundation
import Testing
@testable import OpenLens

struct TranscriptReuseTests {
    private func server(_ id: String, text: String, role: String = "assistant") throws -> OCMessageWithParts {
        let json = #"{"info":{"id":"\#(id)","sessionID":"ses_1","role":"\#(role)"},"parts":[{"id":"\#(id)-p","sessionID":"ses_1","messageID":"\#(id)","type":"text","text":"\#(text)"}]}"#
        return try JSONDecoder().decode(OCMessageWithParts.self, from: Data(json.utf8))
    }

    private func prepared(_ messages: [OCMessageWithParts]) -> [PreparedTranscript.PreparedMessage] {
        PreparedTranscript(entries: messages.map(OCTranscriptEntry.message)).messages
    }

    @Test func fingerprintTracksTheServerSnapshot() throws {
        let a = prepared([try server("m1", text: "hello")])[0]
        let same = prepared([try server("m1", text: "hello")])[0]
        let edited = prepared([try server("m1", text: "hello!")])[0]

        #expect(a.fingerprint != nil)
        #expect(a.fingerprint == same.fingerprint)
        #expect(a.fingerprint != edited.fingerprint)
    }

    @MainActor
    @Test func preparedConversionMatchesDirectConversion() throws {
        let message = try server("m1", text: "hello")
        let viaPrepared = MessagesService.makeChatMessage(from: prepared([message])[0])
        let direct = MessagesService.convert(message)
        #expect(viaPrepared.content == direct.content && viaPrepared.id == direct.id)
        #expect(viaPrepared.sourceFingerprint != nil)
        #expect(direct.sourceFingerprint == nil)
    }

    @MainActor
    @Test func locallyMutatedMessageDoesNotMasqueradeAsTheServerSnapshot() async throws {
        let chat = ChatClient(demoMode: true)
        let snapshot = prepared([try server("m1", text: "original")])
        chat.messages = await chat.buildLoadedMessages(from: snapshot).messages
        chat.messages[0].content = "local edit"
        let refresh = await chat.buildLoadedMessages(from: snapshot)
        #expect(refresh.reusedIDs.isEmpty)
        #expect(refresh.messages.first?.content == "original")
    }

    @MainActor
    @Test func refreshKeepsUnchangedMessagesAndReplacesChangedOnes() async throws {
        let chat = ChatClient(demoMode: true)
        let first = await chat.buildLoadedMessages(from: prepared([
            try server("m1", text: "one"), try server("m2", text: "two"),
        ]))
        #expect(first.reusedIDs.isEmpty)
        chat.messages = first.messages

        let second = await chat.buildLoadedMessages(from: prepared([
            try server("m1", text: "one"), try server("m2", text: "two edited"), try server("m3", text: "three"),
        ]))

        #expect(second.messages[0] === first.messages[0])
        #expect(second.messages[1] !== first.messages[1])
        #expect(second.messages[1].content == "two edited")
        #expect(second.messages.map(\.id) == ["m1", "m2", "m3"])
        #expect(second.reusedIDs == ["m1"])
    }

    @MainActor
    @Test func streamingAndLocallyBuiltMessagesAreNeverReused() async throws {
        let chat = ChatClient(demoMode: true)
        let loaded = await chat.buildLoadedMessages(from: prepared([try server("m1", text: "one")]))
        let streaming = loaded.messages[0]
        streaming.isStreaming = true
        let local = ChatMessage(id: "m2", role: .assistant, content: "two")
        chat.messages = [streaming, local]

        let again = await chat.buildLoadedMessages(from: prepared([
            try server("m1", text: "one"), try server("m2", text: "two"),
        ]))

        #expect(again.reusedIDs.isEmpty)
        #expect(again.messages[0] !== streaming)
        #expect(again.messages[1] !== local)
    }
}
