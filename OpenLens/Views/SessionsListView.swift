import SwiftUI

/// Session list view with create, delete, and select.
/// Uses SessionsService directly with view-local state.
struct SessionsListView: View {
    enum PresentationStyle: Equatable {
        case navigation
        case sidebar
    }

    private struct NewSessionRequest: Identifiable {
        let id = UUID()
    }

    private struct SessionProjectGroup: Identifiable {
        let id: String
        let title: String
        let subtitle: String?
        let sessions: [OCSession]

        var visibleSessions: [OCSession] {
            Array(sessions.prefix(Self.collapsedSessionLimit))
        }

        var hiddenSessionCount: Int {
            max(sessions.count - Self.collapsedSessionLimit, 0)
        }

        static let collapsedSessionLimit = 4
    }

    private static let sessionExpansionAnimation: Animation = .spring(response: 0.28, dampingFraction: 0.9)

    // MARK: - View State

    enum InitialState {
        case loaded([OCSession])
        case error(String)
    }

    enum ViewState {
        case idle
        case loading
        case loaded
        case error(String)
    }

    @State private var viewState: ViewState
    @State private var sessions: [OCSession]
    @State private var sessionStatuses: [String: OCSessionStatus]
    @State private var openedSessionIDs: Set<String> = []
    @State private var failedOutcomeSessionIDs: Set<String> = []
    @State private var outcomeRefreshGeneration = 0

    @State private var newSessionRequest: NewSessionRequest?
    @State private var sessionToDelete: OCSession?
    @State private var showDeleteConfirmation = false
    @State private var expandedProjectIDs = Set<String>()

