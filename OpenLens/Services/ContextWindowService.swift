import Foundation

/// What the server reports about how full the open session's context window
/// is: tokens measured against the limit the server itself compacts at.
/// Experimental `GET /api/experimental/session/{id}/context/usage`.
nonisolated struct OCV2ContextWindow: Equatable, Sendable {
    /// Tokens in the context at the last step. Nil when the server did not measure.
    let measured: Int?
    /// The effective limit. This can be lower than the model catalog's context
    /// size: OpenCode caps Claude models above 432k and compacts near 367k.
    let limit: Int?
    /// Token count at which the server compacts automatically.
    let compactionTrigger: Int?
    let throughSeq: Int
    /// How many times the server compacted this session. Nil when it did not say, which is not the same as zero.
    let compactionCount: Int?
}

nonisolated struct OCV2ContextUsageResponse: Decodable, Sendable {
    let sessionID: String
    let throughSeq: Int
    let compactionCount: Int?
    let window: Window?

    struct Window: Decodable, Sendable {
        let measured: Int?
        let limit: Int?
        let compactionTrigger: Int?
    }

    var contextWindow: OCV2ContextWindow {
        OCV2ContextWindow(
            measured: window?.measured,
            limit: window?.limit,
            compactionTrigger: window?.compactionTrigger,
            throughSeq: throughSeq,
            compactionCount: compactionCount
        )
    }
}

/// Keeps the server's context measurement for the open session. A server
/// without the endpoint is remembered per client and not asked again.
@Observable
final class ContextWindowService {
    private(set) var sessionID: String?
    private(set) var window: OCV2ContextWindow?

    @ObservationIgnored private var unsupportedClient: ObjectIdentifier?
    @ObservationIgnored private var lastClientID: ObjectIdentifier?
    @ObservationIgnored private var issuedRequests = 0
    @ObservationIgnored private var appliedRequest = 0

    /// The measurement for `sessionID`, or nil while unknown or unsupported.
    func window(for sessionID: String?) -> OCV2ContextWindow? {
        guard let sessionID, sessionID == self.sessionID else { return nil }
        return window
    }

    /// Drops the measurement so nothing stale shows. Used when the session
    /// changes or its history is rewritten (revert), where `throughSeq` may
    /// legitimately go backwards.
    func invalidate() {
        sessionID = nil
        window = nil
        appliedRequest = issuedRequests
    }

    /// Reads the measurement. A failure keeps what was loaded; callers fall
    /// back to an estimate and label it as one.
    func refresh(sessionID: String, client: OpenCodeClient?, isCurrent: @MainActor () -> Bool = { true }) async {
        guard let client else { return }
        let clientID = ObjectIdentifier(client)
        if clientID != lastClientID {
            lastClientID = clientID
            unsupportedClient = nil
            invalidate()
        }
        guard unsupportedClient != clientID else { return }
        if self.sessionID != sessionID { invalidate() }
        issuedRequests += 1
        let request = issuedRequests
        do {
            let response = try await client.contextUsage(sessionID: sessionID)
            guard isCurrent(), request > appliedRequest else { return }
            guard let response else {
                unsupportedClient = clientID
                invalidate()
                return
            }
            guard response.sessionID == sessionID else { return }
            let next = response.contextWindow
            // A response for an older point in the session never replaces a newer one.
            if self.sessionID == sessionID, let current = window, next.throughSeq < current.throughSeq { return }
            appliedRequest = request
            self.sessionID = sessionID
            window = next
        } catch {
            // Keep any earlier measurement; the next trigger retries.
        }
    }
}
