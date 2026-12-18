import Foundation

/// Background jobs (shell commands, subagents, generation, Code Mode) per
/// session, from OpenCode's experimental jobs API.
@Observable
final class BackgroundJobsService {
    enum JobList: Equatable {
        case loading
        /// The server has no jobs endpoint.
        case unsupported
        case failed(String)
        case loaded([OCV2Job])
    }

    enum CancelOutcome: Equatable {
        case cancelled
        /// The job ended on its own before the cancel took effect.
        case alreadyEnded
        /// The server accepted the cancel; the job has not stopped yet.
        case requested
        case failed(String)
    }

    /// Lists by the session they were requested for, so a late response for one
    /// session never changes another.
    private(set) var lists: [String: JobList] = [:]
    private(set) var cancellingJobIDs: Set<String> = []
    private(set) var cancelOutcomes: [String: CancelOutcome] = [:]
    /// Running jobs anywhere on the server (`status=running`), with their details.
    enum RunningJobs: Equatable {
        case loading
        /// The server has no jobs endpoint.
        case unsupported
        /// The last read failed; `lastKnown` is the previous successful read, if any.
        case failed(String, lastKnown: [OCV2Job]?)
        case loaded([OCV2Job])

        /// The jobs to show: the latest read, or the last good one after a failure.
        var jobs: [OCV2Job] {
            switch self {
            case .loaded(let jobs): jobs
            case .failed(_, let lastKnown): lastKnown ?? []
            case .loading, .unsupported: []
            }
        }
    }

    private(set) var runningJobs: RunningJobs = .loading

    /// How a job ended, as far as it is known.
    enum JobEnding: Equatable, Sendable {
        case completed, failed, cancelled
        /// It left the running list and the server gave no result.
        case unknown
    }

    struct HistoryEntry: Equatable, Identifiable, Sendable {
        let job: OCV2Job
        let ending: JobEnding
        /// When it ended: the server's time, or when this device noticed it was gone.
        let endedAt: Date?
        /// Seen ending only on this device; the server has no record of its result.
        let isObservedOnly: Bool
        var id: String { job.id }
    }

    /// What the history covers, for the caption.
    enum HistoryScope: Equatable, Sendable {
        case notLoaded
        /// The server returned finished jobs.
        case server
        /// The server listed only running jobs, so history is what this device saw end.
        case observedOnly
    }

    private(set) var history: [HistoryEntry] = []
    private(set) var historyScope: HistoryScope = .notLoaded
    @ObservationIgnored private var serverHistory: [HistoryEntry] = []
    @ObservationIgnored private var observedEnds: [String: HistoryEntry] = [:]
    static let historyLimit = 50

    /// Known parent of a session (child session → parent), learned from session records.
    private(set) var sessionParents: [String: String] = [:]

    /// Sessions that own a running job anywhere on the server, plus their known ancestors:
    /// a main session whose only work is a subagent's job still counts as working.
    var sessionIDsWithRunningJobs: Set<String> {
        var result: Set<String> = []
        for job in runningJobs.jobs where job.isRunning {
            result.formUnion(Self.chain(from: job.sessionID, parents: sessionParents))
        }
        return result
    }

    /// Remembers a parent link. A late or repeated record never removes a link already known.
    func registerParent(sessionID: String, parentID: String?) {
        guard let parentID = parentID?.nilIfBlank, parentID != sessionID else { return }
        sessionParents[sessionID] = parentID
    }

    /// The session and its ancestors, nearest first. Stops at a missing parent or a loop.
    nonisolated static func chain(from sessionID: String, parents: [String: String], limit: Int = 32) -> [String] {
        var chain = [sessionID]
        var seen: Set<String> = [sessionID]
        var current = sessionID
        while chain.count < limit, let parent = parents[current], seen.insert(parent).inserted {
            chain.append(parent)
            current = parent
        }
        return chain
    }

    @ObservationIgnored private let connection: ConnectionManager
    /// The client whose server answered that it has no jobs endpoint.
    @ObservationIgnored private var clientWithoutJobs: ObjectIdentifier?
    @ObservationIgnored private var lastClientID: ObjectIdentifier?
    /// Set while `jobsDidChange` reloads; another change asks for one more pass.
    @ObservationIgnored private var isReloadingAll = false
    @ObservationIgnored private var needsAnotherReload = false

