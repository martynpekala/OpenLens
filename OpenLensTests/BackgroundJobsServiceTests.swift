import Foundation
import Testing
@testable import OpenLens

@MainActor
struct BackgroundJobsServiceTests {

    @Test func listsTheSessionsJobsIncludingDescendants() async throws {
        let transport = JobsTransport()
        await transport.setJobs([JobFixture.shell(id: "job_1", status: "running"), JobFixture.subagent(id: "job_2", status: "completed")])
        let jobs = try await makeService(transport)

        await jobs.refresh(sessionID: "ses_parent")

        guard case .loaded(let list) = jobs.list(for: "ses_parent") else {
            Issue.record("Expected a loaded list, got \(String(describing: jobs.list(for: "ses_parent")))")
            return
        }
        #expect(list.map(\.id) == ["job_1", "job_2"])
        #expect(list.first?.kind == .shell)
        #expect(list.first?.command == "npm test")
        #expect(list.last?.childSessionID == "ses_child")
        #expect(jobs.runningCount(for: "ses_parent") == 1)
        let query = try #require(await transport.requests().last { $0.path == "/api/experimental/job" }?.query)
        #expect(query["sessionID"] == "ses_parent")
        #expect(query["descendants"] == "true")
    }

    @Test func unsupportedServerFailureAndEmptyListAreDistinct() async throws {
        let transport = JobsTransport()
        let jobs = try await makeService(transport)

        await transport.setListStatus(500)
        await jobs.refresh(sessionID: "ses_parent")
        guard case .failed = jobs.list(for: "ses_parent") else {
            Issue.record("Expected a failure, got \(String(describing: jobs.list(for: "ses_parent")))")
            return
        }

        await transport.setListStatus(404)
        await jobs.refresh(sessionID: "ses_parent")
        #expect(jobs.list(for: "ses_parent") == .unsupported)
        #expect(jobs.runningCount(for: "ses_parent") == 0)

        await transport.setListStatus(200)
        await jobs.refresh(sessionID: "ses_parent")
        #expect(jobs.list(for: "ses_parent") == .loaded([]))
    }

    @Test func unknownJobKindsAreListedGenerically() async throws {
        let transport = JobsTransport()
        await transport.setJobs([
            #"{"kind":"browser","id":"job_9","sessionID":"ses_parent","status":"running","title":"Open page","time":{"started":1}}"#,
        ])
        let jobs = try await makeService(transport)

        await jobs.refresh(sessionID: "ses_parent")

        guard case .loaded(let list) = jobs.list(for: "ses_parent") else {
            Issue.record("Expected a loaded list")
            return
        }
        #expect(list.first?.kind == .other("browser"))
        #expect(list.first?.title == "Open page")
        #expect(jobs.runningCount(for: "ses_parent") == 1)
    }

    @Test func cancellingARunningJobShowsItCancelled() async throws {
        let transport = JobsTransport()
        await transport.setJobs([JobFixture.shell(id: "job_1", status: "running")])
        await transport.setJobsAfterCancel([JobFixture.shell(id: "job_1", status: "cancelled")])
        let jobs = try await makeService(transport)
        await jobs.refresh(sessionID: "ses_parent")

        await jobs.cancel(jobID: "job_1", sessionID: "ses_parent")

        #expect(jobs.cancelOutcome(for: "job_1") == .cancelled)
        #expect(jobs.runningCount(for: "ses_parent") == 0)
        #expect(await transport.requests().filter { $0.method == "POST" }.map(\.path) == ["/api/experimental/job/job_1/cancel"])
    }

    @Test func cancellingAJobThatAlreadyEndedShowsItEnded() async throws {
        let transport = JobsTransport()
        await transport.setJobs([JobFixture.shell(id: "job_1", status: "running")])
        let jobs = try await makeService(transport)
        await jobs.refresh(sessionID: "ses_parent")
        await transport.setJobs([JobFixture.shell(id: "job_1", status: "completed")])
        await transport.setCancelStatus(400)

        await jobs.cancel(jobID: "job_1", sessionID: "ses_parent")

        #expect(jobs.cancelOutcome(for: "job_1") == .alreadyEnded)
    }

