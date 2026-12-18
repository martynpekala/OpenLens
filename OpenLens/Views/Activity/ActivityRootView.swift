import SwiftUI

/// What a running job row shows. Pure so the naming rules can be tested.
struct ActivityJobSummary: Equatable, Identifiable {
    let job: OCV2Job
    /// Title of the session that owns the job, when it is known.
    let ownerTitle: String?
    /// Last path component of the owner's directory, falling back to its project id.
    let projectName: String?

    var id: String { job.id }
    var title: String { BackgroundJobRow.title(for: job) }
    var startedAt: Date { Date(timeIntervalSince1970: job.startedAt / 1000) }

    init(job: OCV2Job, owner: OCSession?) {
        self.job = job
        ownerTitle = owner?.title.nilIfBlank
        projectName = owner.flatMap(Self.projectName(for:))
    }

    static func projectName(for session: OCSession) -> String? {
        if let directory = session.directory?.trimmingCharacters(in: .whitespacesAndNewlines), !directory.isEmpty {
            let last = URL(fileURLWithPath: directory).lastPathComponent
            if !last.isEmpty { return last }
        }
        return session.projectID?.nilIfBlank
    }

    /// Longest-running first, so a job that has been stuck for hours is not buried.
    static func ordered(_ jobs: [OCV2Job]) -> [OCV2Job] {
        jobs.sorted { $0.startedAt < $1.startedAt }
    }
}

/// Running background jobs from every project on the server, not just the open chat.
struct ActivityRootView: View {
    @Bindable var chatClient: ChatClient
    /// Opens the session that owns a job.
    var openSession: (OCSession) -> Void

    @Environment(\.backgroundJobs) private var backgroundJobs
    @Environment(\.sessionsService) private var sessionsService
    @State private var owners: [String: OCSession] = [:]
    @State private var openFailure: String?
    /// Bumped to reload the pending requests shown above the jobs.
    @State private var inboxRefreshToken = 0
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var contentWidth: CGFloat = 0
    /// The job being inspected: pushed on a narrow screen, shown beside the list on a wide one.
    @State private var selectedJobID: String?
    /// Last known copy of the selected job, kept after it leaves the running list.
    @State private var selectedJobSnapshot: OCV2Job?

    private var usesSplitLayout: Bool {
        horizontalSizeClass == .regular && contentWidth >= 700
    }

