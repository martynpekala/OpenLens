import Foundation

/// Review comments collected across files and sent to the reviewed session as one message.
///
/// Comments are kept per server and session, in memory. A send never retries by itself: if
/// the server may or may not have received it, the comments stay and the user decides.
@MainActor
@Observable
final class ReviewCommentsStore {
    struct Key: Hashable, Sendable {
        let connectionID: String?
        let sessionID: String
    }

    struct Comment: Identifiable, Equatable, Sendable {
        let id: UUID
        let filePath: String
        /// Where the lines are, such as "added, new lines 12–14".
        let location: String
        /// The full text sent for this comment: the quoted lines and the remark.
        var body: String
        /// The state of the file's diff when the comment was written.
        var fingerprint: String
    }

    enum SendState: Equatable {
        case idle
        case sending
        case sent
        /// The request did not go out or was rejected; nothing reached the agent.
        case failed(String)
        /// The request went out but no answer arrived: the agent may have received it.
        case unconfirmed(String)
    }

    private(set) var commentsByKey: [Key: [Comment]] = [:]
    private(set) var sendStates: [Key: SendState] = [:]
    /// Reused when the same comments are sent again by hand, so a server that did receive
    /// the first attempt can recognise the repeat.
    @ObservationIgnored private var attemptIDs: [Key: String] = [:]

    func comments(for key: Key) -> [Comment] { commentsByKey[key] ?? [] }
    func sendState(for key: Key) -> SendState { sendStates[key] ?? .idle }

    func add(_ comment: Comment, to key: Key) {
        commentsByKey[key, default: []].append(comment)
        resetAfterEdit(key)
    }

    func update(_ id: UUID, body: String, in key: Key) {
        guard let index = commentsByKey[key]?.firstIndex(where: { $0.id == id }) else { return }
        commentsByKey[key]?[index].body = body
        resetAfterEdit(key)
    }

    func remove(_ id: UUID, from key: Key) {
        commentsByKey[key]?.removeAll { $0.id == id }
        if commentsByKey[key]?.isEmpty == true { commentsByKey[key] = nil }
        resetAfterEdit(key)
    }

    /// The user looked at the changed code again and keeps the comment.
    func markChecked(_ id: UUID, fingerprint: String, in key: Key) {
        guard let index = commentsByKey[key]?.firstIndex(where: { $0.id == id }) else { return }
        commentsByKey[key]?[index].fingerprint = fingerprint
    }

    /// Changed text means a different message; a new attempt id keeps it from being taken for the earlier one.
    private func resetAfterEdit(_ key: Key) {
        attemptIDs[key] = nil
        if case .sending = sendState(for: key) { return }
        sendStates[key] = nil
    }

    func clear(_ key: Key) {
        commentsByKey[key] = nil
        sendStates[key] = nil
        attemptIDs[key] = nil
    }

    /// Comments whose file changed (or vanished) since they were written.
    func staleCommentIDs(for key: Key, currentFingerprints: [String: String]) -> Set<UUID> {
        Set(comments(for: key).filter { currentFingerprints[$0.filePath] != $0.fingerprint }.map(\.id))
    }

    nonisolated static func compose(_ comments: [Comment]) -> String {
        let count = comments.count == 1 ? "1 comment" : "\(comments.count) comments"
        let body = comments.map { $0.body.trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: "\n\n---\n\n")
        return "Review feedback on your changes (\(count)). Please address each one:\n\n\(body)"
    }

    /// Sends all comments of `key` as one message. `send` receives the session id, the text and a message id.
    /// On success the comments are cleared; on any failure they are kept and nothing is retried.
    func send(
        _ key: Key,
        using send: @escaping (_ sessionID: String, _ text: String, _ messageID: String) async throws -> Void
    ) async {
        let comments = comments(for: key)
        guard !comments.isEmpty else { return }
        if case .sending = sendState(for: key) { return }

        let messageID = attemptIDs[key] ?? "msg_review_\(UUID().uuidString)"
        attemptIDs[key] = messageID
        sendStates[key] = .sending
        do {
            try await send(key.sessionID, Self.compose(comments), messageID)
            // Only what was sent is removed; a comment added meanwhile stays.
            let sentIDs = Set(comments.map(\.id))
            commentsByKey[key]?.removeAll { sentIDs.contains($0.id) }
            if commentsByKey[key]?.isEmpty == true { commentsByKey[key] = nil }
            attemptIDs[key] = nil
            sendStates[key] = .sent
        } catch {
            sendStates[key] = Self.state(for: error)
        }
    }

    static func state(for error: Error) -> SendState {
        let message = error.localizedDescription
        if case OpenCodeError.notConnected = error { return .failed(message) }
        if case OpenCodeError.httpError(let status) = error, (400..<500).contains(status) { return .failed(message) }
        return .unconfirmed(message)
    }
}