    @Test func aFailedCancelOfARunningJobShowsTheError() async throws {
        let transport = JobsTransport()
        await transport.setJobs([JobFixture.shell(id: "job_1", status: "running")])
        await transport.setCancelStatus(500)
        let jobs = try await makeService(transport)
        await jobs.refresh(sessionID: "ses_parent")

        await jobs.cancel(jobID: "job_1", sessionID: "ses_parent")

        guard case .failed = jobs.cancelOutcome(for: "job_1") else {
            Issue.record("Expected a failed cancel, got \(String(describing: jobs.cancelOutcome(for: "job_1")))")
            return
        }
        #expect(jobs.runningCount(for: "ses_parent") == 1)
    }

    @Test func aSecondTapWhileCancellingSendsNoSecondRequest() async throws {
        let transport = JobsTransport()
        await transport.setJobs([JobFixture.shell(id: "job_1", status: "running")])
        await transport.setCancelDelay(.milliseconds(150))
        let jobs = try await makeService(transport)
        await jobs.refresh(sessionID: "ses_parent")

        async let first: Void = jobs.cancel(jobID: "job_1", sessionID: "ses_parent")
        try await Task.sleep(for: .milliseconds(30))
        #expect(jobs.isCancelling("job_1"))
        await jobs.cancel(jobID: "job_1", sessionID: "ses_parent")
        await first

        #expect(await transport.requests().filter { $0.method == "POST" }.count == 1)
        #expect(!jobs.isCancelling("job_1"))
    }

    @Test func aJobUpdateEventRefreshesTheOpenSessionsJobs() async throws {
        let transport = JobsTransport()
        await transport.setJobs([JobFixture.shell(id: "job_1", status: "running")])
        let (chat, jobs) = try await makeChat(transport)
        await jobs.refresh(sessionID: "ses_parent")
        await transport.setJobs([JobFixture.shell(id: "job_1", status: "completed")])

        var adapter = V2EventAdapter()
        let event = try #require(try adapter.event([
            "type": "experimental.job.updated",
            "data": ["info": ["kind": "shell", "id": "job_1", "sessionID": "ses_parent", "status": "completed",
                              "time": ["started": 1, "completed": 2], "shellID": "sh_1", "command": "npm test"]],
        ], directory: nil))
        chat.receiveStreamEvent(.raw(event))

        try await waitUntil { jobs.runningCount(for: "ses_parent") == 0 }
    }

    @Test func runningJobsAcrossTheServerMarkTheirSessions() async throws {
        let transport = JobsTransport()
        await transport.setJobs([
            JobFixture.shell(id: "job_1", status: "running", sessionID: "ses_a"),
            JobFixture.subagent(id: "job_2", status: "running", sessionID: "ses_b"),
        ])
        let jobs = try await makeService(transport)

        await jobs.refreshRunningSessions()

        #expect(jobs.sessionIDsWithRunningJobs == ["ses_a", "ses_b"])
        let query = try #require(await transport.requests().last { $0.path == "/api/experimental/job" }?.query)
        #expect(query["status"] == "running")
        #expect(query["sessionID"] == nil)
    }

    @Test func aServerWithoutJobsIsNotAskedAgain() async throws {
        let transport = JobsTransport()
        await transport.setListStatus(404)
        let jobs = try await makeService(transport)

        await jobs.refreshRunningSessions()
        await jobs.refreshRunningSessions()

        #expect(jobs.sessionIDsWithRunningJobs.isEmpty)
        #expect(await transport.requests().filter { $0.path == "/api/experimental/job" }.count == 1)
    }

    @Test func aTransientFailureKeepsTheLoadedList() async throws {
        let transport = JobsTransport()
        await transport.setJobs([JobFixture.shell(id: "job_1", status: "running")])
        let jobs = try await makeService(transport)
        await jobs.refresh(sessionID: "ses_parent")

        await transport.setListStatus(503)
        await jobs.refresh(sessionID: "ses_parent")

        #expect(jobs.runningCount(for: "ses_parent") == 1)
    }

    @Test func aRequestedCancelResolvesWhenTheJobStops() async throws {
        let transport = JobsTransport()
        await transport.setJobs([JobFixture.shell(id: "job_1", status: "running")])
        let jobs = try await makeService(transport)
        await jobs.refresh(sessionID: "ses_parent")
        await jobs.cancel(jobID: "job_1", sessionID: "ses_parent")
        #expect(jobs.cancelOutcome(for: "job_1") == .requested)

        await transport.setJobs([JobFixture.shell(id: "job_1", status: "cancelled")])
        await jobs.refresh(sessionID: "ses_parent")

        #expect(jobs.cancelOutcome(for: "job_1") == .cancelled)
    }

    @Test func aMalformedJobDoesNotHideTheOthers() async throws {
        let transport = JobsTransport()
        await transport.setJobs([
            #"{"kind":"shell","id":"job_bad","status":"running"}"#,
            JobFixture.shell(id: "job_1", status: "running"),
        ])
        let jobs = try await makeService(transport)

        await jobs.refresh(sessionID: "ses_parent")

        #expect(jobs.list(for: "ses_parent").map { if case .loaded(let list) = $0 { list.map(\.id) } else { [] } } == ["job_1"])
    }

    private func makeChat(_ transport: JobsTransport) async throws -> (ChatClient, BackgroundJobsService) {
        let api = OpenCodeClient(baseURL: URL(string: "https://example.com")!, transport: transport)
        let connection = ConnectionManager(testClient: api, capabilities: try await api.probeCapabilities())
        let chat = ChatClient(
            connection: connection, liveActivity: TestLiveActivityProvider(),
            sessionsService: SessionsService(connection: connection), messagesService: MessagesService(connection: connection),
            providersService: ProvidersService(connection: connection), questionService: QuestionService(connection: connection),
            savedConnectionsStore: SavedConnectionsStore(initialConnections: []), recordedReplayStore: RecordedReplayStore()
        )
        let jobs = BackgroundJobsService(connection: connection)
        chat.backgroundJobs = jobs
        chat.currentSession = OCSession(id: "ses_parent", title: "Jobs", time: .init(created: 0, updated: 0))
        return (chat, jobs)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }

    private func makeService(_ transport: JobsTransport) async throws -> BackgroundJobsService {
        let api = OpenCodeClient(baseURL: URL(string: "https://example.com")!, transport: transport)
        let connection = ConnectionManager(testClient: api, capabilities: try await api.probeCapabilities())
        return BackgroundJobsService(connection: connection)
    }
}

