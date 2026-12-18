import Foundation
import Testing
@testable import OpenLens

/// The chat picker lists only models that can run a chat, and follows the
/// server's catalog as plugins finish loading.
@MainActor
struct ChatModelCatalogTests {
    private static let mixedCatalog = """
    [{"id":"chat-a","providerID":"p","name":"Chat A","type":"chat"},
     {"id":"untyped","providerID":"p","name":"Untyped"},
     {"id":"voice","providerID":"p","name":"Voice","type":"speech"},
     {"id":"ears","providerID":"p","name":"Ears","type":"transcription"},
     {"id":"pic","providerID":"p","name":"Pic","type":"image"},
     {"id":"future","providerID":"p","name":"Future","type":"hologram"}]
    """

    // MARK: - Decoding

    @Test func decodesTheModelType() throws {
        let typed = try JSONDecoder().decode(
            OCV2ModelInfo.self, from: Data(#"{"id":"m","providerID":"p","type":"speech"}"#.utf8))
        let untyped = try JSONDecoder().decode(
            OCV2ModelInfo.self, from: Data(#"{"id":"m","providerID":"p"}"#.utf8))
        #expect(typed.type == "speech")
        #expect(untyped.type == nil)
    }

    // MARK: - Filtering

    @Test func pickerKeepsOnlyChatAndUntypedModels() async throws {
        let server = CatalogFakeServer(models: Self.mixedCatalog)
        let chat = try await Self.makeChat(server: server)
        await chat.loadProviders()

        #expect(Set(chat.availableModels.map(\.modelID)) == ["chat-a", "untyped"])
    }

    @Test func unknownTypesStayOutOfThePicker() async throws {
        let server = CatalogFakeServer(models: Self.mixedCatalog)
        let chat = try await Self.makeChat(server: server)
        await chat.loadProviders()

        #expect(!chat.availableModels.contains { $0.modelID == "future" })
        #expect(!chat.availableModels.contains { $0.modelID == "voice" })
    }

    @Test func aSessionOnAHiddenModelStillShowsItAsSelected() async throws {
        let server = CatalogFakeServer(models: Self.mixedCatalog)
        let chat = try await Self.makeChat(server: server)
        await chat.loadProviders()
        chat.selectedProviderID = "p"
        chat.selectedModelID = "voice"

        #expect(chat.selectedModel?.modelID == "voice")
        #expect(!chat.availableModels.contains { $0.modelID == "voice" })
    }

    // MARK: - Refresh

    @Test func catalogEventsTriggerOneDebouncedReload() async throws {
        let server = CatalogFakeServer(models: "[]")
        let chat = try await Self.makeChat(server: server)
        chat.catalogRefreshDebounce = .milliseconds(30)
        await chat.loadProviders()
        let baseline = await server.modelRequests

        for type in ["model.updated", "provider.updated", "plugin.updated", "models-dev.refreshed"] {
            chat.receiveStreamEvent(.raw(OCEvent(type: type, properties: nil)))
        }
        await server.setModels(Self.mixedCatalog)
        try await Self.waitUntil { !chat.availableModels.isEmpty }
        try await Task.sleep(for: .milliseconds(120))

        #expect(await server.modelRequests == baseline + 1)
        #expect(Set(chat.availableModels.map(\.modelID)) == ["chat-a", "untyped"])
    }

    @Test func aReloadInProgressIsNotDuplicatedAndALateResponseCannotOverwriteANewerOne() async throws {
        let server = CatalogFakeServer(models: #"[{"id":"old","providerID":"p"}]"#)
        let chat = try await Self.makeChat(server: server)
        await chat.loadProviders()
        await server.holdNextModelResponse()
        let baseline = await server.modelRequests

        let first = Task { await chat.refreshCatalog() }
        try await Self.waitUntil { await server.isHolding }
        await server.setModels(#"[{"id":"new","providerID":"p"}]"#)
        await chat.refreshCatalog() // queued behind the in-flight one
        #expect(await server.modelRequests == baseline + 1)

        await server.release()
        await first.value
        #expect(chat.availableModels.map(\.modelID) == ["new"])
        #expect(await server.modelRequests == baseline + 2)
    }

    @Test func anEmptyCatalogReadsAsLoadingUntilModelsArrive() async throws {
        let server = CatalogFakeServer(models: "[]")
        let chat = try await Self.makeChat(server: server)
        await chat.loadProviders()
        #expect(chat.availableModels.isEmpty)
        #expect(chat.isCatalogLoadingFromServer)

        await server.setModels(Self.mixedCatalog)
        await chat.refreshCatalog()
        #expect(!chat.isCatalogLoadingFromServer)
    }

    // MARK: - Helpers

    private static func makeChat(server: CatalogFakeServer) async throws -> ChatClient {
        let api = OpenCodeClient(baseURL: URL(string: "https://example.com")!, transport: server)
        let connection = ConnectionManager(testClient: api, capabilities: try await api.probeCapabilities())
        return ChatClient(
            connection: connection, liveActivity: TestLiveActivityProvider(),
            sessionsService: SessionsService(connection: connection), messagesService: MessagesService(connection: connection),
            providersService: ProvidersService(connection: connection), questionService: QuestionService(connection: connection),
            savedConnectionsStore: SavedConnectionsStore(initialConnections: []), recordedReplayStore: RecordedReplayStore()
        )
    }

    private static func waitUntil(_ condition: @MainActor () async -> Bool) async throws {
        for _ in 0..<200 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for condition")
    }
}

private actor CatalogFakeServer: OpenCodeTransport {
    private var models: String
    private(set) var modelRequests = 0
    private var holdsNext = false
    private var waiter: CheckedContinuation<Void, Never>?

    init(models: String) { self.models = models }

    var isHolding: Bool { waiter != nil }
    func setModels(_ json: String) { models = json }
    func holdNextModelResponse() { holdsNext = true }
    func release() {
        waiter?.resume()
        waiter = nil
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url!
        func respond(_ json: String) -> (Data, URLResponse) {
            (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let location = #""location":{"directory":"/workspace","project":{"id":"p","directory":"/workspace"}}"#
        switch url.path {
        case "/api/info":
            return respond(#"{"version":"2.6.1"}"#)
        case "/api/model":
            modelRequests += 1
            let body = models
            if holdsNext {
                holdsNext = false
                await withCheckedContinuation { waiter = $0 }
            }
            return respond(#"{\#(location),"data":\#(body)}"#)
        case "/api/provider":
            return respond(#"{\#(location),"data":[{"id":"p","name":"P"}]}"#)
        default:
            return respond(#"{"data":{}}"#)
        }
    }

    nonisolated func makeEventStream(
        request: URLRequest,
        deliveryQueue: DispatchQueue,
        callbacks: OpenCodeEventStreamCallbacks
    ) -> any OpenCodeEventStream {
        CatalogUnusedStream()
    }
}

private final class CatalogUnusedStream: OpenCodeEventStream, @unchecked Sendable {
    func start() {}
    func suspend() {}
    func resume() {}
    func cancel() {}
}
