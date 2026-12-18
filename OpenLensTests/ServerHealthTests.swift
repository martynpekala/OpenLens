import Foundation
import Testing
@testable import OpenLens

@MainActor
struct ServerHealthTests {
    @Test func authorizationProblemIsNotUnreachable() {
        #expect(ServerHealthReport.classify(OpenCodeError.httpError(statusCode: 401)) == .authorizationProblem)
        #expect(ServerHealthReport.classify(OpenCodeError.httpError(statusCode: 403)) == .authorizationProblem)
    }

    @Test func noAnswerAndUnexpectedAnswerAreDistinct() {
        if case .unreachable = ServerHealthReport.classify(URLError(.cannotConnectToHost)) {} else { Issue.record("expected unreachable") }
        if case .unreachable = ServerHealthReport.classify(OpenCodeError.notConnected) {} else { Issue.record("expected unreachable") }
        if case .failed = ServerHealthReport.classify(OpenCodeError.httpError(statusCode: 500)) {} else { Issue.record("expected failed") }
    }

    @Test func featuresAreUnknownWithoutCapabilities() {
        let features = ServerHealthReport.features(for: nil)
        #expect(features.allSatisfy { $0.support == .unknown })
    }

    @Test func v1AndV2StateTheirFeatureSupport() {
        let v1 = ServerHealthReport.features(for: .v1(OCHealthResponse(healthy: true, version: "1.0.0")))
        #expect(v1.allSatisfy { $0.support == .supported })
        let v2 = ServerHealthReport.features(for: .v2(OCV2ServerInfo(version: "2.0.0")))
        #expect(v2.allSatisfy { $0.support == .unsupported })
    }

    @Test func aReportBelongsToOneServer() async {
        let service = ServerHealthService()
        await service.refresh(serverKey: "http://a", client: nil)
        #expect(service.report(for: "http://a") != nil)
        #expect(service.report(for: "http://b") == nil)
        service.reset()
        #expect(service.report(for: "http://a") == nil)
    }

    @Test func noClientMeansUnreachableNotAZeroLatency() async {
        let service = ServerHealthService()
        await service.refresh(serverKey: "http://a", client: nil)
        let report = service.report(for: "http://a")
        if case .unreachable? = report?.reachability {} else { Issue.record("expected unreachable") }
        #expect(report?.latency == nil)
    }
}