enum JobFixture {
    static func shell(id: String, status: String, sessionID: String = "ses_parent") -> String {
        #"{"kind":"shell","id":"\#(id)","sessionID":"\#(sessionID)","status":"\#(status)","title":"Run tests","time":{"started":1765000000000},"shellID":"sh_1","command":"npm test"}"#
    }

    static func subagent(id: String, status: String, sessionID: String = "ses_parent") -> String {
        #"{"kind":"subagent","id":"\#(id)","sessionID":"\#(sessionID)","status":"\#(status)","title":"Explore","time":{"started":1765000000000,"completed":1765000060000},"childSessionID":"ses_child","agent":"explore","description":"Map the code"}"#
    }
}

actor JobsTransport: OpenCodeTransport {
    struct Request: Sendable {
        let method: String
        let path: String
        let query: [String: String]
    }

    private var recorded: [Request] = []
    private var jobs: [String] = []
    private var listStatus = 200
    private var cancelStatus = 204
    private var jobsAfterCancel: [String]?
    private var infoBody = #"{"version":"2.4.6"}"#
    private var cancelDelay: Duration?

    func requests() -> [Request] { recorded }
    func setJobs(_ value: [String]) { jobs = value }
    func setListStatus(_ value: Int) { listStatus = value }
    func setCancelStatus(_ value: Int) { cancelStatus = value }
    func setJobsAfterCancel(_ value: [String]) { jobsAfterCancel = value }
    func setCancelDelay(_ value: Duration) { cancelDelay = value }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url!
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
        recorded.append(Request(method: request.httpMethod ?? "GET", path: url.path, query: query))
        var status = 200
        var body: String
        switch url.path {
        case "/api/info":
            body = infoBody
        case "/api/experimental/job":
            status = listStatus
            body = status == 200 ? #"{"data":[\#(jobs.joined(separator: ","))]}"# : #"{"message":"failed"}"#
        case let path where path.hasPrefix("/api/experimental/job/") && path.hasSuffix("/cancel"):
            if let cancelDelay { try await Task.sleep(for: cancelDelay) }
            status = cancelStatus
            body = status == 204 ? "" : #"{"message":"cancel failed"}"#
            if status == 204, let jobsAfterCancel { jobs = jobsAfterCancel }
        default:
            body = #"{"data":[]}"#
        }
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    nonisolated func makeEventStream(
        request: URLRequest,
        deliveryQueue: DispatchQueue,
        callbacks: OpenCodeEventStreamCallbacks
    ) -> any OpenCodeEventStream {
        JobsEventStream()
    }
}

