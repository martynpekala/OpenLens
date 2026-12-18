import Foundation

/// What Shortcuts and Siri may know without the app being open: counts and a time, never prompts, code,
/// paths of individual files or credentials. Written by the running app, read by App Intents.
struct IntentSnapshot: Codable, Equatable {
    var working: Int
    var waiting: Int
    var updatedAt: Date
    var serverName: String?
}

/// A request from Shortcuts to open one project on one saved server. Consumed once by the app.
struct PendingProjectOpen: Codable, Equatable {
    var connectionID: String
    var directory: String
    var requestedAt: Date

    /// Requests older than this are dropped, so a stale shortcut cannot open something later.
    static let lifetime: TimeInterval = 10 * 60

    func isFresh(now: Date = Date()) -> Bool { now.timeIntervalSince(requestedAt) <= Self.lifetime }
}

enum IntentStore {
    private static let snapshotKey = "intentSnapshot.v1"
    private static let pendingKey = "pendingProjectOpen.v1"

    static func saveSnapshot(_ snapshot: IntentSnapshot, defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(snapshot) { defaults.set(data, forKey: snapshotKey) }
    }

    static func snapshot(defaults: UserDefaults = .standard) -> IntentSnapshot? {
        defaults.data(forKey: snapshotKey).flatMap { try? JSONDecoder().decode(IntentSnapshot.self, from: $0) }
    }

    static func savePending(_ pending: PendingProjectOpen, defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(pending) { defaults.set(data, forKey: pendingKey) }
    }

    /// Returns the pending request once and clears it.
    static func takePending(now: Date = Date(), defaults: UserDefaults = .standard) -> PendingProjectOpen? {
        defer { defaults.removeObject(forKey: pendingKey) }
        guard let pending = defaults.data(forKey: pendingKey).flatMap({ try? JSONDecoder().decode(PendingProjectOpen.self, from: $0) }),
              pending.isFresh(now: now) else { return nil }
        return pending
    }

    /// The sentence Siri speaks. It states the age instead of presenting old counts as current.
    static func spokenSummary(_ snapshot: IntentSnapshot?, now: Date = Date()) -> String {
        guard let snapshot else { return "OpenLens has no recent activity information. Open the app to connect." }
        let age = now.timeIntervalSince(snapshot.updatedAt)
        let counts: String
        switch (snapshot.working, snapshot.waiting) {
        case (0, 0): counts = "Nothing is running and no decisions are waiting"
        default:
            var parts: [String] = []
            if snapshot.working > 0 { parts.append(snapshot.working == 1 ? "1 session is working" : "\(snapshot.working) sessions are working") }
            if snapshot.waiting > 0 { parts.append(snapshot.waiting == 1 ? "1 decision is waiting" : "\(snapshot.waiting) decisions are waiting") }
            counts = parts.joined(separator: " and ")
        }
        if age <= 120 { return counts + "." }
        let minutes = Int(age / 60)
        let ago = minutes < 60 ? "\(minutes) minutes ago" : "\(minutes / 60) hours ago"
        return "\(counts), as of \(ago). Open OpenLens to refresh."
    }
}