    let presentationStyle: PresentationStyle
    let selectedSessionID: String?
    var onSelect: (OCSession) -> Void
    var onDelete: (OCSession) -> Void
    /// Resolves the model a new session starts with; nil uses the server default.
    var newSessionModel: @MainActor () async -> OCV2ModelRef?

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.sessionsService) private var sessionsService
    @Environment(\.connection) private var connection
    @Environment(\.backgroundJobs) private var backgroundJobs

    init(
        initialState: InitialState,
        presentationStyle: PresentationStyle = .navigation,
        selectedSessionID: String? = nil,
        onSelect: @escaping (OCSession) -> Void,
        onDelete: @escaping (OCSession) -> Void = { _ in },
        newSessionModel: @escaping @MainActor () async -> OCV2ModelRef? = { nil }
    ) {
        self.presentationStyle = presentationStyle
        self.selectedSessionID = selectedSessionID
        self.onSelect = onSelect
        self.onDelete = onDelete
        self.newSessionModel = newSessionModel

        switch initialState {
        case .loaded(let sessions):
            self._viewState = State(initialValue: .loaded)
            self._sessions = State(initialValue: sessions)
        case .error(let message):
            self._viewState = State(initialValue: .error(message))
            self._sessions = State(initialValue: [])
        }

        self._sessionStatuses = State(initialValue: [:])
    }

    // MARK: - Convenience

    private var isLoading: Bool {
        if case .loading = viewState { return true }
        return false
    }

    private var errorMessage: String? {
        if case .error(let msg) = viewState { return msg }
        return nil
    }

    private var isSidebar: Bool {
        presentationStyle == .sidebar
    }

    private var groupedSessions: [SessionProjectGroup] {
        var groupedByID: [String: [OCSession]] = [:]
        var groupOrder: [String] = []
        var titles: [String: String] = [:]
        var subtitles: [String: String?] = [:]

        for session in sessions {
            let groupID = projectGroupID(for: session)
            if groupedByID[groupID] == nil {
                groupOrder.append(groupID)
            }
            groupedByID[groupID, default: []].append(session)
            titles[groupID] = projectTitle(for: session)
            subtitles[groupID] = projectSubtitle(for: session)
        }

        return groupOrder.compactMap { groupID in
            guard let groupedSessions = groupedByID[groupID] else { return nil }
            return SessionProjectGroup(
                id: groupID,
                title: titles[groupID] ?? AppText.projectFallback,
                subtitle: subtitles[groupID] ?? nil,
                sessions: groupedSessions
            )
        }
    }

    // MARK: - Body

    var body: some View {
        presentationContent
            .scrollEdgeEffectStyle(.soft, for: .bottom)
        .background(isSidebar ? Color.clear : Color.appBackground)
        .sheet(item: $newSessionRequest) { _ in
            NewSessionSheet(newSessionModel: newSessionModel) { session in
                handleCreatedSession(session)
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackground(Color.appBackground)
        }
        .confirmationDialog(
            AppText.deleteSession,
            isPresented: $showDeleteConfirmation,
            presenting: sessionToDelete
        ) { session in
            Button("\(AppText.delete) \"\(session.title)\"", role: .destructive) {
                deleteSession(session)
            }
            Button(AppText.cancel, role: .cancel) {}
        } message: { _ in
            Text(AppText.deleteSessionMessage)
        }
        .onChange(of: selectedSessionID, initial: true) { previousID, currentID in
            // Queue affected rows for the existing poll without restarting catalog recovery.
            openedSessionIDs.formUnion([previousID, currentID].compactMap { $0 })
        }
        .onChange(of: sessionsService.confirmedViewedMarkers, initial: true) { _, _ in
            sessions = sessionsService.applyingConfirmedViewedMarkers(to: sessions)
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await loadSessionStatuses(refreshInactive: true)
            guard connection.serverCapabilities?.protocolVersion == .v2
                    || (ScreenshotFixtures.isEnabled && ScreenshotFixtures.showsExecutionOutcomes) else { return }
            var lastAttentionRefresh = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                // Desktop viewing can change idle rows without an active-entry
                // transition. Reconcile attention periodically while visible.
                let refreshAttention = Date().timeIntervalSince(lastAttentionRefresh) >= 30
                await loadSessionStatuses(refreshAttention: refreshAttention)
                if refreshAttention { lastAttentionRefresh = Date() }
            }
        }
    }

    @ViewBuilder
    private var presentationContent: some View {
        if isSidebar {
            VStack(spacing: 0) {
                SessionsSidebarHeader(onCreate: presentNewSessionSheet)
                sessionStateContent
            }
        } else {
            sessionStateContent
                .safeAreaInset(edge: .bottom, alignment: .trailing, spacing: 0) {
                    newSessionButton
                        .padding(.trailing, 24)
                        .padding(.top, 12)
                        .padding(.bottom, 32)
                }
                .navigationBarTitleDisplayMode(.inline)
                .navigationTitle(AppText.sessions)
                .toolbar {
                    if let host = connection.serverHostDisplay {
                        ToolbarItem(placement: .principal) {
                            ServerSwitcherMenu(host: host, isReconnecting: connection.isReconnecting)
                        }
                        .sharedBackgroundVisibility(.hidden)
                    }
                }
        }
    }

    private var newSessionButton: some View {
        Button(action: presentNewSessionSheet) {
            Image(systemName: "plus")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(Color.appOnNeutralAction)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .tint(Color.appNeutralAction)
        .accessibilityLabel(AppText.newSession)
    }

    @ViewBuilder
    private var sessionStateContent: some View {
        if isLoading && sessions.isEmpty {
            ProgressView()
                .tint(Color.appSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage, sessions.isEmpty {
            SessionsLoadErrorView(
                message: errorMessage,
                retry: retryLoadingSessions
            )
        } else if sessions.isEmpty {
            emptyState
        } else {
            sessionList
        }
    }

    // MARK: - Session List

    private var sessionList: some View {
        ScrollView {
            LazyVStack(spacing: isSidebar ? 12 : 18) {
                ForEach(groupedSessions) { group in
                    projectSection(group)
                }
            }
            .padding(.horizontal, isSidebar ? 12 : 24)
            .padding(.top, isSidebar ? 10 : 16)
            .padding(.bottom, 16)
        }
        .refreshable {
            await loadSessions()
        }
    }

    private func projectSection(_ group: SessionProjectGroup) -> some View {
        let isExpanded = expandedProjectIDs.contains(group.id)
        let displayedSessions = isExpanded ? group.sessions : group.visibleSessions

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading) {
                    HStack(alignment: .center) {
                        Image(systemName: "folder")
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .foregroundStyle(Color.appPrimary)

                        Text(group.title)
                            .font(.system(size: isSidebar ? 15 : 18, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.appPrimary)
                            .lineLimit(1)

                        Text("\u{00B7}")
                            .font(.system(size: 12, design: .rounded))
                            .foregroundStyle(Color.appSecondary)

                        Text(AppText.groupedProjectCount(group.sessions.count))
                            .font(.system(size: 12, design: .rounded))
                            .foregroundStyle(Color.appSecondary)
                    }
                }

                Spacer()

                if group.hiddenSessionCount > 0 {
                    Button {
                        toggleProjectExpansion(group.id)
                    } label: {
                        Text(isExpanded ? AppText.showFewerSessions : AppText.showMoreSessions(group.hiddenSessionCount))
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.appAccent)
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(spacing: 0) {
                ForEach(Array(displayedSessions.enumerated()), id: \.element.id) { index, session in
                    Button {
                        openedSessionIDs.insert(session.id)
                        onSelect(session)
                    } label: {
                        sessionRow(session)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) {
                            sessionToDelete = session
                            showDeleteConfirmation = true
                        } label: {
                            Label(AppText.delete, systemImage: "trash")
                        }
                    }
                    .transition(.asymmetric(
                        insertion: .opacity
                            .combined(with: .move(edge: .top))
                            .combined(with: .scale(scale: 0.98, anchor: .top)),
                        removal: .opacity
                            .combined(with: .scale(scale: 0.98, anchor: .top))
                    ))
                }
            }
            .padding(.leading, 22)
        }
    }

    private func sessionRow(_ session: OCSession) -> some View {
        // A session with a running background job keeps working after its reply ends.
        let isBusy = sessionStatuses[session.id]?.type == .busy || sessionStatuses[session.id]?.type == .retry
            || backgroundJobs.sessionIDsWithRunningJobs.contains(session.id)
        let isSelected = isSidebar && selectedSessionID == session.id
        let showsListExecutionOutcomes = connection.serverCapabilities?.protocolVersion == .v2
            || ScreenshotFixtures.showsExecutionOutcomes

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                SessionWorkingTitle(
                    title: session.title.isEmpty ? AppText.titleUntitled : session.title,
                    isWorking: isBusy
                )

                if !isBusy, showsListExecutionOutcomes,
                          let outcome = session.executionOutcomeVisibleOnSessionList() {
                    ExecutionStatusView(state: outcome, idleTime: session.time.idle)
                } else if !isBusy, !showsListExecutionOutcomes {
                    Text(formattedDate(session.updatedAt))
                        .font(.system(size: 14, design: .rounded))
                        .foregroundStyle(Color.appSecondary)
                }
            }

            Spacer()

            if !isBusy, session.hasUnreadResult, showsListExecutionOutcomes {
                Text(AppText.unreadResult)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.appAccent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.appAccent.opacity(0.12), in: Capsule())
                    .accessibilityLabel(AppText.unreadResultAccessibility)
                    .accessibilityIdentifier("session.unreadResult.\(session.id)")
            }

            if !isSidebar {
                Image(systemName: "chevron.right")
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(Color.appSecondary.opacity(0.7))
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, isSidebar ? 10 : 0)
        .background(
            isSelected ? Color.appTertiary : Color.clear,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .contentShape(Rectangle())
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: 20) {
            RoundedRectangle(cornerRadius: 20)
                .fill(Color.appTertiary)
                .frame(width: 72, height: 72)
                .overlay {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(Color.appSecondary)
                }

            VStack(spacing: 6) {
                Text(AppText.emptySessionsTitle)
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.appPrimary)

                Text(AppText.emptySessionsSubtitle)
                    .font(.system(size: 14, design: .rounded))
                    .foregroundStyle(Color.appSecondary)
                    .multilineTextAlignment(.center)
            }

            Button {
                presentNewSessionSheet()
            } label: {
                Text(AppText.newSession)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.appOnAccent)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 13)
                    .background(
                        RoundedRectangle(cornerRadius: 14)
                            .fill(Color.appAccent)
                    )
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Side Effects (Service calls)

    private func loadSessions() async {
        guard !Task.isCancelled, !isLoading else { return }
        outcomeRefreshGeneration &+= 1
        let generation = outcomeRefreshGeneration
        viewState = .loading
        defer {
            if generation == outcomeRefreshGeneration, case .loading = viewState {
                viewState = .loaded
            }
        }
        do {
            let result = try await sessionsService.listAllSessions()
            guard !Task.isCancelled, generation == outcomeRefreshGeneration else { return }
            let requestedIDs = openedSessionIDs.union(failedOutcomeSessionIDs)
            let snapshot = await sessionsService.refreshSessionOutcomes(
                in: result, previousStatuses: sessionStatuses, openedSessionIDs: requestedIDs, refreshInactive: true
            )
            guard !Task.isCancelled, generation == outcomeRefreshGeneration else { return }
            applyExecutionSnapshot(snapshot, requestedIDs: requestedIDs)
            viewState = .loaded
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, generation == outcomeRefreshGeneration else { return }
            viewState = .error(error.localizedDescription)
        }
    }

    private func loadSessionStatuses(refreshInactive: Bool = false, refreshAttention: Bool = false) async {
        guard !sessions.isEmpty, !Task.isCancelled, !isLoading else { return }
        outcomeRefreshGeneration &+= 1
        let generation = outcomeRefreshGeneration
        let requestedIDs = openedSessionIDs.union(failedOutcomeSessionIDs)
        let snapshot = await sessionsService.refreshSessionOutcomes(
            in: sessions, previousStatuses: sessionStatuses, openedSessionIDs: requestedIDs, refreshInactive: refreshInactive
        )
        guard !Task.isCancelled, generation == outcomeRefreshGeneration else { return }
        applyExecutionSnapshot(snapshot, requestedIDs: requestedIDs)
        if connection.serverCapabilities?.protocolVersion == .v2 {
            await backgroundJobs.refreshRunningSessions()
        }
        if refreshAttention {
            let refreshed = await sessionsService.refreshUnreadResults(in: sessions, statuses: sessionStatuses)
            guard !Task.isCancelled, generation == outcomeRefreshGeneration else { return }
            sessions = sessionsService.applyingConfirmedViewedMarkers(to: refreshed)
        }
    }

    private func applyExecutionSnapshot(_ snapshot: SessionExecutionSnapshot, requestedIDs: Set<String>) {
        sessions = sessionsService.applyingConfirmedViewedMarkers(to: snapshot.sessions)
        sessionStatuses = snapshot.statuses
        failedOutcomeSessionIDs = snapshot.failedOutcomeSessionIDs
        openedSessionIDs.subtract(requestedIDs)
        pruneExpandedProjects(using: snapshot.sessions)
    }

    private func retryLoadingSessions() {
        Task {
            await loadSessions()
        }
    }

    private func presentNewSessionSheet() {
        newSessionRequest = NewSessionRequest()
    }

    private func handleCreatedSession(_ session: OCSession) {
        outcomeRefreshGeneration &+= 1
        openedSessionIDs.insert(session.id)
        viewState = .loaded
        sessions.insert(session, at: 0)
        pruneExpandedProjects(using: sessions)
        onSelect(session)
    }

    private func deleteSession(_ session: OCSession) {
        Task {
            do {
                try await sessionsService.deleteSession(session)
                outcomeRefreshGeneration &+= 1
                if case .loading = viewState { viewState = .loaded }
                sessions.removeAll { $0.id == session.id }
                pruneExpandedProjects(using: sessions)
                onDelete(session)
            } catch {
                viewState = .error(error.localizedDescription)
            }
        }
    }

    // MARK: - Helpers

    private static let relativeDateFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    private func formattedDate(_ timestamp: Double) -> String {
        guard timestamp > 0 else { return "" }
        let date = Date(timeIntervalSince1970: timestamp)
        return Self.relativeDateFormatter.localizedString(for: date, relativeTo: Date())
    }

    private func toggleProjectExpansion(_ groupID: String) {
        withAnimation(Self.sessionExpansionAnimation) {
            if expandedProjectIDs.contains(groupID) {
                expandedProjectIDs.remove(groupID)
            } else {
                expandedProjectIDs.insert(groupID)
            }
        }
    }

    private func pruneExpandedProjects(using sessions: [OCSession]) {
        let validGroupIDs = Set(sessions.map(projectGroupID(for:)))
        expandedProjectIDs = expandedProjectIDs.intersection(validGroupIDs)
    }

    private func projectGroupID(for session: OCSession) -> String {
        if let directory = normalizedDirectory(for: session), !directory.isEmpty {
            return "directory:\(directory)"
        }

        if let projectID = session.projectID?.trimmingCharacters(in: .whitespacesAndNewlines), !projectID.isEmpty {
            return "projectID:\(projectID)"
        }

        return "unknown"
    }

    private func projectTitle(for session: OCSession) -> String {
        if let directory = normalizedDirectory(for: session) {
            let lastComponent = URL(fileURLWithPath: directory).lastPathComponent
            if !lastComponent.isEmpty {
                return lastComponent
            }
        }

        if let projectID = session.projectID?.trimmingCharacters(in: .whitespacesAndNewlines), !projectID.isEmpty {
            return projectID
        }

        return AppText.projectFallback
    }

    private func projectSubtitle(for session: OCSession) -> String? {
        guard let directory = normalizedDirectory(for: session) else { return nil }
        return directory
    }

    private func normalizedDirectory(for session: OCSession) -> String? {
        let trimmedDirectory = session.directory?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmedDirectory, !trimmedDirectory.isEmpty else { return nil }
        return trimmedDirectory
    }
}