nonisolated final class JobsEventStream: OpenCodeEventStream, @unchecked Sendable {
    func start() {}
    func suspend() {}
    func resume() {}
    func cancel() {}
}

@MainActor
struct ServerRunningJobsTests {
    private func makeService(_ transport: JobsTransport) async throws -> BackgroundJobsService {
        let api = OpenCodeClient(baseURL: URL(string: "https://example.com")!, transport: transport)
        let connection = ConnectionManager(testClient: api, capabilities: try await api.probeCapabilities())
        return BackgroundJobsService(connection: connection)
    }

    @Test func keepsJobDetailsFromAnyProject() async throws {
        let transport = JobsTransport()
        await transport.setJobs([
            JobFixture.shell(id: "job_1", status: "running", sessionID: "ses_a"),
            JobFixture.subagent(id: "job_2", status: "running", sessionID: "ses_b"),
        ])
        let jobs = try await makeService(transport)
        await jobs.refreshRunningSessions()

        guard case .loaded(let running) = jobs.runningJobs else { Issue.record("not loaded"); return }
        #expect(running.map(\.id) == ["job_1", "job_2"])
        #expect(running.first?.command == "npm test")
    }

    @Test func refreshReplacesTheList() async throws {
        let transport = JobsTransport()
        await transport.setJobs([JobFixture.shell(id: "job_1", status: "running"), JobFixture.shell(id: "job_2", status: "running")])
        let jobs = try await makeService(transport)
        await jobs.refreshRunningSessions()
        await transport.setJobs([JobFixture.shell(id: "job_2", status: "running")])
        await jobs.refreshRunningSessions()

        #expect(jobs.runningJobs.jobs.map(\.id) == ["job_2"])
    }

    @Test func emptyResultIsDistinctFromUnsupported() async throws {
        let transport = JobsTransport()
        let jobs = try await makeService(transport)
        await jobs.refreshRunningSessions()
        #expect(jobs.runningJobs == .loaded([]))

        let unsupported = JobsTransport()
        await unsupported.setListStatus(404)
        let other = try await makeService(unsupported)
        await other.refreshRunningSessions()
        #expect(other.runningJobs == .unsupported)
    }

    @Test func failureKeepsTheLastReadAndSaysSo() async throws {
        let transport = JobsTransport()
        await transport.setJobs([JobFixture.shell(id: "job_1", status: "running")])
        let jobs = try await makeService(transport)
        await jobs.refreshRunningSessions()
        await transport.setListStatus(503)
        await jobs.refreshRunningSessions()

        guard case .failed(_, let lastKnown) = jobs.runningJobs else { Issue.record("not failed"); return }
        #expect(lastKnown?.map(\.id) == ["job_1"])
        #expect(jobs.sessionIDsWithRunningJobs == ["ses_parent"])
    }

    @Test func failureWithoutAPriorReadHasNoJobs() async throws {
        let transport = JobsTransport()
        await transport.setListStatus(503)
        let jobs = try await makeService(transport)
        await jobs.refreshRunningSessions()

        guard case .failed(_, let lastKnown) = jobs.runningJobs else { Issue.record("not failed"); return }
        #expect(lastKnown == nil)
    }