    var body: some View {
        Group {
            if usesSplitLayout {
                HStack(spacing: 0) {
                    content.frame(width: 380)
                    Divider()
                    detailPane.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                content
            }
        }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
            .navigationDestination(isPresented: Binding(
                get: { !usesSplitLayout && selectedJobID != nil },
                set: { if !$0 { selectedJobID = nil; selectedJobSnapshot = nil } }
            )) {
                detailPane
            }
            .onChange(of: backgroundJobs.runningJobs) { _, _ in refreshSnapshot() }
            .navigationTitle("Activity")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                await reload()
                if ScreenshotFixtures.isEnabled,
                   ProcessInfo.processInfo.arguments.contains("SCREENSHOT_ACTIVITY_DETAIL"),
                   let job = ActivityJobSummary.ordered(backgroundJobs.runningJobs.jobs).first {
                    selectedJobID = job.id
                    selectedJobSnapshot = job
                }
            }
            .task {
                // Requests answered on another device disappear on the next pass.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(20))
                    inboxRefreshToken += 1
                }
            }
            .task(id: backgroundJobs.runningJobs) { await loadOwners() }
            .refreshable { await reload() }
            .alert("Couldn't open the session", isPresented: Binding(
                get: { openFailure != nil }, set: { if !$0 { openFailure = nil } }
            )) {
                Button(AppText.done, role: .cancel) {}
            } message: {
                Text(openFailure ?? "")
            }
    }

    private var content: some View {
        List {
            Section {
                InboxRootView(chatClient: chatClient, embedded: true, refreshToken: inboxRefreshToken)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            jobsSections
        }
        .environment(\.defaultMinListRowHeight, 0)
    }

    @ViewBuilder
    private var jobsSections: some View {
        switch backgroundJobs.runningJobs {
        case .loading:
            placeholder { ProgressView() }
        case .unsupported:
            placeholder {
                ContentUnavailableView(
                    "Jobs Aren't Available",
                    systemImage: "gearshape.2",
                    description: Text("This server doesn't report background jobs. Connect to an OpenCode server that supports them.")
                )
            }
        case .failed(let message, let lastKnown) where lastKnown == nil:
            placeholder {
                ContentUnavailableView {
                    Label("Couldn't Load Jobs", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button(AppText.tryAgain) { Task { await reload() } }
                }
            }
        case .loaded(let jobs) where jobs.isEmpty:
            placeholder {
                ContentUnavailableView(
                    "Nothing Running",
                    systemImage: "checkmark.circle",
                    description: Text("No background jobs are running on this server.")
                )
            }
        case .loaded, .failed:
            jobList
        }
    }

    private func placeholder<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Section {
            content()
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder
    private var jobList: some View {
        let jobs = ActivityJobSummary.ordered(backgroundJobs.runningJobs.jobs)
        if case .failed(let message, _) = backgroundJobs.runningJobs {
            Section {
                Label {
                    Text("Couldn't refresh. Showing the last result. \(message)")
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .font(.footnote)
                .foregroundStyle(Color.appWarning)
            }
        }
        Section {
            ForEach(jobs) { job in
                let summary = ActivityJobSummary(job: job, owner: owners[job.sessionID])
                Button {
                    selectedJobID = job.id
                    selectedJobSnapshot = job
                } label: {
                    ActivityJobRow(summary: summary)
                }
                .tint(.primary)
                .listRowBackground(usesSplitLayout && selectedJobID == job.id ? Color.appTertiary : nil)
                .accessibilityAddTraits(selectedJobID == job.id ? .isSelected : [])
            }
        } header: {
            Text("Running")
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        if let job = selectedJobSnapshot {
            ActivityJobDetailView(
                job: job,
                owner: owners[job.sessionID],
                isStillRunning: backgroundJobs.runningJobs.jobs.contains { $0.id == job.id },
                openSession: { Task { await open(sessionID: job.sessionID) } },
                setsNavigationTitle: !usesSplitLayout
            )
        } else {
            ContentUnavailableView(
                "No Job Selected",
                systemImage: "waveform.path.ecg",
                description: Text("Pick a running job to see its details.")
            )
        }
    }

    /// Keeps the selected job's latest copy; once it leaves the running list the last copy stays.
    private func refreshSnapshot() {
        guard let id = selectedJobID,
              let fresh = backgroundJobs.runningJobs.jobs.first(where: { $0.id == id }) else { return }
        selectedJobSnapshot = fresh
    }

    private func reload() async {
        inboxRefreshToken += 1
        await backgroundJobs.refreshRunningSessions()
    }

    /// Only the session records are read (one per owner), never their conversations.
    private func loadOwners() async {
        let ids = Set(backgroundJobs.runningJobs.jobs.map(\.sessionID)).subtracting(owners.keys)
        for id in ids {
            if let session = try? await sessionsService.getSession(id: id) {
                owners[id] = session
            }
        }
    }

    private func open(sessionID: String) async {
        do {
            let session: OCSession
            if let cached = owners[sessionID] {
                session = cached
            } else {
                session = try await sessionsService.getSession(id: sessionID)
                owners[sessionID] = session
            }
            openSession(session)
        } catch {
            openFailure = error.localizedDescription
        }
    }
}

private struct ActivityJobRow: View {
    let summary: ActivityJobSummary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: BackgroundJobRow.systemImage(for: summary.job.kind))
                .foregroundStyle(Color.appSecondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(summary.title)
                    .font(summary.job.kind == .shell ? .system(size: 14, design: .monospaced) : .system(size: 15, weight: .medium))
                    .lineLimit(2)
                if let owner = summary.ownerTitle {
                    Text(owner)
                        .font(.system(size: 13))
                        .lineLimit(1)
                }
                (Text(BackgroundJobRow.kindName(for: summary.job.kind))
                    + Text(summary.projectName.map { " · \($0)" } ?? "")
                    + Text(" · ")
                    + Text(summary.startedAt, style: .relative))
                    .font(.system(size: 12))
                    .foregroundStyle(Color.appSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.appSecondary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the session")
    }
}

/// One job in full, with stop and a way to its session.
struct ActivityJobDetailView: View {
    let job: OCV2Job
    let owner: OCSession?
    /// False once the job has left the server's running list.
    let isStillRunning: Bool
    let openSession: () -> Void
    /// Pushed on its own (narrow). In a split layout the screen keeps the Activity title.
    var setsNavigationTitle = false

    @Environment(\.backgroundJobs) private var backgroundJobs
    @State private var isConfirmingStop = false

    var body: some View {
        let summary = ActivityJobSummary(job: job, owner: owner)
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label(BackgroundJobRow.kindName(for: job.kind), systemImage: BackgroundJobRow.systemImage(for: job.kind))
                        .font(.footnote)
                        .foregroundStyle(Color.appSecondary)
                    Text(summary.title)
                        .font(job.kind == .shell ? .system(.body, design: .monospaced) : .headline)
                        .textSelection(.enabled)
                }
                LabeledContent("Status", value: statusText)
                LabeledContent("Started") { Text(summary.startedAt, style: .relative) }
                if let owner = summary.ownerTitle { LabeledContent("Session", value: owner) }
                if let project = summary.projectName { LabeledContent("Project", value: project) }
                if let description = job.description?.nilIfBlank, job.kind == .subagent {
                    LabeledContent("Task", value: description)
                }
            }

            Section {
                Button(action: openSession) {
                    Label("Open Session", systemImage: "arrow.up.right.circle")
                }
                if isStillRunning && job.isRunning {
                    stopControl
                }
                if let outcome = backgroundJobs.cancelOutcome(for: job.id) {
                    Text(BackgroundJobRow.message(for: outcome))
                        .font(.footnote)
                        .foregroundStyle(outcomeIsFailure(outcome) ? Color.appWarning : Color.appSecondary)
                } else if !isStillRunning {
                    Text("This job is no longer in the running list. Open the session to see how it ended.")
                        .font(.footnote)
                        .foregroundStyle(Color.appSecondary)
                }
            }
        }
        .modifier(OptionalJobTitle(isEnabled: setsNavigationTitle))
    }

    private var statusText: String {
        if !isStillRunning && job.isRunning { return "No longer running" }
        return BackgroundJobRow.statusName(for: job.status)
    }

    @ViewBuilder
    private var stopControl: some View {
        if backgroundJobs.isCancelling(job.id) {
            HStack {
                ProgressView()
                Text(AppText.backgroundJobsCancelling)
                    .foregroundStyle(Color.appSecondary)
            }
        } else {
            Button(role: .destructive) {
                isConfirmingStop = true
            } label: {
                Label("Stop Job", systemImage: "stop.circle")
            }
            .confirmationDialog("Stop this job?", isPresented: $isConfirmingStop, titleVisibility: .visible) {
                Button("Stop Job", role: .destructive) {
                    Task { await backgroundJobs.cancel(jobID: job.id, sessionID: job.sessionID) }
                }
            } message: {
                Text(Self.confirmationMessage(job: job, ownerTitle: owner?.title.nilIfBlank))
            }
        }
    }

    /// Names the job and its session; other jobs keep running.
    static func confirmationMessage(job: OCV2Job, ownerTitle: String?) -> String {
        let name = BackgroundJobRow.title(for: job)
        guard let ownerTitle else { return "\(name). Other jobs keep running." }
        return "\(name) in \u{201C}\(ownerTitle)\u{201D}. Other jobs keep running."
    }

    private func outcomeIsFailure(_ outcome: BackgroundJobsService.CancelOutcome) -> Bool {
        if case .failed = outcome { return true }
        return false
    }
}

private struct OptionalJobTitle: ViewModifier {
    let isEnabled: Bool

    func body(content: Content) -> some View {
        if isEnabled {
            content
                .navigationTitle("Job")
                .navigationBarTitleDisplayMode(.inline)
        } else {
            content
        }
    }
}
