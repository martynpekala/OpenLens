import Foundation

/// The last point in each conversation the user has actually seen on this device. Local only: it is
/// written when a chat is left or the app goes to the background, never by the server or by a background job.
@MainActor
@Observable
final class SessionVisitStore {
    struct Marker: Codable, Equatable {
        var lastSeenMessageID: String
        var seenAt: Date
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key = "sessionVisitMarkers.v1"
    private(set) var markers: [String: Marker]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: key), let decoded = try? JSONDecoder().decode([String: Marker].self, from: data) {
            markers = decoded
        } else {
            markers = [:]
        }
    }

    func marker(for sessionID: String) -> Marker? { markers[sessionID] }

    func markSeen(sessionID: String, lastMessageID: String, at date: Date = Date()) {
        guard markers[sessionID]?.lastSeenMessageID != lastMessageID else { return }
        markers[sessionID] = Marker(lastSeenMessageID: lastMessageID, seenAt: date)
        if markers.count > 200 {
            let keep = markers.sorted { $0.value.seenAt > $1.value.seenAt }.prefix(200)
            markers = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        if let data = try? JSONEncoder().encode(markers) { defaults.set(data, forKey: key) }
    }
}

/// What changed in a conversation after the last point the user saw. Built from messages already loaded;
/// it never starts a (paid) summary.
struct SinceLastVisitReport: Equatable {
    enum Boundary: Equatable {
        /// Changes after this message, seen at this time.
        case seen(messageID: String, at: Date)
        /// No confirmed point: only the last activity is known.
        case unknown(lastActivity: Date?)
    }

    let boundary: Boundary
    let newReplies: Int
    let failedSteps: Int
    let waitingForYou: Bool
    /// The first message that is new, for jumping to it.
    let firstNewMessageID: String?
    /// True when the loaded history does not reach back to the boundary, so the counts may be incomplete.
    let historyIncomplete: Bool

    var isEmpty: Bool { newReplies == 0 && failedSteps == 0 && !waitingForYou }

    struct Entry: Equatable {
        let id: String
        let isAssistant: Bool
        let isStreaming: Bool
        let failedSteps: Int
        let createdAt: Date
    }

    static func make(entries: [Entry], marker: SessionVisitStore.Marker?, waitingForYou: Bool, hasEarlierMessages: Bool = false) -> SinceLastVisitReport {
        guard let marker else {
            return .init(boundary: .unknown(lastActivity: entries.last?.createdAt), newReplies: 0, failedSteps: 0,
                         waitingForYou: waitingForYou, firstNewMessageID: nil, historyIncomplete: false)
        }
        guard let index = entries.firstIndex(where: { $0.id == marker.lastSeenMessageID }) else {
            // The boundary is not in the loaded history: count what is loaded and say it may be partial.
            let newer = entries.filter { $0.createdAt > marker.seenAt }
            return report(from: newer, marker: marker, waiting: waitingForYou, incomplete: true)
        }
        return report(from: Array(entries[(index + 1)...]), marker: marker, waiting: waitingForYou, incomplete: false)
    }

    private static func report(from newer: [Entry], marker: SessionVisitStore.Marker, waiting: Bool, incomplete: Bool) -> SinceLastVisitReport {
        let assistant = newer.filter { $0.isAssistant && !$0.isStreaming }
        return .init(
            boundary: .seen(messageID: marker.lastSeenMessageID, at: marker.seenAt),
            newReplies: assistant.count,
            failedSteps: newer.reduce(0) { $0 + $1.failedSteps },
            waitingForYou: waiting,
            firstNewMessageID: newer.first?.id,
            historyIncomplete: incomplete
        )
    }
}
