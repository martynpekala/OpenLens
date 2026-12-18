import Foundation

/// One conversation in the wide "By Session" Activity view: its progress, open decisions and last result,
/// with its sub-agents folded into the root conversation so nothing is counted twice.
struct ActivityMonitorCard: Equatable, Identifiable {
    let sessionID: String
    let runningJobs: Int
    let pendingDecisions: Int
    let lastEnding: BackgroundJobsService.JobEnding?
    let lastEndedAt: Date?
    /// The last result is only what this device saw end, so its outcome is unknown.
    let lastIsObservedOnly: Bool
    let isPinned: Bool
    var id: String { sessionID }
    var hasActivity: Bool { runningJobs > 0 || pendingDecisions > 0 || lastEnding != nil }
}

enum ActivityMonitor {
    /// Cards for every root session that has running jobs, pending decisions or a recent result, plus every
    /// pinned session. Pinned first, then ones needing a decision, then running, then the rest by recency.
    static func cards(
        runningJobs: [OCV2Job],
        history: [BackgroundJobsService.HistoryEntry],
        pendingDecisionSessionIDs: [String],
        parents: [String: String],
        pinned: Set<String>
    ) -> [ActivityMonitorCard] {
        func root(_ id: String) -> String { BackgroundJobsService.chain(from: id, parents: parents).last ?? id }

        var running: [String: Int] = [:]
        for job in runningJobs where job.isRunning { running[root(job.sessionID), default: 0] += 1 }
        var decisions: [String: Int] = [:]
        for id in pendingDecisionSessionIDs { decisions[root(id), default: 0] += 1 }
        var last: [String: BackgroundJobsService.HistoryEntry] = [:]
        for entry in history {
            let key = root(entry.job.sessionID)
            if let existing = last[key], (existing.endedAt ?? .distantPast) >= (entry.endedAt ?? .distantPast) { continue }
            last[key] = entry
        }

        let ids = Set(running.keys).union(decisions.keys).union(last.keys).union(pinned)
        let cards = ids.map { id in
            ActivityMonitorCard(
                sessionID: id, runningJobs: running[id] ?? 0, pendingDecisions: decisions[id] ?? 0,
                lastEnding: last[id]?.ending, lastEndedAt: last[id]?.endedAt,
                lastIsObservedOnly: last[id]?.isObservedOnly ?? false, isPinned: pinned.contains(id)
            )
        }
        return cards.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            if (lhs.pendingDecisions > 0) != (rhs.pendingDecisions > 0) { return lhs.pendingDecisions > 0 }
            if (lhs.runningJobs > 0) != (rhs.runningJobs > 0) { return lhs.runningJobs > 0 }
            let l = lhs.lastEndedAt ?? .distantPast, r = rhs.lastEndedAt ?? .distantPast
            return l == r ? lhs.sessionID < rhs.sessionID : l > r
        }
    }

    /// Pins are stored as a JSON array of session ids.
    static func decodePins(_ raw: String) -> Set<String> {
        guard let data = raw.data(using: .utf8), let ids = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(ids)
    }

    static func encodePins(_ pins: Set<String>) -> String {
        (try? String(data: JSONEncoder().encode(pins.sorted()), encoding: .utf8)) ?? "[]"
    }
}