private struct SessionsSidebarHeader: View {
    let onCreate: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(AppText.sessions)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.appSecondary)

            Spacer()

            Button(action: onCreate) {
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.appPrimary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(AppText.newSession)
        }
        .padding(.leading, 22)
        .padding(.trailing, 14)
        .padding(.top, 10)
        .padding(.bottom, 2)
    }
}

private struct SessionsLoadErrorView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(AppText.sessionsLoadErrorTitle, systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button(AppText.tryAgain, action: retry)
                .primaryCTAStyle()
        }
    }
}

private struct NewSessionSheet: View {
    private struct FolderBrowserRequest: Identifiable {
        let id = UUID()
        let directory: String
    }

    enum WorkspaceLoadState {
        case idle
        case loading
        case loaded
        case error(String)
    }

    let newSessionModel: @MainActor () async -> OCV2ModelRef?
    let onCreated: (OCSession) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.connection) private var connection
    @Environment(\.savedConnections) private var savedConnections
    @Environment(\.sessionsService) private var sessionsService
    @Environment(\.workspaceService) private var workspaceService

    @State private var title = ""
    @State private var workspaceState: WorkspaceLoadState = .idle
    @State private var workspaceOptions: [WorkspaceSelectionOption] = []
    @State private var selectedWorkspaceID: WorkspaceSelectionOption.ID?
    @State private var defaultWorkspaceID: WorkspaceSelectionOption.ID?
    @State private var unavailablePreferredDirectory: String?
    @State private var createErrorMessage: String?
    @State private var isCreating = false
    @State private var folderBrowserRequest: FolderBrowserRequest?

    private var selectedWorkspace: WorkspaceSelectionOption? {
        workspaceOptions.first { $0.id == selectedWorkspaceID }
    }

    private var canCreate: Bool {
        selectedWorkspace?.canCreateSession == true && !isCreating && !isLoadingWorkspaces
    }

    private var isLoadingWorkspaces: Bool {
        if case .loading = workspaceState { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    titleSection
                    workspaceSection

                    if let createErrorMessage {
                        noticeRow(
                            icon: "exclamationmark.triangle.fill",
                            message: createErrorMessage,
                            tint: Color.appDanger
                        )
                    }

                    workspaceSourceNote
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 28)
            }
            .background(Color.appBackground)
            .navigationTitle(AppText.newSession)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .accessibilityLabel(AppText.dismiss)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await createSession() }
                    } label: {
                        if isCreating {
                            ProgressView()
                                .tint(Color.appAccent)
                        } else {
                            Image(systemName: "plus")
                                .font(.system(size: 16, weight: .semibold))
                        }
                    }
                    .accessibilityLabel(AppText.create)
                    .disabled(!canCreate)
                }
            }
            .task {
                await loadWorkspaceOptions()
            }
            .sheet(item: $folderBrowserRequest) { request in
                WorkspaceFolderBrowser(initialDirectory: request.directory, onSelect: selectBrowsedDirectory)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(Color.appBackground)
            }
        }
    }

    private var workspaceSourceNote: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.appSecondary)
                .padding(.top, 2)

            Text(AppText.newSessionWorkspaceSourceNote)
                .font(.system(size: 12, design: .rounded))
                .foregroundStyle(Color.appSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 2)
        .accessibilityElement(children: .combine)
    }

    private var titleSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(AppText.newSessionPlaceholder)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.appSecondary)
                .textCase(.uppercase)

            TextField(AppText.newSessionPlaceholder, text: $title)
                .font(.system(size: 17, design: .rounded))
                .foregroundStyle(Color.appPrimary)
                .submitLabel(.done)
                .textInputAutocapitalization(.sentences)
                .autocorrectionDisabled(false)
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
                .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.appSeparator, lineWidth: 1)
                }
        }
    }

    private var workspaceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(AppText.workspace)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.appSecondary)
                    .textCase(.uppercase)

                Spacer()

                if isLoadingWorkspaces {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color.appAccent)
                }
            }

            if let unavailablePreferredDirectory {
                noticeRow(
                    icon: "exclamationmark.triangle.fill",
                    message: "\(AppText.newSessionWorkspaceUnavailable) \(unavailablePreferredDirectory)",
                    tint: Color.appWarning
                )
            }

            switch workspaceState {
            case .idle, .loading:
                loadingRow
            case .loaded:
                workspaceOptionsList
            case .error(let message):
                VStack(alignment: .leading, spacing: 10) {
                    noticeRow(icon: "exclamationmark.triangle.fill", message: message, tint: Color.appDanger)

                    Button {
                        Task { await loadWorkspaceOptions() }
                    } label: {
                        Label(AppText.tryAgain, systemImage: "arrow.clockwise")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                    }
                    .buttonStyle(.bordered)
                    .tint(Color.appAccent)
                }
            }

            Button {
                folderBrowserRequest = FolderBrowserRequest(
                    directory: selectedWorkspace?.directory ?? connection.selectedProjectDirectory ?? "/"
                )
            } label: {
                Label(AppText.browseFolders, systemImage: "folder.badge.plus")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.appAccent)
            .disabled(isCreating || isLoadingWorkspaces)
            .accessibilityIdentifier("newSession.browseFolders")
        }
    }

    private var loadingRow: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
                .tint(Color.appAccent)
            Text("Loading workspaces...")
                .font(.system(size: 14, design: .rounded))
                .foregroundStyle(Color.appSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var workspaceOptionsList: some View {
        VStack(spacing: 0) {
            ForEach(Array(workspaceOptions.enumerated()), id: \.element.id) { index, option in
                workspaceOptionRow(option)

                if index < workspaceOptions.count - 1 {
                    Rectangle()
                        .fill(Color.appSeparator)
                        .frame(height: 1)
                        .padding(.leading, 52)
                }
            }
        }
        .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.appSeparator, lineWidth: 1)
        }
    }

    private func workspaceOptionRow(_ option: WorkspaceSelectionOption) -> some View {
        Button {
            guard option.canCreateSession else { return }
            selectedWorkspaceID = option.id
            createErrorMessage = nil
        } label: {
            HStack(spacing: 12) {
                Image(systemName: iconName(for: option))
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(iconTint(for: option))
                    .frame(width: 28, height: 28)
                    .background(iconTint(for: option).opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(option.title)
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                            .foregroundStyle(option.canCreateSession ? Color.appPrimary : Color.appSecondary)
                            .lineLimit(1)

                        badges(for: option)
                    }

                    if let subtitle = option.subtitle {
                        Text(subtitle)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Color.appSecondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 10)

                Image(systemName: selectedWorkspaceID == option.id ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(selectedWorkspaceID == option.id ? Color.appAccent : Color.appSecondary.opacity(0.45))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .opacity(option.canCreateSession ? 1 : 0.62)
        }
        .buttonStyle(.plain)
        .disabled(!option.canCreateSession)
    }

    @ViewBuilder
    private func badges(for option: WorkspaceSelectionOption) -> some View {
        if option.id == defaultWorkspaceID, option.canCreateSession {
            badge(AppText.workspaceSuggested, tint: Color.appAccent)
        }

        if option.isCurrent {
            badge(AppText.workspaceCurrent, tint: Color.appSuccess)
        } else if option.isRecent {
            badge(AppText.workspaceRecent, tint: Color.appSecondary)
        }

        if option.availability == .unavailable {
            badge(AppText.workspaceUnavailable, tint: Color.appWarning)
        }
    }

    private func badge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(tint.opacity(0.10), in: Capsule())
    }

    private func noticeRow(icon: String, message: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.top, 2)

            Text(message)
                .font(.system(size: 13, design: .rounded))
                .foregroundStyle(Color.appSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func iconName(for option: WorkspaceSelectionOption) -> String {
        switch option.availability {
        case .available:
            "folder"
        case .unavailable:
            "folder.badge.questionmark"
        case .serverDefault:
            "server.rack"
        }
    }

    private func iconTint(for option: WorkspaceSelectionOption) -> Color {
        switch option.availability {
        case .available:
            option.isCurrent ? Color.appSuccess : Color.appAccent
        case .unavailable:
            Color.appWarning
        case .serverDefault:
            Color.appSecondary
        }
    }

    private func selectBrowsedDirectory(_ directory: String) {
        let option = WorkspaceSelectionOption(
            id: "directory:\(directory)",
            directory: directory,
            projectID: nil,
            title: WorkspaceSelectionBuilder.displayName(for: directory),
            subtitle: directory,
            availability: .available,
            isCurrent: directory == connection.selectedProjectDirectory,
            isRecent: false
        )
        workspaceOptions.removeAll { $0.id == option.id }
        workspaceOptions.insert(option, at: 0)
        selectedWorkspaceID = option.id
        unavailablePreferredDirectory = nil
        createErrorMessage = nil
        workspaceState = .loaded
    }

    private func loadWorkspaceOptions() async {
        workspaceState = .loading
        createErrorMessage = nil

        let activeConnectionID = savedConnections.activeConnectionID
        let recentDirectories = activeConnectionID
            .map { savedConnections.recentProjectSelections(connectionID: $0) }
            ?? []
        let preferredDirectory = activeConnectionID
            .flatMap { savedConnections.savedProjectSelection(connectionID: $0) }
            ?? connection.selectedProjectDirectory

        do {
            let snapshot = try await workspaceService.loadWorkspaceSelection(
                verifying: recentDirectories + [preferredDirectory].compactMap { $0 }
            )

            let result = WorkspaceSelectionBuilder.makeOptions(
                snapshot: snapshot,
                recentDirectories: recentDirectories,
                preferredDirectory: preferredDirectory
            )

            workspaceOptions = result.options
            defaultWorkspaceID = result.defaultOptionID
            selectedWorkspaceID = result.defaultOptionID
            unavailablePreferredDirectory = result.unavailablePreferredDirectory
            workspaceState = .loaded
        } catch {
            workspaceOptions = []
            defaultWorkspaceID = nil
            selectedWorkspaceID = nil
            unavailablePreferredDirectory = nil
            workspaceState = .error(error.localizedDescription)
        }
    }

    private func createSession() async {
        guard let selectedWorkspace, selectedWorkspace.canCreateSession else { return }

        isCreating = true
        createErrorMessage = nil
        defer { isCreating = false }

        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            let session = try await sessionsService.createSession(
                title: trimmedTitle.isEmpty ? nil : trimmedTitle,
                workspaceDirectory: selectedWorkspace.directory,
                clearsWorkspaceContext: selectedWorkspace.clearsWorkspaceContext,
                model: await newSessionModel()
            )
            onCreated(session)
            dismiss()
        } catch {
            createErrorMessage = error.localizedDescription
        }
    }
}

