import Foundation
import Testing
@testable import OpenLens

@MainActor
struct ContextWindowServiceTests {
    @Test func readsTheServersLimitAndCompactionPoint() async throws {
        let transport = ContextTransport(bodies: [ContextTransport.usage(seq: 5, measured: 120_000, limit: 432_000, trigger: 367_200)])
        let (service, client) = try await make(transport)
        await service.refresh(sessionID: "ses_1", client: client)
        let window = try #require(service.window(for: "ses_1"))
        #expect(window.measured == 120_000)
        #expect(window.limit == 432_000)
        #expect(window.compactionTrigger == 367_200)
        #expect(service.window(for: "ses_2") == nil)
    }

    @Test func missingMeasuredStaysUnknown() async throws {
        let transport = ContextTransport(bodies: [#"{"data":{"sessionID":"ses_1","throughSeq":1,"window":{"limit":1000}}}"#])
        let (service, client) = try await make(transport)
        await service.refresh(sessionID: "ses_1", client: client)
        #expect(service.window(for: "ses_1")?.measured == nil)
    }

    @Test func missingCompactionCountIsNotZero() async throws {
        let transport = ContextTransport(bodies: [
            #"{"data":{"sessionID":"ses_1","throughSeq":1,"window":{"measured":10,"limit":100}}}"#,
            #"{"data":{"sessionID":"ses_1","throughSeq":2,"compactionCount":0,"window":{"measured":10,"limit":100}}}"#,
        ])
        let (service, client) = try await make(transport)
        await service.refresh(sessionID: "ses_1", client: client)
        #expect(service.window(for: "ses_1")?.compactionCount == nil)
        await service.refresh(sessionID: "ses_1", client: client)
        #expect(service.window(for: "ses_1")?.compactionCount == 0)
    }

    @Test func fullPartialAndUnavailableResponses() async throws {
        let transport = ContextTransport(bodies: [
            ContextTransport.usage(seq: 1, measured: 50, limit: 100, trigger: 90, compactions: 2),
            #"{"data":{"sessionID":"ses_1","throughSeq":2}}"#,
        ])
        let (service, client) = try await make(transport)
        await service.refresh(sessionID: "ses_1", client: client)
        let full = try #require(service.window(for: "ses_1"))
        #expect(full.measured == 50 && full.compactionCount == 2)
        await service.refresh(sessionID: "ses_1", client: client)
        let partial = try #require(service.window(for: "ses_1"))
        #expect(partial.measured == nil && partial.limit == nil && partial.compactionCount == nil)

        let none = ContextTransport(bodies: [], status: 404)
        let (other, otherClient) = try await make(none)
        await other.refresh(sessionID: "ses_1", client: otherClient)
        #expect(other.window(for: "ses_1") == nil)
    }

    @Test func staleThroughSeqDoesNotReplaceANewerResponse() async throws {
        let transport = ContextTransport(bodies: [
            ContextTransport.usage(seq: 9, measured: 90, limit: 1000, trigger: 850),
            ContextTransport.usage(seq: 4, measured: 40, limit: 1000, trigger: 850),
        ])
        let (service, client) = try await make(transport)
        await service.refresh(sessionID: "ses_1", client: client)
        await service.refresh(sessionID: "ses_1", client: client)
        #expect(service.window(for: "ses_1")?.measured == 90)
    }

    @Test func reloadAfterCompactionShowsTheSmallerContext() async throws {
        let transport = ContextTransport(bodies: [
            ContextTransport.usage(seq: 9, measured: 360_000, limit: 432_000, trigger: 367_200),
            ContextTransport.usage(seq: 12, measured: 30_000, limit: 432_000, trigger: 367_200, compactions: 1),
        ])
        let (service, client) = try await make(transport)
        await service.refresh(sessionID: "ses_1", client: client)
        await service.refresh(sessionID: "ses_1", client: client)
        #expect(service.window(for: "ses_1")?.measured == 30_000)
        #expect(service.window(for: "ses_1")?.compactionCount == 1)
    }

    @Test func invalidateAllowsAnEarlierPointAfterARevert() async throws {
        let transport = ContextTransport(bodies: [
            ContextTransport.usage(seq: 9, measured: 90, limit: 1000, trigger: 850),
            ContextTransport.usage(seq: 4, measured: 40, limit: 1000, trigger: 850),
        ])
        let (service, client) = try await make(transport)
        await service.refresh(sessionID: "ses_1", client: client)
        service.invalidate()
        #expect(service.window(for: "ses_1") == nil)
        await service.refresh(sessionID: "ses_1", client: client)
        #expect(service.window(for: "ses_1")?.measured == 40)
    }

    @Test func unsupportedServerIsAskedOnce() async throws {
        let transport = ContextTransport(bodies: [], status: 404)
        let (service, client) = try await make(transport)
        await service.refresh(sessionID: "ses_1", client: client)
        await service.refresh(sessionID: "ses_1", client: client)
        #expect(service.window(for: "ses_1") == nil)
        #expect(await transport.usageRequests() == 1)
    }

    private func make(_ transport: ContextTransport) async throws -> (ContextWindowService, OpenCodeClient) {
        let client = OpenCodeClient(baseURL: URL(string: "https://example.com")!, transport: transport)
        _ = try await client.probeCapabilities()
        return (ContextWindowService(), client)
    }
}

actor ContextTransport: OpenCodeTransport {
    private var bodies: [String]
    private let status: Int
    private var served = 0

    init(bodies: [String], status: Int = 200) {
        self.bodies = bodies
        self.status = status
    }

    static func usage(seq: Int, measured: Int, limit: Int, trigger: Int, compactions: Int = 0) -> String {
        #"{"data":{"sessionID":"ses_1","throughSeq":\#(seq),"compacted":false,"compactionCount":\#(compactions),"estimatedTotal":\#(measured),"window":{"measured":\#(measured),"limit":\#(limit),"compactionTrigger":\#(trigger),"lastOutput":1,"lastReasoning":0},"buckets":[{"id":"future_bucket","tokens":1,"inTok":1,"outTok":0,"count":1,"items":[]}],"steps":[]}}"#
    }

    func usageRequests() -> Int { served }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url!
        var code = 200
        var body = #"{"version":"2.4.6"}"#
        if url.path.hasSuffix("/context/usage") {
            served += 1
            code = status
            body = status == 200 ? bodies.removeFirst() : #"{"message":"missing"}"#
        }
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!)
    }

    nonisolated func makeEventStream(
        request: URLRequest, deliveryQueue: DispatchQueue, callbacks: OpenCodeEventStreamCallbacks
    ) -> any OpenCodeEventStream { JobsEventStream() }
}
