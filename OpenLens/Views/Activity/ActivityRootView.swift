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
    @Environment(\.inboxService) private var inboxService
    /// "jobs" (the list with a detail pane) or "sessions" (one card per conversation). Kept across launches.
    @AppStorage("activityWideMode") private var wideMode = "jobs"
    @AppStorage("activityPinnedSessions") private var pinnedRaw = "[]"
    @State private var decisionSessionIDs: [String] = []
    @State private var inboxLoadedAt: Date?

    private var usesSplitLayout: Bool {
        horizontalSizeClass == .regular && contentWidth >= 700
    }

    var body: some View {
        Group {
            if usesSplitLayout, wideMode == "sessions" {
                monitorView
            } else if usesSplitLayout {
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
            .toolbar {
                if usesSplitLayout {
                    ToolbarItem(placement: .principal) {
                        Picker("View", selection: $wideMode) {
                            Text("Jobs").tag("jobs")
                            Text("By Session").tag("sessions")
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 240)
                    }
                }
            }
            .task {
                await reload()
                if ScreenshotFixtures.isEnabled,
                   ProcessInfo.processInfo.arguments.contains("SCREENSHOT_ACTIVITY_DETAIL"),
                   let job = ActivityJobSummary.ordered(backgroundJobs.runningJobs.jobs).first {
                    selectedJobID = job.id
                    selectedJobSnapshot = job
                } else if ScreenshotFixtures.isEnabled,
                          ProcessInfo.processInfo.arguments.contains("SCREENSHOT_ACTIVITY_HISTORY_DETAIL"),
                          let entry = backgroundJobs.history.last {
                    selectedJobID = entry.id
                    selectedJobSnapshot = entry.job
                }
            }
            .task {
                // Requests answered on another device disappear on the next pass.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(20))
                    inboxRefreshToken += 1
                    await loadDecisions()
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
            historySection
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

    @ViewBuilder
    private var historySection: some View {
        let entries = backgroundJobs.history
        if !entries.isEmpty {
            Section {
                ForEach(entries) { entry in
                    Button {
                        selectedJobID = entry.id
                        selectedJobSnapshot = entry.job
                    } label: {
                        ActivityHistoryRow(entry: entry, owner: owners[entry.job.sessionID])
                    }
                    .tint(.primary)
                    .listRowBackground(usesSplitLayout && selectedJobID == entry.id ? Color.appTertiary : nil)
                    .accessibilityAddTraits(selectedJobID == entry.id ? .isSelected : [])
                }
            } header: {
                Text("Recent")
            } footer: {
                Text(Self.historyCaption(for: backgroundJobs.historyScope))
            }
        }
    }

    static func historyCaption(for scope: BackgroundJobsService.HistoryScope) -> String {
        switch scope {
        case .server:
            "Jobs the server reports as finished. A job leaving the running list is not a sign it succeeded."
        case .observedOnly, .notLoaded:
            "This server lists only running jobs, so Recent shows what this device saw finish since the app connected. Their result is unknown; open the session to check."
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
        let tree = ActivityJobTree.build(jobs: jobs, parents: backgroundJobs.sessionParents)
        ForEach(tree.groups) { group in
            Section {
                ForEach(group.nodes) { node in
                    ActivityNodeView(
                        node: node,
                        owners: owners,
                        selectedJobID: selectedJobID,
                        highlightsSelection: usesSplitLayout,
                        onSelect: { job in
                            selectedJobID = job.id
                            selectedJobSnapshot = job
                        }
                    )
                }
            } header: {
                groupHeader(group)
            }
        }
    }

    private func groupHeader(_ group: ActivityJobTree.Group) -> some View {
        let root = owners[group.rootSessionID]
        let title = root?.title.nilIfBlank ?? "Running"
        let project = root.flatMap(ActivityJobSummary.projectName(for:))
        return HStack {
            Text([project, title].compactMap { $0 }.joined(separator: " · "))
                .lineLimit(1)
            Spacer()
            Text(group.jobCount == 1 ? "1 job" : "\(group.jobCount) jobs")
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        if let job = selectedJobSnapshot {
            ActivityJobDetailView(
                job: job,
                owner: owners[job.sessionID],
                isStillRunning: backgroundJobs.runningJobs.jobs.contains { $0.id == job.id },
                historyEntry: backgroundJobs.history.first { $0.id == job.id },
                openSession: { Task { await open(sessionID: job.sessionID) } },
                openChildSession: job.childSessionID.map { child in { Task { await open(sessionID: child) } } },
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
        await loadDecisions()
        await backgroundJobs.refreshRunningSessions()
        await backgroundJobs.refreshHistory()
    }

    /// Only the session records are read (each job's session and its ancestors), never their conversations.
    private func loadOwners() async {
        for job in backgroundJobs.runningJobs.jobs {
            var next: String? = job.sessionID
            var depth = 0
            while let id = next, depth < 8 {
                depth += 1
                if let known = owners[id] {
                    next = known.parentID?.nilIfBlank
                    if let parent = next, owners[parent] != nil { break }
                    continue
                }
                guard let session = try? await sessionsService.getSession(id: id) else { break }
                owners[id] = session
                backgroundJobs.registerParent(sessionID: id, parentID: session.parentID)
                next = session.parentID?.nilIfBlank
            }
        }
    }

    // MARK: - By Session

    private var pins: Set<String> { ActivityMonitor.decodePins(pinnedRaw) }

    private var monitorCards: [ActivityMonitorCard] {
        ActivityMonitor.cards(
            runningJobs: backgroundJobs.runningJobs.jobs, history: backgroundJobs.history,
            pendingDecisionSessionIDs: decisionSessionIDs, parents: backgroundJobs.sessionParents, pinned: pins
        )
    }

    private func togglePin(_ id: String) {
        var current = pins
        if current.contains(id) { current.remove(id) } else { current.insert(id) }
        pinnedRaw = ActivityMonitor.encodePins(current)
    }

    private func loadDecisions() async {
        guard let snapshot = try? await inboxService.loadInbox() else { return }
        decisionSessionIDs = snapshot.permissions.compactMap(\.sessionID) + snapshot.questions.map(\.sessionID) + snapshot.sessionForms.map(\.sessionID)
        inboxLoadedAt = Date()
    }

    private var monitorView: some View {
        let cards = monitorCards
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if case .failed(let message, _) = backgroundJobs.runningJobs {
                    Label("Couldn't refresh (\(message)). Showing the last data\(inboxLoadedAt.map { ", decisions from \($0.formatted(.relative(presentation: .named)))" } ?? "").", systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(Color.appWarning)
                }
                if cards.isEmpty {
                    ContentUnavailableView("Nothing to Monitor", systemImage: "rectangle.3.group",
                                           description: Text("Running jobs, decisions and recent results appear here per conversation. Pin a conversation to keep it here."))
                } else {
                    let grouped = Dictionary(grouping: cards) { $0.isPinned ? "Pinned" : (projectName(for: $0.sessionID) ?? "Other") }
                    let titles = grouped.keys.sorted { a, b in
                        if a == "Pinned" { return true }
                        if b == "Pinned" { return false }
                        return a < b
                    }
                    ForEach(titles, id: \.self) { title in
                        Text(title).font(.footnote.weight(.semibold)).foregroundStyle(Color.appSecondary).padding(.top, 6)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 12)], spacing: 12) {
                            ForEach(grouped[title] ?? []) { card in
                                monitorCard(card)
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .background(Color.appBackground)
        .task(id: monitorCards.map(\.sessionID)) {
            for id in monitorCards.map(\.sessionID) where owners[id] == nil {
                if let session = try? await sessionsService.getSession(id: id) { owners[id] = session }
            }
        }
    }

    private func projectName(for sessionID: String) -> String? {
        owners[sessionID].flatMap(ActivityJobSummary.projectName(for:))
    }

    private func monitorCard(_ card: ActivityMonitorCard) -> some View {
        Button {
            Task { await open(sessionID: card.sessionID) }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(owners[card.sessionID]?.title.nilIfBlank ?? "Conversation")
                        .font(.system(size: 15, weight: .semibold)).lineLimit(2)
                    Spacer()
                    if card.isPinned { Image(systemName: "pin.fill").font(.system(size: 12)).foregroundStyle(Color.appSecondary) }
                }
                if let project = projectName(for: card.sessionID) {
                    Text(project).font(.footnote).foregroundStyle(Color.appSecondary)
                }
                Divider()
                monitorLine("Progress", card.runningJobs > 0 ? "\(card.runningJobs) running" : "Nothing running", tone: card.runningJobs > 0 ? .primary : .secondary)
                monitorLine("Decisions", card.pendingDecisions > 0 ? "\(card.pendingDecisions) waiting for you" : "None waiting", tone: card.pendingDecisions > 0 ? Color.appWarning : .secondary)
                monitorLine("Last result", Self.resultText(card), tone: .secondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(card.isPinned ? "Unpin" : "Pin", systemImage: card.isPinned ? "pin.slash" : "pin") { togglePin(card.sessionID) }
        }
    }

    private func monitorLine(_ title: String, _ value: String, tone: Color) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.footnote).foregroundStyle(Color.appSecondary)
            Spacer()
            Text(value).font(.footnote).foregroundStyle(tone).multilineTextAlignment(.trailing)
        }
    }

    static func resultText(_ card: ActivityMonitorCard) -> String {
        guard let ending = card.lastEnding else { return "None recently" }
        let word: String
        switch ending {
        case .completed: word = "Completed"
        case .failed: word = "Failed"
        case .cancelled: word = "Cancelled"
        case .unknown: word = "Finished, result unknown"
        }
        let when = card.lastEndedAt.map { " " + $0.formatted(.relative(presentation: .named)) } ?? ""
        return word + when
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
    /// How the job ended, once it is in the history.
    var historyEntry: BackgroundJobsService.HistoryEntry?
    let openSession: () -> Void
    /// Opens the conversation of the subagent that runs this job.
    var openChildSession: (() -> Void)?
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
                if let openChildSession {
                    Button(action: openChildSession) {
                        Label(AppText.openChildSession, systemImage: "person.2")
                    }
                }
                if isStillRunning && job.isRunning {
                    stopControl
                }
                if let outcome = backgroundJobs.cancelOutcome(for: job.id) {
                    Text(BackgroundJobRow.message(for: outcome))
                        .font(.footnote)
                        .foregroundStyle(outcomeIsFailure(outcome) ? Color.appWarning : Color.appSecondary)
                } else if !isStillRunning {
                    Text(historyEntry?.ending == .unknown || historyEntry == nil
                        ? "This job is no longer in the running list and the server gave no result. Open the session to see how it ended."
                        : "Open the session to see the result.")
                        .font(.footnote)
                        .foregroundStyle(Color.appSecondary)
                }
            }
        }
        .modifier(OptionalJobTitle(isEnabled: setsNavigationTitle))
    }

    private var statusText: String {
        if let historyEntry {
            return Self.endingName(historyEntry.ending)
        }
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

    static func endingName(_ ending: BackgroundJobsService.JobEnding) -> String {
        switch ending {
        case .completed: "Completed"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        case .unknown: "Ended, result unknown"
        }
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

/// A job row; a subagent's own jobs nest under it and can be collapsed.
private struct ActivityNodeView: View {
    let node: ActivityJobTree.Node
    let owners: [String: OCSession]
    let selectedJobID: String?
    let highlightsSelection: Bool
    let onSelect: (OCV2Job) -> Void

    @State private var isExpanded = true

    var body: some View {
        if node.children.isEmpty {
            row
        } else {
            DisclosureGroup(isExpanded: $isExpanded) {
                ForEach(node.children) { child in
                    ActivityNodeView(
                        node: child, owners: owners, selectedJobID: selectedJobID,
                        highlightsSelection: highlightsSelection, onSelect: onSelect
                    )
                }
            } label: {
                row
            }
        }
    }

    private var row: some View {
        Button {
            onSelect(node.job)
        } label: {
            ActivityJobRow(summary: ActivityJobSummary(job: node.job, owner: owners[node.job.sessionID]))
        }
        .tint(.primary)
        .listRowBackground(highlightsSelection && selectedJobID == node.job.id ? Color.appTertiary : nil)
        .accessibilityAddTraits(selectedJobID == node.job.id ? .isSelected : [])
    }
}

private struct ActivityHistoryRow: View {
    let entry: BackgroundJobsService.HistoryEntry
    let owner: OCSession?

    var body: some View {
        let summary = ActivityJobSummary(job: entry.job, owner: owner)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(summary.title)
                    .font(entry.job.kind == .shell ? .system(size: 14, design: .monospaced) : .system(size: 15, weight: .medium))
                    .lineLimit(2)
                if let ownerTitle = summary.ownerTitle {
                    Text(ownerTitle).font(.system(size: 13)).lineLimit(1)
                }
                HStack(spacing: 4) {
                    Text(ActivityJobDetailView.endingName(entry.ending))
                    if let endedAt = entry.endedAt {
                        Text("·")
                        Text(endedAt, style: .relative)
                        Text("ago")
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(Color.appSecondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.appSecondary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows the job and opens its session")
    }

    private var symbol: String {
        switch entry.ending {
        case .completed: "checkmark.circle.fill"
        case .failed: "xmark.octagon.fill"
        case .cancelled: "slash.circle"
        case .unknown: "questionmark.circle"
        }
    }

    private var tint: Color {
        switch entry.ending {
        case .completed: .green
        case .failed: .red
        case .cancelled, .unknown: Color.appSecondary
        }
    }
}
