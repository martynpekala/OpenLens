import SwiftUI

private let reviewSessionScopeID = "__session__"

struct ReviewRootView: View {
    private struct SelectedScopeState {
        struct Totals {
            let additions: Int
            let deletions: Int

            static let zero = Totals(additions: 0, deletions: 0)
        }

        let changeSet: ReviewChangeSet?
        let files: [ReviewFileChange]
        let totals: Totals

        static let empty = SelectedScopeState(
            changeSet: nil,
            files: [],
            totals: .zero
        )

        var fileCountLabel: String {
            let count = files.count
            return count == 1 ? "1 file" : "\(count) files"
        }
    }

    enum ViewState: Equatable {
        case idle
        case loading
        case loaded
        case error(String)
    }

    /// Whether the review shows everything the session changed or one agent update.
    private enum ScopeMode: String, CaseIterable, Identifiable {
        case session = "Whole session"
        case update = "Single update"

        var id: Self { self }
    }

    @Bindable var chatClient: ChatClient

    @Environment(\.inboxService) private var inboxService
    @Environment(\.reviewService) private var reviewService
    @Environment(\.sessionsService) private var sessionsService
    @Environment(\.messagesService) private var messagesService
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.savedConnections) private var savedConnections
    @Environment(AppRouter.self) private var router

    @State private var viewState: ViewState = .idle
    @State private var reviewSnapshot: SessionReviewSnapshot?
    @State private var changeSetToRevert: ReviewChangeSet?
    @State private var selectedScopeID = reviewSessionScopeID
    /// The update last inspected, restored when switching back from the whole session.
    @State private var lastUpdateScopeID: String?
    @State private var selectedFile: ReviewFileChange?
    /// Wide layout: the file shown beside the list. Falls back to the first file when the scope changes.
    @State private var splitSelectedFileID: String?
    @State private var contentWidth: CGFloat = 0
    @State private var didRestoreFile = false
    @State private var askDraft: AskAboutChangesSheet.Draft?
    @State private var isCommentsPresented = false
    /// Wide layout: the left pane shows the conversation instead of the files. The file list stays mounted so its position survives.
    @State private var showsChatPreview = ScreenshotFixtures.showsReviewChatPreview
    @State private var isChatPreviewSheetPresented = false
    @State private var availableSessions: [OCSession] = []
    @State private var nextSessionsCursor: String?
    @State private var sessionsPagingState: ReviewSessionPickerList.PagingState = .idle
    @State private var selectedReviewSession: OCSession?
    @State private var isSessionPickerPresented = false
    @State private var inboxBadgeCount = 0
    @State private var isInboxPresented = false
    @State private var selectedScopeState = SelectedScopeState.empty

    var body: some View {
        Group {
            content
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
        .toolbarTitleDisplayMode(.inline)
        .task {
            router.reviewContinuity.bind(connectionID: savedConnections.activeConnectionID)
            await refreshInboxBadgeCount()
            if ScreenshotFixtures.opensInbox {
                isInboxPresented = true
            }
        }
        .task(id: chatClient.currentSession?.id) {
            await refreshAvailableSessions()
        }
        .task(id: selectedReviewSessionID) {
            await loadReview(resetScope: true)
        }
        .onChange(of: selectedScopeID) { _, newScopeID in
            if newScopeID != reviewSessionScopeID {
                lastUpdateScopeID = newScopeID
            }
            router.reviewContinuity.select(scopeID: newScopeID, lastUpdateScopeID: lastUpdateScopeID)
            refreshSelectedScopeState()
        }
        .onChange(of: selectedReviewSession) { _, session in
            router.reviewContinuity.select(session: session)
            if ScreenshotFixtures.isEnabled, askDraft == nil, let session,
               ProcessInfo.processInfo.arguments.contains("SCREENSHOT_REVIEW_ASK") {
                let selection = DiffLineSelection(filePath: "OpenLens/Views/Review/ReviewRootView.swift", lines: [
                    UnifiedDiffLine(id: "r1", kind: .removed, oldLineNumber: 314, newLineNumber: nil, text: "    Text(file.path)"),
                    UnifiedDiffLine(id: "a1", kind: .added, oldLineNumber: nil, newLineNumber: 314, text: "    FileChangeIdentityView(file: file)"),
                ])
                askDraft = AskAboutChangesSheet.Draft(session: session, text: selection.draftText + "Why was the path split?")
            }
        }
        .onChange(of: selectedReviewSession) { _, session in
            guard ScreenshotFixtures.isEnabled, let session,
                  ProcessInfo.processInfo.arguments.contains("SCREENSHOT_REVIEW_COMMENTS"),
                  router.reviewComments.comments(for: reviewCommentsKey(for: session)).isEmpty else { return }
            let key = reviewCommentsKey(for: session)
            let samples: [(String, String, String, String)] = [
                ("OpenLens/Views/Review/ReviewRootView.swift", "removed, old lines 314", "- Text(file.path)", "Why was the path split into two lines?"),
                ("OpenLens/Views/Components/FileDiffViews.swift", "added, new lines 320–322", "+ .lineLimit(1)", "Does this truncate long paths in the sidebar?"),
                ("OpenLens/Models/SourceControlModels.swift", "added, new lines 112–116", "+ var fileName: String", "Please add a test for paths without a folder."),
            ]
            for (index, sample) in samples.enumerated() {
                router.reviewComments.add(
                    .init(
                        id: UUID(),
                        filePath: sample.0,
                        location: sample.1,
                        body: "About `\(sample.0)` (\(sample.1)):\n```diff\n\(sample.2)\n```\n\n\(sample.3)",
                        fingerprint: index == 1 ? "old" : "screenshot"
                    ),
                    to: key
                )
            }
            isCommentsPresented = true
        }
        .onChange(of: selectedScopeState.files.map(\.id)) { _, ids in
            restoreFileIfNeeded(availableIDs: ids)
        }
        .onChange(of: selectedFile) { _, file in
            if let file {
                router.reviewContinuity.select(fileID: file.id, isViewing: true)
            } else {
                router.reviewContinuity.closeFile()
            }
        }
        .onChange(of: splitSelectedFileID) { _, id in
            router.reviewContinuity.select(fileID: id, isViewing: id != nil)
        }
        .refreshable {
            await refreshAvailableSessions()
            await loadReview(force: true)
            await refreshInboxBadgeCount()
        }
        .sheet(item: $selectedFile) { file in
            diffDetail(file, isEmbedded: false)
        }
        .sheet(item: $askDraft) { draft in
            AskAboutChangesSheet(
                draft: draft,
                currentChatSessionID: chatClient.currentSession?.id,
                onAddComment: draft.comment.map { target in
                    { text in
                        router.reviewComments.add(
                            .init(
                                id: UUID(),
                                filePath: target.filePath,
                                location: target.location,
                                body: text,
                                fingerprint: target.fingerprint
                            ),
                            to: ReviewCommentsStore.Key(
                                connectionID: savedConnections.activeConnectionID,
                                sessionID: draft.session.id
                            )
                        )
                        selectedFile = nil
                        askDraft = nil
                    }
                }
            ) { text in
                chatClient.stageDraft(text, forSessionID: draft.session.id)
                selectedFile = nil
                askDraft = nil
                router.selectChatSession(draft.session)
            }
        }
        .sheet(isPresented: $isCommentsPresented) {
            if let session = selectedReviewSession {
                ReviewCommentsSheet(
                    session: session,
                    key: reviewCommentsKey(for: session),
                    currentFingerprints: commentFingerprints,
                    send: { sessionID, text, messageID in
                        _ = try await messagesService.sendPromptAsync(
                            sessionID: sessionID,
                            text: text,
                            messageID: messageID
                        )
                    }
                )
            }
        }
        .sheet(isPresented: $isInboxPresented, onDismiss: {
            Task {
                await refreshInboxBadgeCount()
            }
        }) {
            NavigationStack {
                InboxRootView(chatClient: chatClient)
            }
        }
        .sheet(isPresented: $isChatPreviewSheetPresented) {
            if let session = selectedReviewSession {
                NavigationStack {
                    ReviewChatPreview(session: session) {
                        isChatPreviewSheetPresented = false
                        openChatPreviewSession(session)
                    }
                    .navigationTitle("Conversation")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(AppText.done) { isChatPreviewSheetPresented = false }
                        }
                    }
                }
                .presentationDetents([.medium, .large])
            }
        }
        .toolbar {
            sessionPickerToolbarItem
            chatPreviewToolbarItem
            commentsToolbarItem
            inboxToolbarItem
        }
        .confirmationDialog(
            "Revert changes",
            isPresented: Binding(
                get: { changeSetToRevert != nil },
                set: { if !$0 { changeSetToRevert = nil } }
            ),
            presenting: changeSetToRevert
        ) { changeSet in
            Button("Revert \"\(changeSet.title)\"", role: .destructive) {
                Task {
                    await revert(changeSet)
                }
            }
            Button(AppText.cancel, role: .cancel) {
                changeSetToRevert = nil
            }
        } message: { _ in
            Text("This will revert the selected change set from the selected review session.")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch viewState {
        case .idle where availableSessions.isEmpty && chatClient.currentSession == nil:
            ContentUnavailableView(
                "No Sessions",
                systemImage: "doc.text.magnifyingglass",
                description: Text("Start a chat or pick a session once one exists.")
            )
        case .idle, .loading where reviewSnapshot == nil:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .error(let message) where reviewSnapshot == nil:
            ContentUnavailableView {
                Label("Review Unavailable", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Retry") {
                    Task {
                        await refreshAvailableSessions()
                        await loadReview(force: true)
                    }
                }
            }
        default:
            if usesSplitLayout {
                splitReview
            } else {
                reviewForm
            }
        }
    }

    /// Wide enough for a file list beside a readable diff. When the sidebar leaves too little room, files open in a sheet.
    private var usesSplitLayout: Bool {
        horizontalSizeClass == .regular && contentWidth >= Self.minimumSplitWidth
    }

    static let minimumSplitWidth: CGFloat = 700

    /// The file shown in the detail pane, or `nil` when the scope has no files.
    private var splitSelectedFile: ReviewFileChange? {
        Self.resolveSplitSelection(files: selectedScopeState.files, selectedID: splitSelectedFileID)
    }

    static func resolveSplitSelection(files: [ReviewFileChange], selectedID: String?) -> ReviewFileChange? {
        files.first { $0.id == selectedID } ?? files.first
    }

    private func diffDetail(_ file: ReviewFileChange, isEmbedded: Bool) -> some View {
        let continuity = router.reviewContinuity
        return FileDiffDetailView(
            file: file,
            isEmbedded: isEmbedded,
            initialScrollOffset: continuity.offset(forFile: file.id),
            onScrollOffsetChange: { continuity.recordOffset($0, forFile: file.id) },
            onAskAboutSelection: selectedReviewSession == nil ? nil : { selection in
                guard let session = selectedReviewSession else { return }
                askDraft = AskAboutChangesSheet.Draft(
                    session: session,
                    text: selection.draftText,
                    comment: .init(
                        filePath: file.path,
                        location: selection.locationDescription,
                        fingerprint: file.contentFingerprint
                    )
                )
            }
        )
    }

    /// After a layout change the view is rebuilt: bring back the file the user was reading,
    /// in whichever presentation the new layout uses.
    private func restoreFileIfNeeded(availableIDs: [String]) {
        guard !didRestoreFile, !availableIDs.isEmpty else { return }
        didRestoreFile = true
        let continuity = router.reviewContinuity
        guard let id = continuity.fileID, availableIDs.contains(id) else { return }
        splitSelectedFileID = id
        if continuity.isViewingFile, !usesSplitLayout {
            selectedFile = selectedScopeState.files.first { $0.id == id }
        }
    }

    private var splitReview: some View {
        HStack(spacing: 0) {
            ZStack {
                reviewForm
                    .opacity(showsChatPreview ? 0 : 1)
                    .allowsHitTesting(!showsChatPreview)
                    .accessibilityHidden(showsChatPreview)
                if showsChatPreview, let session = selectedReviewSession {
                    ReviewChatPreview(session: session) { openChatPreviewSession(session) }
                        .background(Color.appBackground)
                }
            }
            .frame(width: 340)

            Divider()

            Group {
                if isReviewReloading {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let file = splitSelectedFile {
                    diffDetail(file, isEmbedded: true)
                        .id(file.id)
                } else {
                    ContentUnavailableView(
                        "No File Selected",
                        systemImage: "doc.text.magnifyingglass",
                        description: Text("Pick a changed file to see its diff.")
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var reviewForm: some View {
        Form {
            if !isReviewReloading {
                if let reviewSnapshot, selectedScopeID != reviewSessionScopeID {
                    updateSection(reviewSnapshot)
                }

                filesSection

                if let selectedChangeSet = selectedScopeState.changeSet {
                    revertSection(selectedChangeSet)
                }
            }
        }
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .safeAreaBar(edge: .top, spacing: 8) {
            if !isReviewReloading, let reviewSnapshot, !reviewSnapshot.changeSets.isEmpty {
                scopeBar(reviewSnapshot)
            }
        }
    }

    private var sessionPickerToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            if let reviewedSession = selectedReviewSession {
                ReviewSessionPickerCapsule(
                    title: reviewedSession.title.nilIfBlank ?? AppText.titleUntitled,
                    totals: toolbarChangeTotals,
                    isPresented: isSessionPickerPresented
                ) {
                    isSessionPickerPresented = true
                }
                .popover(isPresented: $isSessionPickerPresented, arrowEdge: .top) {
                    ReviewSessionPickerList(
                        sessions: sessionPickerSessions,
                        selectedSessionID: selectedReviewSessionID,
                        hasMore: nextSessionsCursor != nil,
                        pagingState: sessionsPagingState,
                        onSelect: { session in
                            selectedReviewSession = session
                            isSessionPickerPresented = false
                        },
                        onLoadMore: loadMoreSessions
                    )
                    .frame(width: 320, height: 420)
                    .presentationCompactAdaptation(.popover)
                }
            }
        }
        .sharedBackgroundVisibility(.hidden)
    }

    private var commentFingerprints: [String: String] {
        if ScreenshotFixtures.isEnabled, ProcessInfo.processInfo.arguments.contains("SCREENSHOT_REVIEW_COMMENTS") {
            return [
                "OpenLens/Views/Review/ReviewRootView.swift": "screenshot",
                "OpenLens/Views/Components/FileDiffViews.swift": "new",
                "OpenLens/Models/SourceControlModels.swift": "screenshot",
            ]
        }
        return Dictionary(
            (reviewSnapshot?.workingTree ?? []).map { ($0.path, $0.contentFingerprint) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private func reviewCommentsKey(for session: OCSession) -> ReviewCommentsStore.Key {
        ReviewCommentsStore.Key(connectionID: savedConnections.activeConnectionID, sessionID: session.id)
    }

    @ToolbarContentBuilder
    private var chatPreviewToolbarItem: some ToolbarContent {
        if selectedReviewSession != nil {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    if usesSplitLayout {
                        showsChatPreview.toggle()
                    } else {
                        isChatPreviewSheetPresented = true
                    }
                } label: {
                    Label(
                        usesSplitLayout && showsChatPreview ? "Show Files" : "Conversation",
                        systemImage: usesSplitLayout && showsChatPreview ? "doc.text" : "bubble.left.and.text.bubble.right"
                    )
                }
            }
        }
    }

    /// Opening the conversation in Chat is the only step that changes the active chat.
    private func openChatPreviewSession(_ session: OCSession) {
        showsChatPreview = false
        selectedFile = nil
        router.selectChatSession(session)
    }

    @ToolbarContentBuilder
    private var commentsToolbarItem: some ToolbarContent {
        if let session = selectedReviewSession {
            let count = router.reviewComments.comments(for: reviewCommentsKey(for: session)).count
            if count > 0 {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isCommentsPresented = true
                    } label: {
                        Label("Comments (\(count))", systemImage: "text.bubble")
                    }
                }
            }
        }
    }

    private var inboxToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                isInboxPresented = true
            } label: {
                Label("Inbox", systemImage: inboxBadgeCount > 0 ? "bell.badge" : "bell")
            }
            .accessibilityLabel(inboxAccessibilityLabel)
        }
//        .badge(inboxBadgeCount)
    }

    /// Segmented switch between the whole session and a single agent update.
    /// It is pinned under the navigation bar instead of living in the form, so
    /// it stays visible while scrolling and adds no gap above the first section.
    private func scopeBar(_ snapshot: SessionReviewSnapshot) -> some View {
        Picker("Review scope", selection: scopeModeBinding(for: snapshot)) {
            ForEach(ScopeMode.allCases) { mode in
                Text(mode.rawValue).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    /// Chooses which agent update to inspect. Only shown for "Single update".
    private func updateSection(_ snapshot: SessionReviewSnapshot) -> some View {
        Section {
            Picker("Update", selection: $selectedScopeID) {
                ForEach(snapshot.changeSets) { changeSet in
                    Label {
                        Text(changeSet.title)
                        Text(changeSet.id == snapshot.latestChangeSet?.id
                            ? "Latest · \(shortDate(changeSet.createdAt))"
                            : shortDate(changeSet.createdAt))
                    } icon: {
                        Image(systemName: changeSet.id == snapshot.latestChangeSet?.id ? "sparkles" : "clock.arrow.circlepath")
                    }
                    .tag(changeSet.id)
                }
            }
            .pickerStyle(.navigationLink)
        }
    }

    private func scopeModeBinding(for snapshot: SessionReviewSnapshot) -> Binding<ScopeMode> {
        Binding(
            get: { selectedScopeID == reviewSessionScopeID ? .session : .update },
            set: { mode in
                switch mode {
                case .session:
                    selectedScopeID = reviewSessionScopeID
                case .update:
                    let rememberedID = lastUpdateScopeID.flatMap { id in
                        snapshot.changeSets.contains(where: { $0.id == id }) ? id : nil
                    }
                    selectedScopeID = rememberedID ?? snapshot.latestChangeSet?.id ?? reviewSessionScopeID
                }
            }
        )
    }

    /// File count, plus how many agent updates the session spans so the
    /// single-update option is discoverable from the whole-session view.
    private var filesFooter: String {
        let fileCount = selectedScopeState.fileCountLabel
        guard let reviewSnapshot, !reviewSnapshot.changeSets.isEmpty else { return fileCount }

        if selectedScopeID == reviewSessionScopeID {
            let updateCount = reviewSnapshot.changeSets.count
            let updates = updateCount == 1 ? "1 agent update" : "\(updateCount) agent updates"
            return "\(fileCount) across \(updates)"
        }
        return "\(fileCount) in this update"
    }

    private var filesSection: some View {
        Section {
            if selectedScopeState.files.isEmpty {
                Text("No file changes available for this selection.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(selectedScopeState.files, id: \.id) { file in
                    let isSelected = usesSplitLayout && splitSelectedFile?.id == file.id
                    Button {
                        if usesSplitLayout {
                            splitSelectedFileID = file.id
                        } else {
                            selectedFile = file
                        }
                    } label: {
                        fileRow(file)
                    }
                    .tint(.primary)
                    .listRowBackground(isSelected ? Color.appTertiary : nil)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        } header: {
            Text(selectedScopeID == reviewSessionScopeID ? "Session changes" : "Update changes")
        } footer: {
            Text(filesFooter)
        }
    }

    private func fileRow(_ file: ReviewFileChange) -> some View {
        FileChangeIdentityView(file: file)
    }

    private func revertSection(_ changeSet: ReviewChangeSet) -> some View {
        Section {
            LabeledContent("Selected update") {
                Text(changeSet.title)
                    .lineLimit(2)
            }
            Button(role: .destructive) {
                changeSetToRevert = changeSet
            } label: {
                Label("Revert update", systemImage: "arrow.uturn.backward")
            }
        } header: {
            Text("Danger Zone")
        } footer: {
            Text("Undo only the changes introduced by this update. The session itself is kept, but the code changes from this update are removed after confirmation.")
        }
    }

    private var selectedReviewSessionID: String? {
        selectedReviewSession?.id
    }

    /// Change totals for the toolbar capsule. The capsule stays mounted while a
    /// snapshot is loading, showing zeros that count up once it arrives.
    private var toolbarChangeTotals: ReviewSessionPickerCapsule.ChangeTotals {
        guard reviewSnapshot != nil, !isReviewReloading else { return .zero }
        return ReviewSessionPickerCapsule.ChangeTotals(
            additions: selectedScopeState.totals.additions,
            deletions: selectedScopeState.totals.deletions
        )
    }

    /// Loaded pages, with the selected session pinned on top when it has not
    /// been paged in yet (for example an older active chat session).
    private var sessionPickerSessions: [OCSession] {
        guard let selectedReviewSession,
              !availableSessions.contains(where: { $0.id == selectedReviewSession.id }) else {
            return availableSessions
        }
        return [selectedReviewSession] + availableSessions
    }

    private var isReviewReloading: Bool {
        if case .loading = viewState {
            return reviewSnapshot != nil
        }
        return false
    }

    private var inboxAccessibilityLabel: String {
        if inboxBadgeCount == 0 {
            return "Open inbox"
        }

        let itemLabel = inboxBadgeCount == 1 ? "item" : "items"
        return "Open inbox, \(inboxBadgeCount) pending \(itemLabel)"
    }

    private func fileStatusLabel(_ status: String) -> String {
        switch status.uppercased() {
        case "A": "Added"
        case "D": "Deleted"
        case "R": "Renamed"
        default: "Modified"
        }
    }

    private func shortDate(_ date: Date?) -> String {
        guard let date else { return "No timestamp" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    /// Reloads the first page of sessions and keeps a valid selection.
    private func refreshAvailableSessions() async {
        do {
            let page = try await sessionsService.listSessionsPage()
            availableSessions = page.sessions
            nextSessionsCursor = page.nextCursor
            sessionsPagingState = .idle

            let activeSession = chatClient.currentSession.flatMap { session in
                session.parentID?.nilIfBlank == nil ? session : nil
            }

            if let selectedReviewSession,
               let refreshed = page.sessions.first(where: { $0.id == selectedReviewSession.id }) {
                self.selectedReviewSession = refreshed
            } else if let selectedReviewSession,
                      page.nextCursor != nil || selectedReviewSession.id == activeSession?.id {
                // The selection may live on a page that is not loaded yet.
                self.selectedReviewSession = selectedReviewSession
            } else {
                selectedReviewSession = restoredSession(in: page.sessions) ?? activeSession ?? page.sessions.first
            }
        } catch {
            if availableSessions.isEmpty {
                viewState = .error(error.localizedDescription)
            }
        }
    }

    private func loadMoreSessions() async {
        guard let cursor = nextSessionsCursor, sessionsPagingState != .loading else { return }

        sessionsPagingState = .loading
        do {
            let page = try await sessionsService.listSessionsPage(cursor: cursor)
            // Ignore a stale page if the list was refreshed meanwhile.
            guard nextSessionsCursor == cursor else { return }
            let knownIDs = Set(availableSessions.map(\.id))
            availableSessions += page.sessions.filter { !knownIDs.contains($0.id) }
            nextSessionsCursor = page.nextCursor
            sessionsPagingState = .idle
        } catch {
            guard nextSessionsCursor == cursor else { return }
            sessionsPagingState = .error(error.localizedDescription)
        }
    }

    private func loadReview(force: Bool = false, resetScope: Bool = false) async {
        guard let sessionID = selectedReviewSessionID else {
            reviewSnapshot = nil
            selectedScopeID = reviewSessionScopeID
            lastUpdateScopeID = nil
            selectedScopeState = .empty
            viewState = .idle
            return
        }

        if !force, reviewSnapshot?.sessionID == sessionID, case .loaded = viewState {
            return
        }

        viewState = .loading
        do {
            let snapshot = try await reviewService.loadReview(sessionID: sessionID)
            reviewSnapshot = snapshot
            syncSelectedScope(using: snapshot, resetScope: resetScope)
            refreshSelectedScopeState(using: snapshot)
            viewState = .loaded
        } catch {
            viewState = .error(error.localizedDescription)
        }
    }

    private func refreshInboxBadgeCount() async {
        do {
            let snapshot = try await inboxService.loadInbox()
            inboxBadgeCount = snapshot.pendingRequestCount
        } catch {
            inboxBadgeCount = 0
        }
    }

    private func restoredSession(in sessions: [OCSession]) -> OCSession? {
        guard let remembered = router.reviewContinuity.session else { return nil }
        return sessions.first { $0.id == remembered.id } ?? remembered
    }

    private func syncSelectedScope(using snapshot: SessionReviewSnapshot, resetScope: Bool) {
        let validScopeIDs = Set(snapshot.changeSets.map(\.id)).union([reviewSessionScopeID])

        if resetScope,
           let sessionID = selectedReviewSessionID,
           let restored = router.reviewContinuity.restorableScope(sessionID: sessionID, validScopeIDs: validScopeIDs) {
            lastUpdateScopeID = restored.lastUpdateScopeID
            selectedScopeID = restored.scopeID
            return
        }

        if resetScope {
            lastUpdateScopeID = nil
        }

        // Review the whole session by default; a single update is opt-in.
        if resetScope || !validScopeIDs.contains(selectedScopeID) {
            selectedScopeID = reviewSessionScopeID
        }
    }

    private func refreshSelectedScopeState() {
        guard let reviewSnapshot else {
            selectedScopeState = .empty
            return
        }

        refreshSelectedScopeState(using: reviewSnapshot)
    }

    private func refreshSelectedScopeState(using snapshot: SessionReviewSnapshot) {
        let changeSet = snapshot.changeSets.first(where: { $0.id == selectedScopeID })
        let files = changeSet?.files ?? snapshot.workingTree
        let totals = files.reduce(into: SelectedScopeState.Totals.zero) { totals, file in
            totals = SelectedScopeState.Totals(
                additions: totals.additions + file.additions,
                deletions: totals.deletions + file.deletions
            )
        }

        selectedScopeState = SelectedScopeState(
            changeSet: changeSet,
            files: files,
            totals: totals
        )
    }

    private func revert(_ changeSet: ReviewChangeSet) async {
        guard let sessionID = selectedReviewSessionID else { return }

        do {
            try await reviewService.revertChangeSet(sessionID: sessionID, messageID: changeSet.id)
            changeSetToRevert = nil
            guard await refreshAfterRevertAttempt(sessionID: sessionID) else {
                showRevertRefreshFailure()
                return
            }
        } catch {
            // A staged revert can fail after the server changed its preview.
            // Always replace the displayed review snapshot before reporting the
            // failure so the user can safely retry once the session is idle.
            guard await refreshAfterRevertAttempt(sessionID: sessionID) else {
                showRevertRefreshFailure()
                return
            }
        }
    }

    private func refreshAfterRevertAttempt(sessionID: String) async -> Bool {
        let refreshedChat = if chatClient.currentSession?.id == sessionID {
            await chatClient.refreshCurrentSessionFromServer()
        } else {
            true
        }
        await refreshAvailableSessions()
        await loadReview(force: true)
        return refreshedChat && viewState == .loaded
    }

    private func showRevertRefreshFailure() {
        // Do not continue showing a stale diff after an incomplete server
        // mutation. The explicit error state leaves pull-to-refresh available
        // for a safe recovery.
        reviewSnapshot = nil
        selectedScopeState = .empty
        viewState = .error("The revert state could not be refreshed. Pull to refresh and retry once the session is idle.")
    }
}
