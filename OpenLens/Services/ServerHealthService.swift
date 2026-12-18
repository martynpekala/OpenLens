import Foundation

/// What the app knows about the connected server, from safe reads only (the same `GET` used to negotiate the protocol).
/// Nothing here changes anything on the server, and a result belongs to one server: switching servers drops it.
nonisolated struct ServerHealthReport: Equatable, Sendable {
    enum Reachability: Equatable, Sendable {
        case reachable
        /// The server answered but refused the credentials.
        case authorizationProblem
        /// No answer at all.
        case unreachable(String)
        /// The server answered with something unexpected.
        case failed(String)
    }

    enum FeatureSupport: Equatable, Sendable {
        case supported
        case unsupported
        /// Nothing was learned about it.
        case unknown
    }

    struct Feature: Equatable, Sendable, Identifiable {
        let name: String
        let support: FeatureSupport
        var id: String { name }
    }

    let serverKey: String
    let reachability: Reachability
    let protocolVersion: String?
    let serverVersion: String?
    let latency: Duration?
    let checkedAt: Date
    let features: [Feature]

    static func classify(_ error: Error) -> Reachability {
        if let openCode = error as? OpenCodeError {
            switch openCode {
            case .httpError(let status), .apiError(let status, _):
                if status == 401 || status == 403 { return .authorizationProblem }
                return .failed(openCode.localizedDescription)
            case .notConnected:
                return .unreachable(openCode.localizedDescription)
            default:
                return .failed(openCode.localizedDescription)
            }
        }
        if error is URLError { return .unreachable((error as? URLError)?.localizedDescription ?? error.localizedDescription) }
        return .failed(error.localizedDescription)
    }

    /// Only features whose support the protocol states are reported as supported or unsupported.
    static func features(for capabilities: OpenCodeServerCapabilities?) -> [Feature] {
        let list: [(String, OpenCodeOptionalFeature)] = [
            ("Task lists", .todos),
            ("Session sharing", .sessionSharing),
            ("Synchronous prompts", .synchronousPrompt),
        ]
        return list.map { name, feature in
            guard let capabilities else { return Feature(name: name, support: .unknown) }
            return Feature(name: name, support: capabilities.supports(feature) ? .supported : .unsupported)
        }
    }
}

@MainActor
@Observable
final class ServerHealthService {
    private(set) var report: ServerHealthReport?
    private(set) var isRefreshing = false
    @ObservationIgnored private var generation = 0

    /// The report for `serverKey` only; a report from another server is never shown.
    func report(for serverKey: String?) -> ServerHealthReport? {
        guard let serverKey, report?.serverKey == serverKey else { return nil }
        return report
    }

    func reset() {
        generation += 1
        report = nil
        isRefreshing = false
    }

    func refresh(serverKey: String, client: OpenCodeClient?, clock: ContinuousClock = ContinuousClock()) async {
        generation += 1
        let token = generation
        if report?.serverKey != serverKey { report = nil }
        if ScreenshotFixtures.isEnabled {
            report = ServerHealthReport(
                serverKey: serverKey, reachability: .reachable, protocolVersion: "v2", serverVersion: "2.4.6",
                latency: .milliseconds(42), checkedAt: Date(), features: ServerHealthReport.features(for: .v2(OCV2ServerInfo(version: "2.4.6")))
            )
            return
        }
        guard let client else {
            report = ServerHealthReport(
                serverKey: serverKey, reachability: .unreachable(OpenCodeError.notConnected.localizedDescription),
                protocolVersion: nil, serverVersion: nil, latency: nil, checkedAt: Date(),
                features: ServerHealthReport.features(for: nil)
            )
            return
        }
        isRefreshing = true
        let start = clock.now
        let result: Result<OpenCodeServerCapabilities, Error>
        do { result = .success(try await client.probeCapabilities()) } catch { result = .failure(error) }
        let elapsed = start.duration(to: clock.now)
        guard token == generation else { return }
        isRefreshing = false
        switch result {
        case .success(let capabilities):
            report = ServerHealthReport(
                serverKey: serverKey, reachability: .reachable,
                protocolVersion: capabilities.protocolVersion.rawValue, serverVersion: capabilities.serverVersion,
                latency: elapsed, checkedAt: Date(), features: ServerHealthReport.features(for: capabilities)
            )
        case .failure(let error):
            report = ServerHealthReport(
                serverKey: serverKey, reachability: ServerHealthReport.classify(error),
                protocolVersion: nil, serverVersion: nil, latency: nil, checkedAt: Date(),
                features: ServerHealthReport.features(for: nil)
            )
        }
    }
}