    init(connection: ConnectionManager) {
        self.connection = connection
    }

    func list(for sessionID: String) -> JobList? {
        lists[sessionID]
    }

    func runningCount(for sessionID: String) -> Int {
        guard case .loaded(let jobs) = lists[sessionID] else { return 0 }
        return jobs.count { $0.isRunning }
    }

    /// Loads the session's jobs, including those of its child sessions. A
    /// failure keeps a list that already loaded; the next refresh tries again.
    func refresh(sessionID: String) async {
        guard let client = currentClient() else {
            lists[sessionID] = .failed(OpenCodeError.notConnected.localizedDescription)
            return
        }
        if lists[sessionID] == nil { lists[sessionID] = .loading }
        do {
            let jobs = try await client.listJobs(sessionID: sessionID, descendants: true)
            guard client === connection.client else { return }
            if let jobs {
                lists[sessionID] = .loaded(jobs)
                resolveRequestedCancels(in: jobs)
            } else {
                lists[sessionID] = .unsupported
            }
        } catch {
            guard client === connection.client else { return }
            if case .loaded = lists[sessionID] { return }
            lists[sessionID] = .failed(error.localizedDescription)
        }
    }

    /// A job that was running and is gone from the running list ended; leaving the list does not mean success.
    private func noteDisappeared(previous: [OCV2Job], latest: [OCV2Job]) {
        let stillRunning = Set(latest.map(\.id))
        let known = Set(serverHistory.map(\.id))
        for job in previous where !stillRunning.contains(job.id) && !known.contains(job.id) {
            observedEnds[job.id] = HistoryEntry(job: job, ending: .unknown, endedAt: .now, isObservedOnly: true)
        }
        rebuildHistory()
    }

    private func rebuildHistory() {
        let serverIDs = Set(serverHistory.map(\.id))
        // The server's answer replaces a local observation: each job appears once.
        let observed = observedEnds.values.filter { !serverIDs.contains($0.id) }
        history = (serverHistory + observed)
            .sorted { ($0.endedAt ?? .distantPast) > ($1.endedAt ?? .distantPast) }
            .prefix(Self.historyLimit)
            .map { $0 }
    }

    /// Reads finished jobs from the server. Without finished jobs in the answer, history is what this device saw end.
    func refreshHistory() async {
        #if DEBUG
        if isShowingScreenshotJobs { return }
        #endif
        guard let client = currentClient(), clientWithoutJobs != ObjectIdentifier(client) else { return }
        do {
            guard let jobs = try await client.listJobs() else { return }
            guard client === connection.client else { return }
            let finished = jobs.filter { !$0.isRunning }
            serverHistory = finished.map { job in
                HistoryEntry(
                    job: job,
                    ending: Self.ending(of: job.status),
                    endedAt: job.completedAt.map { Date(timeIntervalSince1970: $0 / 1000) },
                    isObservedOnly: false
                )
            }
            historyScope = finished.isEmpty ? .observedOnly : .server
            rebuildHistory()
        } catch {
            // Keep what is known; the next refresh tries again.
        }
    }

    nonisolated static func ending(of status: OCV2Job.Status) -> JobEnding {
        switch status {
        case .completed: .completed
        case .error: .failed
        case .cancelled: .cancelled
        case .running, .other: .unknown
        }
    }

    /// A cancel the server accepted while the job was still stopping shows
    /// its result once the job ends.
    private func resolveRequestedCancels(in jobs: [OCV2Job]) {
        for job in jobs where cancelOutcomes[job.id] == .requested {
            switch job.status {
            case .cancelled: cancelOutcomes[job.id] = .cancelled
            case .completed, .error: cancelOutcomes[job.id] = .alreadyEnded
            default: break
            }
        }
    }

    /// The connected client. State from a previous server is dropped when the
    /// connection moves to another client.
    private func currentClient() -> OpenCodeClient? {
        let client = connection.client
        let id = client.map(ObjectIdentifier.init)
        if id != lastClientID {
            lastClientID = id
            lists = [:]
            cancelOutcomes = [:]
            runningJobs = .loading
            history = []
            historyScope = .notLoaded
            serverHistory = []
            observedEnds = [:]
            sessionParents = [:]
            clientWithoutJobs = nil
        }
        return client
    }

