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

    var body: some View {
        content
            .navigationTitle("Activity")
            .navigationBarTitleDisplayMode(.inline)
            .task { await reload() }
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
                    Task { await open(sessionID: job.sessionID) }
                } label: {
                    ActivityJobRow(summary: summary)
                }
                .tint(.primary)
            }
        } header: {
            Text("Running")
        }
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