    @Test func summaryNamesOwnerAndProject() {
        let job = try! JSONDecoder().decode(OCV2Job.self, from: Data(JobFixture.shell(id: "j", status: "running").utf8))
        let owner = OCSession(
            id: "ses_parent", projectID: "prj", directory: "/Users/me/Developer/OpenLens", parentID: nil,
            title: "Ship it", version: nil, time: .init(created: 0, updated: 0), share: nil, revert: nil,
            agent: nil, model: nil, outcome: nil
        )
        let summary = ActivityJobSummary(job: job, owner: owner)
        #expect(summary.ownerTitle == "Ship it")
        #expect(summary.projectName == "OpenLens")
        #expect(summary.title == "npm test")
        #expect(ActivityJobSummary(job: job, owner: nil).ownerTitle == nil)
    }
}

struct InboxOwnerLineTests {
    @Test func namesProjectAndSession() {
        let session = OCSession(
            id: "s", projectID: nil, directory: "/work/OpenLens", parentID: nil, title: "Fix login",
            version: nil, time: .init(created: 0, updated: 0), share: nil, revert: nil,
            agent: nil, model: nil, outcome: nil
        )
        #expect(InboxRootView.ownerLine(for: session) == "OpenLens · Fix login")
        #expect(InboxRootView.ownerLine(for: nil) == nil)
    }
}

@MainActor
struct ActivityStopTests {
    @Test func confirmationNamesTheJobAndItsSession() throws {
        let job = try JSONDecoder().decode(OCV2Job.self, from: Data(JobFixture.shell(id: "j", status: "running").utf8))
        #expect(ActivityJobDetailView.confirmationMessage(job: job, ownerTitle: "Ship it")
            == "npm test in \u{201C}Ship it\u{201D}. Other jobs keep running.")
        #expect(ActivityJobDetailView.confirmationMessage(job: job, ownerTitle: nil) == "npm test. Other jobs keep running.")
    }

    @Test func stoppingOneJobLeavesTheOthersRunning() async throws {
        let transport = JobsTransport()
        await transport.setJobs([
            JobFixture.shell(id: "job_1", status: "running"),
            JobFixture.shell(id: "job_2", status: "running"),
        ])
        let api = OpenCodeClient(baseURL: URL(string: "https://example.com")!, transport: transport)
        let connection = ConnectionManager(testClient: api, capabilities: try await api.probeCapabilities())
        let jobs = BackgroundJobsService(connection: connection)
        await jobs.refreshRunningSessions()

        await jobs.cancel(jobID: "job_1", sessionID: "ses_parent")

        let cancels = await transport.requests().filter { $0.method == "POST" }
        #expect(cancels.count == 1)
        #expect(cancels.first?.path.contains("job_1") == true)
        #expect(jobs.cancelOutcome(for: "job_2") == nil)
    }
}