    /// Reloads which sessions own running jobs, server-wide. A server without
    /// the jobs endpoint is asked once per connection.
    func refreshRunningSessions() async {
        #if DEBUG
        if isShowingScreenshotJobs { return }
        #endif
        guard let client = currentClient() else {
            runningJobs = .failed(OpenCodeError.notConnected.localizedDescription, lastKnown: nil)
            return
        }
        guard clientWithoutJobs != ObjectIdentifier(client) else { return }
        do {
            let jobs = try await client.listJobs(status: "running")
            guard client === connection.client else { return }
            if let jobs {
                // A refresh replaces the list; it never merges with the previous one.
                let now = runningJobs.jobs.filter(\.isRunning)
                let latest = jobs.filter(\.isRunning)
                noteDisappeared(previous: now, latest: latest)
                runningJobs = .loaded(latest)
            } else {
                clientWithoutJobs = ObjectIdentifier(client)
                runningJobs = .unsupported
            }
        } catch {
            guard client === connection.client else { return }
            // Keep the last good read visible; the next poll tries again.
            let lastKnown: [OCV2Job]?
            switch runningJobs {
            case .loaded(let jobs): lastKnown = jobs
            case .failed(_, let previous): lastKnown = previous
            case .loading, .unsupported: lastKnown = nil
            }
            runningJobs = .failed(error.localizedDescription, lastKnown: lastKnown)
        }
    }

    /// A job started, moved to the background or ended, or the event stream
    /// reconnected: reload every session list in use and the running set.
    /// Changes that arrive during a reload are folded into one more pass.
    func jobsDidChange() async {
        guard !isReloadingAll else {
            needsAnotherReload = true
            return
        }
        isReloadingAll = true
        defer { isReloadingAll = false }
        repeat {
            needsAnotherReload = false
            for (sessionID, list) in lists where list != .unsupported {
                await refresh(sessionID: sessionID)
            }
            await refreshRunningSessions()
            await refreshHistory()
        } while needsAnotherReload
    }

    func isCancelling(_ jobID: String) -> Bool {
        cancellingJobIDs.contains(jobID)
    }

    func cancelOutcome(for jobID: String) -> CancelOutcome? {
        cancelOutcomes[jobID]
    }

    /// Cancels a job, then reloads the session's jobs to show what the server
    /// did. A second call while one is in flight does nothing.
    func cancel(jobID: String, sessionID: String) async {
        guard !cancellingJobIDs.contains(jobID) else { return }
        guard let client = currentClient() else {
            cancelOutcomes[jobID] = .failed(OpenCodeError.notConnected.localizedDescription)
            return
        }
        cancellingJobIDs.insert(jobID)
        cancelOutcomes[jobID] = nil
        defer { cancellingJobIDs.remove(jobID) }

        var cancelError: Error?
        do {
            try await client.cancelJob(id: jobID)
        } catch {
            cancelError = error
        }
        await refresh(sessionID: sessionID)
        // The server-wide list (Activity) must reflect the stop too.
        await refreshRunningSessions()

        let status = job(jobID, in: sessionID)?.status
        switch (status, cancelError) {
        case (.cancelled, _):
            cancelOutcomes[jobID] = .cancelled
        case (.completed, _), (.error, _):
            cancelOutcomes[jobID] = .alreadyEnded
        case (_, let error?):
            cancelOutcomes[jobID] = .failed(error.localizedDescription)
        default:
            cancelOutcomes[jobID] = .requested
        }
    }

    private func job(_ jobID: String, in sessionID: String) -> OCV2Job? {
        guard case .loaded(let jobs) = lists[sessionID] else { return nil }
        return jobs.first { $0.id == jobID }
    }

    #if DEBUG
    @ObservationIgnored private var isShowingScreenshotJobs = false

    /// Shows fixed jobs for screenshots, without a server.
    func showScreenshotJobs(_ jobs: [OCV2Job], sessionID: String) {
        lists[sessionID] = .loaded(jobs)
        runningJobs = .loaded(jobs.filter(\.isRunning))
        isShowingScreenshotJobs = true
    }

    func showScreenshotHistory(_ entries: [HistoryEntry], scope: HistoryScope) {
        history = entries
        historyScope = scope
    }
    #endif
}