// MARK: - Connected Host Capsule

private struct ConnectedHostCapsule: View {
    let host: String
    let isReconnecting: Bool
    var color: ServerColorTag?

    var body: some View {
        HStack(spacing: 6) {
            if let color {
                // A tag is never the only cue: the name is always shown beside it.
                RoundedRectangle(cornerRadius: 2).fill(color.swiftUIColor).frame(width: 4, height: 14)
            }
            Circle()
                .fill(isReconnecting ? Color.appWarning : Color.appSuccess)
                .frame(width: 7, height: 7)
            Text(host)
                .font(.subheadline.weight(.medium).monospaced())
                .foregroundStyle(Color.appPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(AppText.sessions), \(host)")
    }
}


/// The connected server in the header. With more than one saved server it is a menu to switch between them;
/// either way the active server's local name and colour can be edited.
private struct ServerSwitcherMenu: View {
    let host: String
    let isReconnecting: Bool

    @Environment(\.savedConnections) private var savedConnections
    @Environment(\.connection) private var connection
    @State private var serverToSwitchTo: SavedConnection?
    @State private var isEditing = ScreenshotFixtures.opensServerEditor

    private var active: SavedConnection? { savedConnections.activeConnection }

    var body: some View {
        Menu {
            ForEach(savedConnections.connections) { saved in
                Button {
                    if saved.id != active?.id { serverToSwitchTo = saved }
                } label: {
                    if saved.id == active?.id {
                        Label("\(saved.displayName) · \(saved.address)", systemImage: "checkmark")
                    } else {
                        Text("\(saved.displayName) · \(saved.address)")
                    }
                }
            }
            if active != nil {
                Divider()
                Button("Rename or Colour This Server", systemImage: "pencil") { isEditing = true }
            }
        } label: {
            ConnectedHostCapsule(host: host, isReconnecting: isReconnecting, color: active?.serverColor)
        }
        .confirmationDialog(
            "Switch to \(serverToSwitchTo?.displayName ?? "server")?",
            isPresented: Binding(get: { serverToSwitchTo != nil }, set: { if !$0 { serverToSwitchTo = nil } }),
            titleVisibility: .visible,
            presenting: serverToSwitchTo
        ) { saved in
            Button("Switch to \(saved.displayName)", role: .destructive) {
                savedConnections.prepareSwitch(to: saved.id)
                connection.disconnect()
            }
        } message: { saved in
            Text("Disconnects from the current server and connects to \(saved.address). Text you have not sent stays in its conversation on this server. If the new connection fails, the connection screen says so.")
        }
        .sheet(isPresented: $isEditing) {
            if let active {
                ServerAppearanceSheet(connection: active)
            }
        }
    }
}

/// Edits only the local alias and colour. The address, identity and credentials are shown read-only.
private struct ServerAppearanceSheet: View {
    let connection: SavedConnection

    @Environment(\.savedConnections) private var savedConnections
    @Environment(\.dismiss) private var dismiss
    @State private var alias: String
    @State private var color: ServerColorTag?

    init(connection: SavedConnection) {
        self.connection = connection
        _alias = State(initialValue: connection.alias ?? "")
        _color = State(initialValue: connection.serverColor)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField(connection.name?.nilIfBlank ?? connection.address, text: $alias)
                        .autocorrectionDisabled()
                }
                Section("Colour") {
                    HStack(spacing: 12) {
                        colorButton(nil)
                        ForEach(ServerColorTag.allCases) { colorButton($0) }
                    }
                }
                Section {
                    LabeledContent("Address", value: connection.address)
                    LabeledContent("User", value: connection.username)
                } footer: {
                    Text("The name and colour are kept on this device only. They do not change the address or sign-in.")
                }
            }
            .navigationTitle("Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(AppText.cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppText.done) {
                        savedConnections.setAppearance(connectionID: connection.id, alias: alias, colorTag: color)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func colorButton(_ tag: ServerColorTag?) -> some View {
        Button {
            color = tag
        } label: {
            ZStack {
                Circle().fill(tag?.swiftUIColor ?? Color.appSeparator).frame(width: 28, height: 28)
                if tag == nil {
                    Image(systemName: "slash.circle").font(.system(size: 14)).foregroundStyle(Color.appSecondary)
                }
                if color == tag {
                    Circle().stroke(Color.appPrimary, lineWidth: 2).frame(width: 36, height: 36)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tag?.label ?? "No colour")
        .accessibilityAddTraits(color == tag ? .isSelected : [])
    }
}

extension ServerColorTag {
    var swiftUIColor: Color {
        switch self {
        case .blue: .blue
        case .green: .green
        case .orange: .orange
        case .red: .red
        case .purple: .purple
        case .teal: .teal
        }
    }
}