struct ActivityJobTreeTests {
    private func job(_ id: String, session: String, child: String? = nil) -> OCV2Job {
        let childField = child.map { #","childSessionID":"\#($0)","agent":"explore","description":"d""# } ?? ""
        let kind = child == nil ? "shell" : "subagent"
        let json = #"{"kind":"\#(kind)","id":"\#(id)","sessionID":"\#(session)","status":"running","time":{"started":1}\#(childField),"command":"c"}"#
        return try! JSONDecoder().decode(OCV2Job.self, from: Data(json.utf8))
    }

    @Test func subagentJobsNestAndCountOnce() {
        let jobs = [job("sub", session: "main", child: "kid"), job("sh", session: "kid")]
        let tree = ActivityJobTree.build(jobs: jobs, parents: ["kid": "main"])
        #expect(tree.groups.count == 1)
        #expect(tree.groups[0].rootSessionID == "main")
        #expect(tree.groups[0].nodes.map(\.id) == ["sub"])
        #expect(tree.groups[0].nodes[0].children.map(\.id) == ["sh"])
        #expect(tree.jobCount == 2)
    }

    @Test func childOnlyWorkStillGroupsUnderTheMainSession() {
        let tree = ActivityJobTree.build(jobs: [job("sh", session: "kid")], parents: ["kid": "main"])
        #expect(tree.groups.map(\.rootSessionID) == ["main"])
    }

    @Test func unknownParentKeepsTheJobVisible() {
        let tree = ActivityJobTree.build(jobs: [job("sh", session: "orphan")], parents: [:])
        #expect(tree.groups.map(\.rootSessionID) == ["orphan"])
        #expect(tree.jobCount == 1)
    }

    @Test func loopedSessionLinksDoNotHideOrHangJobs() {
        let tree = ActivityJobTree.build(
            jobs: [job("a", session: "x"), job("b", session: "y")],
            parents: ["x": "y", "y": "x"]
        )
        #expect(tree.jobCount == 2)
    }

    @Test func loopedSubagentJobsStayTopLevel() {
        let jobs = [job("a", session: "s1", child: "s2"), job("b", session: "s2", child: "s1")]
        let tree = ActivityJobTree.build(jobs: jobs, parents: [:])
        #expect(tree.jobCount == 2)
    }

    @Test func duplicateJobIDsAreCountedOnce() {
        let tree = ActivityJobTree.build(jobs: [job("a", session: "s"), job("a", session: "s")], parents: [:])
        #expect(tree.jobCount == 1)
    }

    @Test func ancestorsOfAWorkingSessionCountAsWorking() async throws {
        let transport = JobsTransport()
        await transport.setJobs([JobFixture.shell(id: "j", status: "running", sessionID: "kid")])
        let api = OpenCodeClient(baseURL: URL(string: "https://example.com")!, transport: transport)
        let connection = await ConnectionManager(testClient: api, capabilities: try await api.probeCapabilities())
        let jobs = await BackgroundJobsService(connection: connection)
        await jobs.refreshRunningSessions()
        await jobs.registerParent(sessionID: "kid", parentID: "main")
        #expect(await jobs.sessionIDsWithRunningJobs == ["kid", "main"])
    }
}

@MainActor
struct ActivityHistoryTests {
    private func makeService(_ transport: JobsTransport) async throws -> BackgroundJobsService {
        let api = OpenCodeClient(baseURL: URL(string: "https://example.com")!, transport: transport)
        let connection = ConnectionManager(testClient: api, capabilities: try await api.probeCapabilities())
        return BackgroundJobsService(connection: connection)
    }

    @Test func serverFinishedJobsKeepTheirEnding() async throws {
        let transport = JobsTransport()
        await transport.setJobs([
            JobFixture.shell(id: "a", status: "completed"),
            JobFixture.shell(id: "b", status: "error"),
            JobFixture.shell(id: "c", status: "cancelled"),
            JobFixture.shell(id: "d", status: "running"),
        ])
        let jobs = try await makeService(transport)
        await jobs.refreshHistory()

        #expect(jobs.historyScope == .server)
        #expect(Set(jobs.history.map(\.id)) == ["a", "b", "c"])
        #expect(jobs.history.first { $0.id == "b" }?.ending == .failed)
    }

    @Test func aJobLeavingTheRunningListIsUnknownNotSuccess() async throws {
        let transport = JobsTransport()
        await transport.setJobs([JobFixture.shell(id: "a", status: "running")])
        let jobs = try await makeService(transport)
        await jobs.refreshRunningSessions()
        await transport.setJobs([])
        await jobs.refreshRunningSessions()
        await jobs.refreshHistory()

        #expect(jobs.history.map(\.ending) == [.unknown])
        #expect(jobs.history.first?.isObservedOnly == true)
        #expect(jobs.historyScope == .observedOnly)
    }

    @Test func theServersResultReplacesTheObservationOnce() async throws {
        let transport = JobsTransport()
        await transport.setJobs([JobFixture.shell(id: "a", status: "running")])
        let jobs = try await makeService(transport)
        await jobs.refreshRunningSessions()
        await transport.setJobs([JobFixture.shell(id: "a", status: "completed")])
        await jobs.refreshRunningSessions()
        await jobs.refreshHistory()
        await jobs.refreshHistory()

        #expect(jobs.history.map(\.id) == ["a"])
        #expect(jobs.history.first?.ending == .completed)
        #expect(jobs.history.first?.isObservedOnly == false)
    }
}
