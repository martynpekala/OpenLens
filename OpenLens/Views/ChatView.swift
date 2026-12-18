import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Main chat interface.
/// Keeps view-local UI state and delegates IO to shared services.
/// Side effects are driven by lifecycle hooks (.task, .onChange).
struct ChatView: View {
    fileprivate static let integerFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        formatter.usesGroupingSeparator = true
        return formatter
    }()

    @Bindable var chatClient: ChatClient
    let initialSession: OCSession?
    let isOpening: Bool

    @FocusState private var isInputFocused: Bool
    @GestureState private var isInputBarPressed = false

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.connection) private var connection
    @Environment(\.workspaceService) private var workspaceService
    @Environment(\.backgroundJobs) private var backgroundJobs
    @Environment(\.chatEasterEgg) private var chatEasterEgg
    @Environment(AppRouter.self) private var router: AppRouter?
    @AppStorage(FeatureFlags.debugFeaturesKey) private var debugFeaturesEnabled: Bool = FeatureFlags.debugFeaturesDefault
    @AppStorage(AppPreferenceKeys.chatTextScale) private var chatTextScale = ChatTextScale.defaultValue

    @State private var showModelPicker = false
    @State private var showContextStatus = false
    @State private var showSessionSummary = false
    @State private var showBackgroundJobs = false
    @State private var showTodoList = false
    @State private var availableSlashActions: [WorkspaceSlashActionItem] = []
    @State private var selectedSlashAction: WorkspaceSlashActionItem?
    @State private var attachedSkills: [WorkspaceSkillItem] = []
    @State private var isLoadingCommands = false
    @State private var commandLoadToken = UUID()
    @State private var availableSkills: [WorkspaceSkillItem] = []
    @State private var isLoadingSkills = false
    /// Set when the last catalog request failed, so `@` offers a retry rather
    /// than reading as "no skills".
    @State private var skillCatalogFailure: String?
    @State private var skillLoadToken = UUID()
    @State private var displayedResponseState: ChatResponseState = .idle
    @State private var isComposerExpanded = false
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var attachmentSource: ComposerAttachmentSource?
    @State private var previewedTextFile: PromptTextFileAttachment?
    @State private var isOnScreen = false

    private struct ResultViewingContext: Equatable {
        let sessionID: String?
        let idle: Double?
        let isSynchronized: Bool
        let isActive: Bool
        let isOnScreen: Bool
    }

    private var resultViewingContext: ResultViewingContext {
        .init(sessionID: chatClient.currentSession?.id, idle: chatClient.currentSession?.time.idle,
              isSynchronized: chatClient.isStreamSynchronized, isActive: scenePhase == .active,
              isOnScreen: isOnScreen)
    }

    @State private var sinceVisit: SinceLastVisitReport?
    @State private var sinceVisitSessionID: String?
    @State private var jumpToMessageID: String?

    private var visitEntries: [SinceLastVisitReport.Entry] {
        chatClient.messages.map { message in
            .init(
                id: message.id, isAssistant: message.role == .assistant, isStreaming: message.isStreaming,
                failedSteps: message.persistedToolSteps.filter(\.isError).count, createdAt: message.createdAt
            )
        }
    }

    /// Builds the report once per opened conversation, from the marker saved when it was last left.
    private func prepareSinceVisit() {
        guard let router, let sessionID = chatClient.currentSession?.id, sinceVisitSessionID != sessionID,
              !chatClient.messages.isEmpty, !chatClient.isLoading else { return }
        sinceVisitSessionID = sessionID
        let report = SinceLastVisitReport.make(
            entries: visitEntries, marker: router.visits.marker(for: sessionID),
            waitingForYou: chatClient.pendingPermission != nil || chatClient.pendingQuestion != nil || chatClient.pendingForm != nil,
            hasEarlierMessages: chatClient.hasEarlierMessages
        )
        // Nothing new after a known boundary: no repeat report. With no boundary, show the last activity.
        if case .unknown = report.boundary { sinceVisit = report } else { sinceVisit = report.isEmpty ? nil : report }
    }

    /// Records that everything loaded has been seen, so the same changes are not reported again.
    private func recordVisit() {
        guard let router, let sessionID = chatClient.currentSession?.id, sinceVisitSessionID == sessionID,
              let last = chatClient.messages.last(where: { !$0.isStreaming }) else { return }
        router.visits.markSeen(sessionID: sessionID, lastMessageID: last.id)
    }

    init(chatClient: ChatClient, initialSession: OCSession? = nil, isOpening: Bool = false) {
        self._chatClient = Bindable(wrappedValue: chatClient)
        self.initialSession = initialSession
        self.isOpening = isOpening
    }

    private static let undoSlashAction = WorkspaceSlashActionItem(
        kind: .command,
        token: "undo",
        title: "Undo last message",
        description: "Revert the latest user message and its later work.",
        prompt: "/undo"
    )

    /// Pushes the child onto the current tab's stack, so Back returns to the
    /// parent destination, which reloads its own session and draft.
    private var openChildSessionAction: OpenChildSessionAction? {
        guard let router, chatClient.currentSession != nil else { return nil }
        return OpenChildSessionAction { childSessionID in
            Task {
                guard let child = await chatClient.resolveChildSession(id: childSessionID) else { return }
                router.navigate(to: .chatSession(session: child))
            }
        }
    }

    var body: some View {
        chatContent
            .safeAreaInset(edge: .top, spacing: 0) {
                if let sinceVisit {
                    SinceLastVisitBanner(report: sinceVisit, onShow: { jumpToMessageID = sinceVisit.firstNewMessageID }, onDismiss: { self.sinceVisit = nil })
                }
            }
            .modifier(VisitTrackingModifier(
                messageCount: chatClient.messages.count, sessionID: chatClient.currentSession?.id, isLoading: chatClient.isLoading, scenePhase: scenePhase,
                prepare: prepareSinceVisit, record: recordVisit
            ))
    }

    private var chatBase: some View {
        VStack(spacing: 0) {
            ChatMessagesListView(
                jumpToMessageID: $jumpToMessageID,
                chatClient: chatClient
            )
            .environment(\.chatSkillIDs, availableSkills.map(\.id))
            .environment(\.chatSessionDirectory, chatClient.sessionDirectory)
            .environment(\.openChildSession, openChildSessionAction)
            .environment(\.chatTextScale, ChatTextScale.clamped(chatTextScale))

            if let error = chatClient.presentedError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(isRetroChat ? RetroChatStyle.danger : .orange)
                        .font(.system(size: 13))
                    Text(error.message)
                        .font(isRetroChat ? RetroChatStyle.smallFont : .system(size: 13))
                        .foregroundStyle(secondaryTextColor)
                    Spacer()
                    Button(error.canRetry ? AppText.tryAgain : AppText.dismiss) {
                        switch error {
                        case .location:
                            chatClient.synchronizeCurrentSessionFromServer()
                        case .viewing:
                            chatClient.retryViewingDisplayedResult()
                        case .operation:
                            chatClient.dismissError()
                        }
                    }
                    .font(isRetroChat ? RetroChatStyle.smallFont : .system(size: 13, weight: .medium))
                    .foregroundStyle(primaryTextColor)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
//                .background(isRetroChat ? RetroChatStyle.paperWarm : .clear)
                .overlay(alignment: .top) {
                    (isRetroChat ? RetroChatStyle.ink : Color.appSeparator)
                        .frame(height: isRetroChat ? 2 : 0.5)
                }
            }
        }
        .background {
            chatBackground
                .ignoresSafeArea()
        }
        .overlay(alignment: .top) {
            responseStatusOverlay
                .padding(.top, 8)
        }
        .safeAreaInset(edge: .bottom) {
            if chatClient.showsComposer {
                chatComposerInset
                    .background {
                        composerInsetBackground
                            .ignoresSafeArea(edges: .bottom)
                    }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ChatHeaderToolbar(
                projectName: chatClient.sessionLocationState == .ready
                    ? (headerSession?.workspaceDisplayName ?? connection.projectName)
                    : connection.projectName,
                branch: connection.branch,
                connectionState: connection.state,
                sessionTitle: headerSession?.title,
                showsRecordingControls: chatClient.isRecordingStream || (debugFeaturesEnabled && chatClient.supportsStreamRecording),
                isRecordingStream: chatClient.isRecordingStream,
                visualMode: visualMode,
                onToggleRecording: {
                    if chatClient.isRecordingStream {
                        chatClient.stopStreamRecording()
                    } else {
                        chatClient.startStreamRecording()
                    }
                }
            )
        }
        .onAppear {
            isOnScreen = true
            displayedResponseState = chatClient.responseState
            if ScreenshotFixtures.opensActiveContext || ScreenshotFixtures.opensContextStatus { showContextStatus = true }
        }
        .onDisappear {
            isOnScreen = false
            chatClient.stopViewingResults()
        }

        // Initial load: ensure session is loaded when view appears
        .task {
            // loadSession already owns recovery while the first page is on screen.
            guard !isOpening else { return }
            chatClient.setupSSEHandlers()
            if initialSession == nil {
                await chatClient.ensureSession()
            }
            await chatClient.recoverPendingPermission()
            await chatClient.recoverPendingQuestions()
            await chatClient.recoverPendingForms()
        }
        .task(id: catalogContextID) {
            clearSelectedSlashAction()
            attachedSkills = []
            attachmentSource = nil
            availableSlashActions = []
            availableSkills = []
            skillCatalogFailure = nil
            chatClient.updateSlashCatalog(commands: [], agents: [])
            chatClient.updateSkillCatalog([])
            guard chatClient.sessionLocationState == .ready else { return }
            await loadCommands(force: true)
            await loadSkills(force: true)
        }
    }

    private var chatContent: some View {
        chatBase
        // Watch completion/visibility inputs, not the viewed marker this
        // acknowledgement writes. The service merges confirmed markers into
        // its displayed snapshot; feeding them back here can hit SwiftUI's
        // per-frame mutation limit and suppress the next visible completion.
        .onChange(of: resultViewingContext, initial: true) { _, _ in
            chatClient.updateDisplayedResult(
                chatClient.isStreamSynchronized ? chatClient.currentSession : nil,
                isForeground: scenePhase == .active && isOnScreen
            )
        }

        // Foreground recovery: stream events may have been missed while iOS
        // suspended the app, so reconcile session and transcript before the
        // incremental stream is considered current again.
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                chatClient.setupSSEHandlers()
                chatClient.synchronizeCurrentSessionFromServer()
                Task {
                    await loadCommands(force: true)
                    await chatClient.recoverPendingPermission()
                    await chatClient.recoverPendingQuestions()
                    await chatClient.recoverPendingForms()
                    await loadSkills(force: true)
                }
            }
        }

        // MARK: - Sheets

        .sheet(isPresented: $chatClient.showActivityCard) {
            activityCardSheet
        }
        .sheet(isPresented: $showModelPicker) {
            modelPickerSheet
        }
        .sheet(isPresented: $showSessionSummary) {
            SessionSummarySheet(chatClient: chatClient)
        }
        .sheet(isPresented: $showBackgroundJobs) {
            if let sessionID = chatClient.currentSession?.id {
                BackgroundJobsSheet(sessionID: sessionID, openChildSession: openChildSessionAction)
            }
        }
        .task(id: chatClient.currentSession?.id) {
            guard connection.serverCapabilities?.protocolVersion == .v2,
                  let sessionID = chatClient.currentSession?.id else { return }
            await backgroundJobs.refresh(sessionID: sessionID)
        }
        .task(id: contextWindowRefreshKey) {
            await chatClient.refreshContextWindow()
        }
        .sheet(isPresented: $showContextStatus) {
            if chatClient.showsActiveContext || ScreenshotFixtures.showsActiveContextButton {
                SessionActiveContextView(chatClient: chatClient)
            } else if let contextUsage = chatClient.contextUsageSummary {
                ChatContextStatusSheet(summary: contextUsage, visualMode: visualMode)
                    .presentationDetents([.fraction(0.34), .medium])
                    .presentationDragIndicator(.visible)
            }
        }
        .sheet(isPresented: $chatClient.showQuestionSheet, onDismiss: {
            // Handle swipe-dismiss: reject the question and clear state.
            if chatClient.pendingQuestion != nil {
                chatClient.rejectQuestion()
            }
        }) {
            if let question = chatClient.pendingQuestion {
                QuestionView(
                    request: question,
                    onSubmit: { answers in
                        chatClient.respondToQuestion(answers: answers)
                    },
                    onDismiss: {
                        chatClient.rejectQuestion()
                    }
                )
                .presentationDetents([.medium, .large])
            }
        }
        .sheet(isPresented: $chatClient.showFormSheet, onDismiss: {
            if chatClient.pendingForm != nil {
                chatClient.cancelForm()
            }
        }) {
            if let form = chatClient.pendingForm {
                FormView(
                    form: form,
                    onSubmit: { answer in
                        chatClient.respondToForm(answer: answer)
                    },
                    onCancel: {
                        chatClient.cancelForm()
                    },
                    isSubmitting: chatClient.isResolvingForm,
                    submissionError: chatClient.formSubmissionError
                )
                .presentationDetents(ScreenshotFixtures.showsConditionalForm ? [.large] : [.medium, .large])
                .interactiveDismissDisabled(chatClient.isResolvingForm)
            }
        }
        .onChange(of: chatClient.inputText) { _, newValue in
            handleComposerTextChange(newValue)
        }
        .onChange(of: chatClient.responseState) { _, newState in
            updateDisplayedResponseState(newState)
        }
        .onChange(of: isInputFocused) { _, focused in
            setComposerExpanded(focused)
        }
        .onChange(of: chatClient.currentSession?.id) { _, _ in
            clearSelectedSlashAction()
        }
        .onChange(of: connection.selectedProjectDirectory) { _, _ in
            clearSelectedSlashAction()
        }
    }

    private var visualMode: ChatVisualMode {
        chatEasterEgg.visualMode
    }

    private var catalogContextID: String {
        "\(connection.projectContextRevision):\(chatClient.currentSession?.id ?? ""):\(chatClient.sessionLocationState == .ready)"
    }

    private var headerSession: OCSession? {
        guard let initialSession else {
            return chatClient.currentSession
        }

        return chatClient.currentSession?.id == initialSession.id
            ? chatClient.currentSession
            : initialSession
    }

    private var isRetroChat: Bool {
        visualMode.isRetro
    }

    @ViewBuilder
    private var chatBackground: some View {
        if isRetroChat {
            RetroChatScreenBackground()
        } else {
            Color.appBackground
        }
    }

    @ViewBuilder
    private var composerInsetBackground: some View {
        if isRetroChat {
            LinearGradient(
                gradient: Gradient(
                    colors: [
                        .clear,
                        RetroChatStyle.screenBottom.opacity(0.7)
                    ],
                ),
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            LinearGradient(
                gradient: Gradient(
                    colors: [
                        .clear,
                        Color.appBackground.opacity(0.7)
                    ]
                ),
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    private var primaryTextColor: Color {
        isRetroChat ? RetroChatStyle.ink : Color.appPrimary
    }

    private var secondaryTextColor: Color {
        isRetroChat ? RetroChatStyle.secondaryInk : Color.appSecondary
    }

    @ViewBuilder
    private var responseStatusOverlay: some View {
        if let label = responseStatusLabel(for: displayedResponseState) {
            ResponseStatusSiriIndicator(
                state: displayedResponseState,
                label: label,
                icon: responseStatusIcon(for: displayedResponseState),
                color: responseStatusColor(for: displayedResponseState),
                isRetroChat: isRetroChat
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .allowsHitTesting(false)
            .transition(
                .asymmetric(
                    insertion: .move(edge: .top)
                        .combined(with: .opacity)
                        .combined(with: .scale(scale: 0.92)),
                    removal: .opacity
                        .combined(with: .scale(scale: 0.86))
                )
            )
        }
    }

    private func updateDisplayedResponseState(_ state: ChatResponseState) {
        let animation: Animation = state == .idle
            ? .easeInOut(duration: 0.24)
            : .spring(response: 0.32, dampingFraction: 0.78)

        withAnimation(animation) {
            displayedResponseState = state
        }
    }

    private var todoChip: some View {
        Button {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                showTodoList.toggle()
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: todoChipIcon)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(todoChipColor)
                Text(todoChipLabel)
                    .font(isRetroChat ? RetroChatStyle.smallFont : .system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(secondaryTextColor)
                Image(systemName: showTodoList ? "chevron.down" : "chevron.up")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(secondaryTextColor.opacity(0.7))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .chatModeChipChrome(visualMode)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showTodoList, arrowEdge: .bottom) {
            todoExpandedList
        }
    }

    private var todoChipLabel: String {
        let completed = chatClient.todos.filter { $0.status == "completed" }.count
        let visible = chatClient.todos.count
        guard chatClient.hiddenTodoCount > 0 else {
            return "\(completed)/\(visible)"
        }
        return "\(completed)/\(visible) +\(chatClient.hiddenTodoCount)"
    }

    private var todoChipIcon: String {
        let allDone = chatClient.hiddenTodoCount == 0
            && !chatClient.todos.isEmpty
            && chatClient.todos.allSatisfy { $0.status == "completed" }
        if allDone { return "checkmark.circle.fill" }
        let hasInProgress = chatClient.todos.contains { $0.status == "in_progress" }
        return hasInProgress ? "circle.dashed" : "checklist"
    }

    private var todoChipColor: Color {
        let allDone = chatClient.hiddenTodoCount == 0
            && !chatClient.todos.isEmpty
            && chatClient.todos.allSatisfy { $0.status == "completed" }
        if allDone { return isRetroChat ? RetroChatStyle.blueAccent : .green }
        let hasInProgress = chatClient.todos.contains { $0.status == "in_progress" }
        if hasInProgress { return isRetroChat ? RetroChatStyle.magentaAccent : .orange }
        return secondaryTextColor
    }

    private var todoExpandedList: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(chatClient.todos) { todo in
                HStack(spacing: 6) {
                    Image(systemName: todoIcon(for: todo.status))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(todoColor(for: todo.status))
                    Text(todo.content)
                        .font(isRetroChat ? RetroChatStyle.smallFont : .system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(todo.status == "completed" || todo.status == "cancelled"
                            ? secondaryTextColor.opacity(0.6)
                            : primaryTextColor)
                        .strikethrough(todo.status == "cancelled")
                        .lineLimit(1)
                }
                .padding(.vertical, 4)
            }

            if chatClient.hiddenTodoCount > 0 {
                Text("Showing the first \(chatClient.todos.count) of \(chatClient.todos.count + chatClient.hiddenTodoCount) tasks")
                    .font(isRetroChat ? RetroChatStyle.smallFont : .system(size: 12, weight: .medium))
                    .foregroundStyle(secondaryTextColor)
                    .padding(.top, 4)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .presentationCompactAdaptation(.popover)
    }

    private func todoIcon(for status: String) -> String {
        switch status {
        case "completed": "checkmark.circle.fill"
        case "in_progress": "circle.dashed"
        case "cancelled": "xmark.circle"
        default: "circle"
        }
    }

    @ViewBuilder
    private var activityCardSheet: some View {
        if let activity = chatClient.currentActivity ?? chatClient.lastCompletedActivity {
            AgentActivityCard(activity: activity)
                .presentationDetents([.medium, .large])
        }
    }

    private var modelPickerSheet: some View {
        ModelPickerView(
            models: chatClient.availableModels,
            selectedProviderID: chatClient.selectedProviderID,
            selectedModelID: chatClient.selectedModelID,
            isLoading: chatClient.isLoadingProviders,
            defaultModelSelection: chatClient.defaultModelSelection,
            recentModelIDs: chatClient.recentModelIDs,
            quickModelAssignments: chatClient.quickModelAssignments,
            visualMode: visualMode,
            onSelect: { model in handleModelPickerSelection(model) },
            onToggleDefault: { model in handleModelPickerDefaultToggle(model) },
            onActivateQuickAction: { action in handleQuickActionActivation(action) },
            onAssignQuickModel: { action, model, variant in
                handleQuickModelAssignment(action, model: model, variant: variant)
            },
            onChangeQuickVariant: { action, variant in
                handleQuickVariantChange(action, variant: variant)
            },
            onClearQuickModel: { action in handleQuickModelClear(action) }
        )
        .presentationDetents([.medium])
    }

    private func handleModelPickerSelection(_ model: ChatClient.SelectableModel) {
        chatClient.selectModel(model)
        showModelPicker = false
    }

    private func handleModelPickerDefaultToggle(_ model: ChatClient.SelectableModel) {
        chatClient.toggleDefaultModel(model)
    }

    private func handleQuickActionActivation(_ action: ModelQuickAction) {
        if chatClient.selectQuickModelAction(action) {
            showModelPicker = false
        }
    }

    private func handleQuickModelAssignment(
        _ action: ModelQuickAction,
        model: ChatClient.SelectableModel,
        variant: String?
    ) {
        chatClient.assignQuickModel(model, variant: variant, for: action)
        showModelPicker = false
    }

    private func handleQuickVariantChange(_ action: ModelQuickAction, variant: String?) {
        chatClient.updateQuickModelVariant(for: action, variantID: variant)
        showModelPicker = false
    }

    private func handleQuickModelClear(_ action: ModelQuickAction) {
        chatClient.clearQuickModelAssignment(for: action)
    }

    private func todoColor(for status: String) -> Color {
        switch status {
        case "completed": isRetroChat ? RetroChatStyle.blueAccent : .green
        case "in_progress": isRetroChat ? RetroChatStyle.magentaAccent : .orange
        case "cancelled": secondaryTextColor
        default: secondaryTextColor.opacity(0.7)
        }
    }

    private var chatComposerInset: some View {
        VStack(spacing: 8) {
            if chatClient.currentSession != nil && chatClient.showsComposer {
                modelSelectionRow
            }
            inputBar
        }
        .padding(.horizontal, isComposerExpanded ? 0 : 16)
        .padding(.bottom, isComposerExpanded ? 12 : 0)
        .animation(.easeOut(duration: 0.4), value: isComposerExpanded)
    }

    // MARK: - Model Selector

    private enum ModelControlAlignment: AlignmentID {
        nonisolated static func defaultValue(in context: ViewDimensions) -> CGFloat {
            context[VerticalAlignment.center]
        }
    }

    private var modelSelectionRow: some View {
        // One line when the model, tasks and controls fit; otherwise the tasks chip
        // moves to its own line above the controls so nothing is cut off.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: VerticalAlignment(ModelControlAlignment.self), spacing: 8) {
                modelSelectorButton
                Spacer(minLength: 8)
                if !chatClient.todos.isEmpty {
                    todoChip
                }
                modelRowTrailingControls
            }
            HStack(alignment: VerticalAlignment(ModelControlAlignment.self), spacing: 8) {
                modelSelectorButton
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 8) {
                    if !chatClient.todos.isEmpty {
                        todoChip
                    }
                    modelRowTrailingControls
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }

    private var modelRowTrailingControls: some View {
        HStack(alignment: .center, spacing: 6) {
                if backgroundJobsCount > 0 {
                    backgroundJobsChip
                }
                if chatClient.supportsSessionSummary, !chatClient.messages.isEmpty {
                    sessionSummaryChip
                }
                if let contextUsage = chatClient.contextUsageSummary {
                    Button {
                        showContextStatus = true
                    } label: {
                        ChatContextUsageRing(summary: contextUsage)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .alignmentGuide(VerticalAlignment(ModelControlAlignment.self)) { $0[VerticalAlignment.center] }
                    .accessibilityIdentifier("context-usage")
                } else if chatClient.showsActiveContext || ScreenshotFixtures.showsActiveContextButton {
                    Button {
                        showContextStatus = true
                    } label: {
                        HStack(alignment: .center, spacing: 4) {
                            Image(systemName: "text.bubble")
                                .font(.system(size: 11, weight: .medium))
                            Text("Context")
                                .font(isRetroChat ? RetroChatStyle.smallFont : .system(size: 12, weight: .semibold, design: .rounded))
                                .lineLimit(1)
                        }
                        .foregroundStyle(secondaryTextColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .chatModeChipChrome(visualMode)
                    }
                    .buttonStyle(.plain)
                    .alignmentGuide(VerticalAlignment(ModelControlAlignment.self)) { $0[VerticalAlignment.center] }
                    .accessibilityLabel("Inspect active context")
                    .accessibilityIdentifier("inspect-active-context")
                }
                }
    }

    /// Changes when a step ends, the model changes or the sheet opens; not
    /// while text streams.
    private var contextWindowRefreshKey: String {
        let tokens = chatClient.messages.last(where: { $0.role == .assistant })?.tokens?.totalIncludingCache ?? 0
        return "\(chatClient.currentSession?.id ?? "")|\(chatClient.currentSession?.model.map { "\($0)" } ?? "")|\(tokens)|\(chatClient.isLoading)|\(showContextStatus)|\(chatClient.messages.count)"
    }

    private var backgroundJobsCount: Int {
        guard let sessionID = chatClient.currentSession?.id else { return 0 }
        return backgroundJobs.runningCount(for: sessionID)
    }

    private var backgroundJobsChip: some View {
        Button {
            showBackgroundJobs = true
        } label: {
            HStack(alignment: .center, spacing: 4) {
                Image(systemName: "gearshape.2")
                    .font(.system(size: 11, weight: .medium))
                    .symbolEffect(.rotate, options: .repeat(.continuous))
                Text(AppText.backgroundJobsRunning(backgroundJobsCount))
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
            }
            .foregroundStyle(secondaryTextColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .chatModeChipChrome(visualMode)
        }
        .buttonStyle(.plain)
        .alignmentGuide(VerticalAlignment(ModelControlAlignment.self)) { $0[VerticalAlignment.center] }
        .accessibilityLabel(AppText.backgroundJobsRunningLabel(backgroundJobsCount))
        .accessibilityIdentifier("background-jobs")
    }

    private var sessionSummaryChip: some View {
        Button {
            showSessionSummary = true
        } label: {
            HStack(alignment: .center, spacing: 4) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(secondaryTextColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .chatModeChipChrome(visualMode)
        }
        .buttonStyle(.plain)
        .alignmentGuide(VerticalAlignment(ModelControlAlignment.self)) { $0[VerticalAlignment.center] }
        .accessibilityLabel(AppText.sessionSummaryButton)
        .accessibilityIdentifier("session-summary")
    }

    private var modelSelectorButton: some View {
        Button {
            showModelPicker = true
        } label: {
            HStack(alignment: .center, spacing: 5) {
                Circle()
                    .fill(isRetroChat ? RetroChatStyle.magentaAccent : Color.appSecondary.opacity(0.3))
                    .frame(width: 6, height: 6)
                Text(chatClient.selectedModelDisplayName)
                    .font(isRetroChat ? RetroChatStyle.smallFont : .system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(secondaryTextColor)
                if chatClient.showsThinkingEffortPicker, chatClient.selectedVariant != nil {
                    Text(chatClient.selectedVariantDisplayName)
                        .font(isRetroChat ? RetroChatStyle.smallFont : .system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(secondaryTextColor.opacity(0.65))
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(secondaryTextColor.opacity(0.75))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .chatModeChipChrome(visualMode)
        }
        .alignmentGuide(VerticalAlignment(ModelControlAlignment.self)) { $0[VerticalAlignment.center] }
        .contextMenu {
            if chatClient.showsThinkingEffortPicker {
                reasoningMenuItems
            }
        }
    }

    /// Long-pressing the model chip changes reasoning, so effort needs no chip of its own.
    @ViewBuilder
    private var reasoningMenuItems: some View {
        Section(AppText.reasoning) {
            Button {
                chatClient.selectVariant(nil)
            } label: {
                if chatClient.selectedVariant == nil {
                    Label(AppText.thinkingDefault, systemImage: "checkmark")
                } else {
                    Text(AppText.thinkingDefault)
                }
            }

            ForEach(chatClient.availableReasoningVariants) { variant in
                Button {
                    chatClient.selectVariant(variant.id)
                } label: {
                    if chatClient.selectedVariant == variant.id {
                        Label(variant.displayName, systemImage: "checkmark")
                    } else {
                        Text(variant.displayName)
                    }
                }
            }
        }
    }

    // MARK: - Input Bar

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsCommandPicker {
                slashCommandPicker
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if showsSkillPicker {
                SkillMentionPicker(
                    skills: filteredSkills,
                    visualMode: visualMode,
                    onSelect: applySkillMention
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let skillCatalogFailure, showsSkillCatalogFailure {
                SkillCatalogFailureRow(
                    message: skillCatalogFailure,
                    isRetrying: isLoadingSkills,
                    visualMode: visualMode
                ) {
                    Task { await loadSkills(force: true) }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if !chatClient.composerAttachments.isEmpty || chatClient.isPreparingComposerImage {
                ComposerAttachmentStrip(
                    attachments: chatClient.composerAttachments,
                    isPreparing: chatClient.isPreparingComposerImage,
                    onRemove: chatClient.removeComposerAttachment(id:),
                    onPreview: { previewedTextFile = $0 }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            HStack(alignment: .center, spacing: 8) {
                HStack(alignment: .center, spacing: 8) {
                    if chatClient.canAttachFiles {
                        composerAttachMenu
                    }

                    ComposerTokenLayout(spacing: 6, minimumFieldWidth: 120, lineHeight: 32) {
                        if let selectedSlashAction {
                            selectedSlashActionChip(selectedSlashAction)
                        }

                        ForEach(attachedSkills) { skill in
                            attachedSkillChip(skill)
                                .transition(.scale(scale: 0.8).combined(with: .opacity))
                        }

                        TextField(composerPlaceholder, text: $chatClient.inputText, axis: .vertical)
                            .focused($isInputFocused)
                            .onSubmit {
                                performComposerAction()
                            }
                            .onTapGesture {
                                setComposerExpanded(true)
                            }
                            .lineLimit(1 ... 5)
                            .font(isRetroChat ? RetroChatStyle.bodyFont : .system(size: 16))
                            .foregroundStyle(primaryTextColor)
                            .disabled(chatClient.currentSession == nil)
                            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                    }

                    composerActionButton
                        .padding(4)
                }
                .padding(.leading, chatClient.canAttachFiles ? 6 : 16)
                .padding(.trailing, 4)
                .padding(.vertical, 4)
                .chatComposerFieldChrome(visualMode)
            }
        }
        .padding(.horizontal, 16)
    }

    private var composerAttachMenu: some View {
        Menu {
            Button(AppText.attachPhotos, systemImage: "photo.on.rectangle") {
                attachmentSource = .photos
            }
            Button(AppText.attachFromFiles, systemImage: "folder") {
                attachmentSource = .files
            }
            if chatClient.sessionDirectory != nil {
                Button(AppText.attachRepositoryFile, systemImage: "chevron.left.forwardslash.chevron.right") {
                    attachmentSource = .repository
                }
            }
        } label: {
            Image(systemName: "paperclip")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(secondaryTextColor)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .disabled(chatClient.isPreparingComposerImage)
        .accessibilityLabel(AppText.attachFiles)
        .photosPicker(
            isPresented: attachmentSourceBinding(.photos),
            selection: $pickedPhotos,
            maxSelectionCount: 4,
            matching: .images,
            preferredItemEncoding: .compatible
        )
        .fileImporter(
            isPresented: attachmentSourceBinding(.files),
            allowedContentTypes: [.text, .sourceCode, .json, .xml, .yaml, .data],
            allowsMultipleSelection: true
        ) { result in
            guard case let .success(urls) = result else { return }
            for url in urls {
                chatClient.attachComposerTextFile(at: url)
            }
        }
        .sheet(isPresented: attachmentSourceBinding(.repository)) {
            if let directory = chatClient.sessionDirectory {
                RepositoryFilePicker(directory: directory) { path, lines in
                    guard directory == chatClient.sessionDirectory else { return }
                    chatClient.attachComposerServerFile(relativePath: path, lines: lines)
                }
                .id(directory)
            }
        }
        .sheet(item: $previewedTextFile) { file in
            TextAttachmentPreview(file: file)
        }
        .onChange(of: pickedPhotos) { _, items in
            guard !items.isEmpty else { return }
            pickedPhotos = []
            Task {
                for item in items {
                    await chatClient.attachComposerImage(data: try? await item.loadTransferable(type: Data.self))
                }
            }
        }
    }

    private func attachmentSourceBinding(_ source: ComposerAttachmentSource) -> Binding<Bool> {
        Binding(
            get: { attachmentSource == source },
            set: { isPresented in
                if !isPresented, attachmentSource == source { attachmentSource = nil }
            }
        )
    }

    @ViewBuilder
    private var composerActionButton: some View {
        if chatClient.isLoading && hasComposerText {
            Menu {
                Button(AppText.queuePrompt) {
                    if commitComposerChips() {
                        chatClient.queuePrompt()
                    }
                }
                if chatClient.canSteerPrompt {
                    Button(AppText.steerPrompt) {
                        if commitComposerChips() {
                            chatClient.steerPrompt()
                        }
                    }
                }
            } label: {
                animatedComposerActionButtonLabel
            }
            .disabled(isComposerActionDisabled)
            .accessibilityLabel("Choose prompt delivery")
        } else {
            Button {
                performComposerAction()
            } label: {
                animatedComposerActionButtonLabel
            }
            .disabled(isComposerActionDisabled)
            .accessibilityLabel(composerActionAccessibilityLabel)
        }
    }

    private var animatedComposerActionButtonLabel: some View {
        composerActionButtonLabel
            .animation(.spring(duration: 0.25), value: chatClient.isLoading)
            .animation(.spring(duration: 0.25), value: chatClient.isQueueingPrompt)
    }

    private var composerPlaceholder: String {
        guard selectedSlashAction == nil else { return "Add arguments..." }
        guard attachedSkills.isEmpty else { return AppText.messagePlaceholderWithAttachedSkills }
        return availableSkills.isEmpty ? AppText.messagePlaceholder : AppText.messagePlaceholderWithSkills
    }

    private var selectedSlashActionTint: Color {
        isRetroChat ? RetroChatStyle.magentaAccent : .purple
    }

    private func selectedSlashActionChip(_ action: WorkspaceSlashActionItem) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol(for: action))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(selectedSlashActionTint)

            Text(action.prompt)
                .font(isRetroChat ? RetroChatStyle.smallFont : .system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(selectedSlashActionTint)
                .lineLimit(1)
                .minimumScaleFactor(0.82)

            Button {
                removeSelectedSlashAction()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(selectedSlashActionTint.opacity(0.75))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove slash command")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            selectedSlashActionTint.opacity(isRetroChat ? 0.18 : 0.12),
            in: Capsule()
        )
        .overlay {
            Capsule()
                .stroke(selectedSlashActionTint.opacity(isRetroChat ? 0.75 : 0.32), lineWidth: isRetroChat ? 1.5 : 1)
        }
        .frame(maxWidth: 180, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var attachedSkillTint: Color {
        isRetroChat ? RetroChatStyle.blueAccent : .blue
    }

    private func attachedSkillChip(_ skill: WorkspaceSkillItem) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "wand.and.sparkles")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(attachedSkillTint)

            Text(skill.id)
                .font(isRetroChat ? RetroChatStyle.smallFont : .system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(attachedSkillTint)
                .lineLimit(1)
                .truncationMode(.middle)

            Button {
                removeAttachedSkill(skill)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(attachedSkillTint.opacity(0.75))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove skill \(skill.id)")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            attachedSkillTint.opacity(isRetroChat ? 0.18 : 0.12),
            in: Capsule()
        )
        .overlay {
            Capsule()
                .stroke(attachedSkillTint.opacity(isRetroChat ? 0.75 : 0.32), lineWidth: isRetroChat ? 1.5 : 1)
        }
        .frame(maxWidth: 180, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Skill \(skill.id)")
    }

    @ViewBuilder
    private var composerActionButtonLabel: some View {
        if chatClient.isQueueingPrompt {
            ZStack {
                Circle()
                    .fill(isRetroChat ? RetroChatStyle.ink : Color.appUserAccent)

                ProgressView()
                    .controlSize(.small)
                    .tint(isRetroChat ? RetroChatStyle.paper : Color.appUserOnAccent)
            }
            .frame(width: 32, height: 32)
            .contentShape(Circle())
            .transition(.scale(scale: 0.7).combined(with: .opacity))
        } else if chatClient.isLoading && !hasComposerText {
            ZStack {
                Circle()
                    .fill(isRetroChat ? RetroChatStyle.danger : Color.red)

                if chatClient.isStoppingResponse {
                    ProgressView()
                        .controlSize(.small)
                        .tint(isRetroChat ? RetroChatStyle.paper : .white)
                } else {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isRetroChat ? RetroChatStyle.paper : .white)
                }
            }
            .frame(width: 32, height: 32)
            .contentShape(Circle())
            .transition(.scale(scale: 0.7).combined(with: .opacity))
        } else {
            Image(systemName: chatClient.isLoading ? "arrow.uturn.up.circle.fill" : "arrow.up.circle.fill")
                .font(.system(size: isRetroChat ? 28 : 30, weight: isRetroChat ? .bold : .regular))
                .symbolRenderingMode(.palette)
                .foregroundStyle(
                    isRetroChat ? RetroChatStyle.paper : Color.appUserOnAccent,
                    isRetroChat ? RetroChatStyle.ink : Color.appUserAccent
                )
                .frame(width: 32, height: 32)
                .contentShape(Circle())
                .transition(.scale(scale: 0.7).combined(with: .opacity))
        }
    }

    private var isComposerActionDisabled: Bool {
        if chatClient.isQueueingPrompt {
            return true
        }

        if hasComposerText {
            return chatClient.isLoading ? !canQueuePrompt : !canSend
        }

        return chatClient.isLoading ? chatClient.isStoppingResponse : true
    }

    private var composerActionAccessibilityLabel: String {
        if chatClient.isQueueingPrompt {
            return AppText.queuePromptSubmitting
        }

        if chatClient.isStoppingResponse {
            return AppText.responseStopping
        }

        if chatClient.isLoading {
            return hasComposerText ? AppText.queuePrompt : "Stop"
        }

        return "Send"
    }

    private func performComposerAction() {
        if chatClient.isLoading && hasComposerText {
            sendComposerInput()
        } else if chatClient.isLoading {
            collapseComposerFocus()
            chatClient.abort()
        } else {
            collapseComposerFocus()
            sendComposerInput()
        }
    }

    private func sendComposerInput() {
        guard commitComposerChips() else { return }
        sendCurrentComposerInput()
    }

    /// Folds the slash command and skill chips into the text the chat client
    /// sends, returning false when there is nothing to send. If the client
    /// leaves that text in place, the skill mentions turn back into chips.
    private func commitComposerChips() -> Bool {
        guard selectedSlashAction != nil || !attachedSkills.isEmpty else { return true }

        let composedText = composerSendText
        guard !composedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }

        chatClient.inputText = composedText
        selectedSlashAction = nil
        attachedSkills = []
        return true
    }

    private func sendCurrentComposerInput() {
        if chatClient.isLoading {
            chatClient.queuePrompt()
        } else {
            chatClient.send()
        }
    }

    private func composedSlashActionText(for action: WorkspaceSlashActionItem) -> String {
        let prompt = action.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let arguments = chatClient.inputText.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !arguments.isEmpty else { return prompt }
        guard !prompt.isEmpty else { return arguments }
        return "\(prompt) \(arguments)"
    }

    private func removeSelectedSlashAction() {
        clearSelectedSlashAction()
        isInputFocused = true
    }

    private func clearSelectedSlashAction() {
        selectedSlashAction = nil
    }

    private func attachSkills(_ skills: [WorkspaceSkillItem]) {
        let newSkills = skills.filter { skill in !attachedSkills.contains { $0.id == skill.id } }
        guard !newSkills.isEmpty else { return }
        withAnimation(.snappy(duration: 0.2)) {
            attachedSkills.append(contentsOf: newSkills)
        }
    }

    private func removeAttachedSkill(_ skill: WorkspaceSkillItem) {
        withAnimation(.snappy(duration: 0.2)) {
            attachedSkills.removeAll { $0.id == skill.id }
        }
        isInputFocused = true
    }

    private func collapseComposerFocus() {
        withAnimation(.easeOut(duration: 0.4)) {
            isComposerExpanded = false
            isInputFocused = false
        }
    }

    private func setComposerExpanded(_ isExpanded: Bool) {
        withAnimation(.easeOut(duration: 0.4)) {
            isComposerExpanded = isExpanded
        }
    }

    private func responseStatusLabel(for state: ChatResponseState) -> String? {
        switch state {
        case .idle:
            nil
        case .generating:
            AppText.responseGenerating
        case .stopping:
            AppText.responseStopping
        case .stopped:
            AppText.responseStopped
        case .failed:
            AppText.responseFailed
        }
    }

    private func responseStatusIcon(for state: ChatResponseState) -> String {
        switch state {
        case .idle:
            "circle"
        case .generating:
            "sparkles"
        case .stopping:
            "stopwatch"
        case .stopped:
            "stop.circle"
        case .failed:
            "exclamationmark.triangle"
        }
    }

    private func responseStatusColor(for state: ChatResponseState) -> Color {
        switch state {
        case .idle:
            secondaryTextColor
        case .generating:
            isRetroChat ? RetroChatStyle.blueAccent : Color.appAccent
        case .stopping:
            isRetroChat ? RetroChatStyle.danger : Color.orange
        case .stopped:
            secondaryTextColor
        case .failed:
            isRetroChat ? RetroChatStyle.danger : Color.red
        }
    }

    private var slashCommandPicker: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isLoadingCommands {
                HStack(spacing: 10) {
                    ProgressView()
                        .tint(isRetroChat ? RetroChatStyle.ink : Color.appAccent)

                    Text("Loading slash commands...")
                        .font(isRetroChat ? RetroChatStyle.bodyFont : .system(size: 14))
                        .foregroundStyle(secondaryTextColor)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
            } else if availableSlashActions.isEmpty {
                Text("No slash actions available for this server.")
                    .font(isRetroChat ? RetroChatStyle.bodyFont : .system(size: 14))
                    .foregroundStyle(secondaryTextColor)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 16)
            } else if filteredSlashActions.isEmpty {
                Text("No matching slash commands.")
                    .font(isRetroChat ? RetroChatStyle.bodyFont : .system(size: 14))
                    .foregroundStyle(secondaryTextColor)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 16)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(filteredSlashActions.enumerated()), id: \.element.id) { index, action in
                            Button {
                                applySlashAction(action)
                            } label: {
                                HStack(alignment: .top, spacing: 12) {
                                    Image(systemName: symbol(for: action))
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(primaryTextColor)
                                        .frame(width: 22)
                                        .padding(.top, 2)

                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 8) {
                                            Text(commandDisplayTitle(action.title))
                                                .font(isRetroChat ? RetroChatStyle.bodyFont : .system(size: 17, weight: .semibold, design: .rounded))
                                                .foregroundStyle(primaryTextColor)

                                            Text(action.kind == .command ? "Command" : "Agent")
                                                .font(isRetroChat ? RetroChatStyle.smallFont : .system(size: 11, weight: .semibold, design: .rounded))
                                                .foregroundStyle(secondaryTextColor)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3)
                                                .chatModeChipChrome(visualMode, usesGlassInStandardMode: false)
                                        }
                                        if !action.description.isEmpty {
                                            Text(action.description)
                                                .font(isRetroChat ? RetroChatStyle.smallFont : .system(size: 14))
                                                .foregroundStyle(secondaryTextColor)
                                                .lineLimit(2)
                                        }
                                    }

                                    Spacer(minLength: 12)

                                    Text(action.prompt)
                                        .font(.system(size: 15, weight: .medium, design: .monospaced))
                                        .foregroundStyle(secondaryTextColor.opacity(0.8))
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 14)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if index < filteredSlashActions.count - 1 {
                                Divider()
                                    .overlay(isRetroChat ? RetroChatStyle.ink.opacity(0.6) : Color.clear)
                                    .padding(.leading, 50)
                            }
                        }
                    }
                }
                .frame(maxHeight: 252)
            }
        }
        .chatPopoverChrome(visualMode)
    }

    private var canSend: Bool {
        hasComposerText &&
            !chatClient.isLoading &&
            !chatClient.isQueueingPrompt &&
            chatClient.currentSession != nil &&
            chatClient.pendingQuestion == nil &&
            chatClient.canCompose
    }

    private var canQueuePrompt: Bool {
        hasComposerText &&
            chatClient.isLoading &&
            !chatClient.isStoppingResponse &&
            !chatClient.isQueueingPrompt &&
            chatClient.currentSession != nil &&
            chatClient.pendingQuestion == nil &&
            chatClient.canCompose
    }

    private var hasComposerText: Bool {
        !composerSendText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var composerSendText: String {
        let text = selectedSlashAction.map(composedSlashActionText(for:)) ?? chatClient.inputText
        guard !attachedSkills.isEmpty else { return text }

        return SkillMention.composing(
            text.trimmingCharacters(in: .whitespacesAndNewlines),
            mentioning: attachedSkills.map(\.id)
        )
    }

    private var slashQuery: String? {
        guard selectedSlashAction == nil else { return nil }
        let text = chatClient.inputText
        guard text.hasPrefix("/") else { return nil }

        let raw = String(text.dropFirst())
        if raw.contains(where: { $0.isWhitespace || $0.isNewline }) {
            return nil
        }

        return raw
    }

    private var filteredSlashActions: [WorkspaceSlashActionItem] {
        guard let slashQuery else { return [] }
        let query = slashQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return availableSlashActions }

        return availableSlashActions.filter { action in
            action.token.localizedCaseInsensitiveContains(query) ||
                action.title.localizedCaseInsensitiveContains(query) ||
                action.description.localizedCaseInsensitiveContains(query)
        }
    }

    private var showsCommandPicker: Bool {
        selectedSlashAction == nil && slashQuery != nil && chatClient.currentSession != nil
    }

    private var skillMentionQuery: String? {
        SkillMention.activeQuery(in: chatClient.inputText)
    }

    private var filteredSkills: [WorkspaceSkillItem] {
        guard let skillMentionQuery else { return [] }
        let unattachedSkills = availableSkills.filter { skill in
            !attachedSkills.contains { $0.id == skill.id }
        }
        guard !skillMentionQuery.isEmpty else { return unattachedSkills }

        return unattachedSkills.filter { skill in
            skill.id.localizedCaseInsensitiveContains(skillMentionQuery) ||
                skill.name.localizedCaseInsensitiveContains(skillMentionQuery)
        }
    }

    /// Hidden when nothing matches, so an `@` that is not a skill reads as
    /// plain text instead of an empty picker.
    private var showsSkillPicker: Bool {
        chatClient.currentSession != nil && !filteredSkills.isEmpty
    }

    private var showsSkillCatalogFailure: Bool {
        chatClient.currentSession != nil && skillMentionQuery != nil && skillCatalogFailure != nil
    }

    @MainActor
    private func loadCommands(force: Bool = false) async {
        guard force || availableSlashActions.isEmpty else { return }
        guard chatClient.sessionLocationState == .ready, force || !isLoadingCommands else { return }
        let context = catalogContextID
        let token = UUID()
        commandLoadToken = token

        isLoadingCommands = true
        defer { if commandLoadToken == token { isLoadingCommands = false } }
        let workspaceSlashActions = await workspaceService.loadSlashActions()
        guard !Task.isCancelled, context == catalogContextID, commandLoadToken == token else { return }
        let slashActions = ([Self.undoSlashAction] + workspaceSlashActions).removingDuplicateTokens()
        availableSlashActions = slashActions
        chatClient.updateSlashCatalog(
            commands: slashActions.filter { $0.kind == .command }.map(\.token),
            agents: slashActions.filter { $0.kind == .agent }.map(\.token)
        )
    }

    /// Only v2 servers list skills here; older ones include them among the
    /// slash commands, so the list stays empty and `@` is plain text.
    @MainActor
    private func loadSkills(force: Bool = false) async {
        guard chatClient.sessionLocationState == .ready, force || !isLoadingSkills else { return }
        let context = catalogContextID
        let token = UUID()
        skillLoadToken = token

        isLoadingSkills = true
        defer { if skillLoadToken == token { isLoadingSkills = false } }
        let result = await workspaceService.loadSkillCatalog()
        guard !Task.isCancelled, context == catalogContextID, skillLoadToken == token else { return }
        switch result {
        case let .loaded(skills):
            availableSkills = skills
            skillCatalogFailure = nil
            chatClient.updateSkillCatalog(skills.map(\.id))
        case .unsupported:
            availableSkills = []
            skillCatalogFailure = nil
            chatClient.updateSkillCatalog([])
        case let .failed(message):
            // Keep any catalog already loaded for this context; the draft and
            // attached skills are untouched so a retry loses nothing.
            skillCatalogFailure = message
        }
    }

    private func applySkillMention(_ skill: WorkspaceSkillItem) {
        attachSkills([skill])
        chatClient.inputText = SkillMention.removingActiveQuery(from: chatClient.inputText)
        isInputFocused = true
    }

    private func applySlashAction(_ action: WorkspaceSlashActionItem) {
        selectedSlashAction = action
        chatClient.inputText = ""
        isInputFocused = true
    }

    private func handleComposerTextChange(_ newValue: String) {
        if shouldClearSelectedSlashAction(forComposerText: newValue) {
            clearSelectedSlashAction()
        }

        if SkillMention.activeQuery(in: newValue) == "", availableSkills.isEmpty, !isLoadingSkills {
            Task {
                await loadSkills()
            }
        }

        convertFinishedSkillMentionsToChips(in: newValue)

        guard selectedSlashAction == nil,
              newValue.hasPrefix("/"),
              !newValue.dropFirst().contains(where: { $0.isWhitespace || $0.isNewline }),
              availableSlashActions.isEmpty,
              !isLoadingCommands
        else {
            return
        }

        Task {
            await loadCommands(force: true)
        }
    }

    /// Covers mentions typed out in full or put back by the chat client, such
    /// as a prompt restored after a failed queue.
    private func convertFinishedSkillMentionsToChips(in text: String) {
        let extracted = SkillMention.extractingCompletedMentions(from: text, skillIDs: availableSkills.map(\.id))
        guard !extracted.skillIDs.isEmpty else { return }

        attachSkills(extracted.skillIDs.compactMap { id in availableSkills.first { $0.id == id } })
        chatClient.inputText = extracted.text
    }

    private func shouldClearSelectedSlashAction(forComposerText newValue: String) -> Bool {
        selectedSlashAction != nil &&
            !isInputFocused &&
            !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func commandDisplayTitle(_ title: String) -> String {
        title.replacingOccurrences(of: "/", with: "").replacingOccurrences(of: "-", with: " ").capitalized
    }

    private func symbol(for action: WorkspaceSlashActionItem) -> String {
        if action.kind == .agent {
            return "person.crop.circle.badge.sparkles"
        }

        switch action.token.lowercased() {
        case "undo":
            return "arrow.uturn.backward"
        case let id where id.contains("review"):
            return "ladybug"
        case let id where id.contains("status"):
            return "gauge.with.dots.needle.50percent"
        case let id where id.contains("share"):
            return "square.and.arrow.up"
        case let id where id.contains("model"):
            return "sparkles.rectangle.stack"
        default:
            return "command"
        }
    }
}

struct PermissionRequestSheet: View {
    static let defaultPresentationDetent: PresentationDetent = .fraction(0.5)

    let permission: OCPermissionRequest
    @Binding var selectedDetent: PresentationDetent
    private let initiallyConfirmsAllowAll: Bool
    private let supportsRejectionMessage: Bool
    let onRespond: (OCPermissionReply, String?) async -> Bool

    @State private var pendingReply: OCPermissionReply?
    @State private var confirmsAllowAll: Bool
    @State private var explainsRejection = false
    @State private var rejectionMessage = ""
    @FocusState private var rejectionMessageFocused: Bool

    init(
        permission: OCPermissionRequest,
        selectedDetent: Binding<PresentationDetent>,
        initiallyConfirmsAllowAll: Bool = false,
        supportsRejectionMessage: Bool = false,
        onRespond: @escaping (OCPermissionReply, String?) async -> Bool
    ) {
        let safePermission = Self.safeDisplayPermission(permission)
        let canOfferAllowAll = !safePermission.displayScopeWasTruncated

        self.permission = safePermission
        self._selectedDetent = selectedDetent
        self.initiallyConfirmsAllowAll = initiallyConfirmsAllowAll && canOfferAllowAll
        self.supportsRejectionMessage = supportsRejectionMessage
        self.onRespond = onRespond
        self._confirmsAllowAll = State(initialValue: initiallyConfirmsAllowAll && canOfferAllowAll)
    }

    static func presentationDetents(for permission: OCPermissionRequest) -> Set<PresentationDetent> {
        let safePermission = safeDisplayPermission(permission)
        var detents: Set<PresentationDetent> = [
            defaultPresentationDetent,
            .medium,
            .large
        ]

        if !safePermission.displayScopeWasTruncated {
            detents.insert(.height(allowAllPresentationHeight(for: safePermission)))
        }

        return detents
    }

    static func offersAlwaysApproval(for permission: OCPermissionRequest) -> Bool {
        !safeDisplayPermission(permission).displayScopeWasTruncated
    }

    private static func safeDisplayPermission(_ permission: OCPermissionRequest) -> OCPermissionRequest {
        PermissionRequestDisplaySafety.sanitize(permission)
            ?? OCPermissionRequest(
                id: "invalid-permission",
                displayScopeWasTruncated: true
            )
    }

    private static func allowAllPresentationHeight(for permission: OCPermissionRequest) -> CGFloat {
        let visiblePatternCount = min(allowAllPatterns(for: permission).count, 4)
        let usesWildcardScope = allowAllPatterns(for: permission).contains("*")
        let patternListHeight: CGFloat = visiblePatternCount == 0
            ? 0
            : CGFloat(visiblePatternCount) * 41 + 24

        let baseHeight: CGFloat = usesWildcardScope ? 492 : 360
        return min(max(baseHeight + patternListHeight, usesWildcardScope ? 540 : 430), 620)
    }

    private static func allowAllDetent(for permission: OCPermissionRequest) -> PresentationDetent {
        .height(allowAllPresentationHeight(for: permission))
    }

    private static func allowAllPatterns(for permission: OCPermissionRequest) -> [String] {
        let candidates = [
            permission.save,
            permission.always,
            permission.resources,
            permission.patterns
        ]

        return candidates
            .first(where: { !$0.cleanedForDisplay.isEmpty })?
            .cleanedForDisplay ?? []
    }

    private var isResponding: Bool {
        pendingReply != nil
    }

    private var title: String {
        permission.title?.nilIfBlank ?? AppText.permissionRequired
    }

    private var detail: String {
        permission.description?.nilIfBlank ?? AppText.permissionFallback
    }

    private var toolName: String? {
        guard let tool = permission.toolDisplayName?.nilIfBlank, tool != title else { return nil }
        return tool
    }

    private var resourceSummary: String? {
        compactList(permission.resources, fallback: permission.patterns)
    }

    private var allowAllPatterns: [String] {
        Self.allowAllPatterns(for: permission)
    }

    private var hasWildcardAllowAllScope: Bool {
        allowAllPatterns.contains("*")
    }

    private var canOfferAllowAll: Bool {
        !permission.displayScopeWasTruncated
    }

    private var rawAllowAllPermissionKind: String? {
        toolName ?? permission.permission?.nilIfBlank ?? permission.action?.nilIfBlank
    }

    private var allowAllPermissionKind: String? {
        rawAllowAllPermissionKind.map { rawKind in
            let keepsOriginalCasing = rawKind.contains(" ") || rawKind.rangeOfCharacter(from: .uppercaseLetters) != nil
            return keepsOriginalCasing ? rawKind : rawKind.capitalized
        }
    }

    private var allowAllScopeTitle: String {
        if hasWildcardAllowAllScope {
            if let allowAllPermissionKind {
                return "Every future \(allowAllPermissionKind) permission prompt"
            }
            return "Every future permission prompt of this type"
        }

        if allowAllPatterns.isEmpty {
            return "Future matching permission requests"
        }

        return "Only requests matching these rules"
    }

    private var allowAllScopeDetail: String {
        if hasWildcardAllowAllScope {
            if let allowAllPermissionKind {
                return "OpenCode sent a wildcard rule. Future \(allowAllPermissionKind) permission prompts can be approved automatically until OpenCode is restarted."
            }
            return "OpenCode sent a wildcard rule. Future prompts of this type can be approved automatically until OpenCode is restarted."
        }

        return "OpenLens will auto-approve future permission prompts only when they match this scope, until OpenCode is restarted."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if confirmsAllowAll && canOfferAllowAll {
                allowAllConfirmation
            } else if explainsRejection && supportsRejectionMessage {
                rejectionExplanation
            } else {
                permissionRequest
            }
        }
        .padding()
        .animation(.snappy(duration: 0.2), value: confirmsAllowAll)
        .animation(.snappy(duration: 0.2), value: explainsRejection)
        .background(Color.appBackground)
        .onAppear {
            if initiallyConfirmsAllowAll && canOfferAllowAll {
                selectedDetent = Self.allowAllDetent(for: permission)
            }
        }
    }

    private var permissionRequest: some View {
        VStack(alignment: .leading, spacing: 18) {
            header

            if detail != title {
                Text(detail)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.appSecondary)
                    .lineLimit(4)
            }

            metadata
            Spacer()
            actions
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            SurfaceIconTile(
                icon: "lock.shield",
                fill: Color.appWarning.opacity(0.14),
                foreground: Color.appWarning
            )

            VStack(alignment: .leading, spacing: 4) {
                Text("Permission")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.appWarning)
                    .textCase(.uppercase)

                Text(title)
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.appPrimary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var allowAllConfirmation: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 12) {
                SurfaceIconTile(
                    icon: "checkmark.shield",
                    fill: Color.appWarning.opacity(0.14),
                    foreground: Color.appWarning
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text("Always Allow")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.appWarning)
                        .textCase(.uppercase)

                    Text(AppText.allowAll)
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.appPrimary)
                }
            }

            Text(allowAllExplanation)
                .font(.system(size: 14))
                .foregroundStyle(Color.appSecondary)
                .fixedSize(horizontal: false, vertical: true)

            allowAllScopeCard

            HStack(spacing: 10) {
                permissionControlButton(
                    title: AppText.cancel,
                    systemImage: "chevron.left",
                    fill: Color.appTertiary,
                    foreground: Color.appPrimary
                ) {
                    withAnimation(.snappy(duration: 0.2)) {
                        confirmsAllowAll = false
                        selectedDetent = Self.defaultPresentationDetent
                    }
                }

                permissionReplyButton(
                    title: AppText.allowAll,
                    systemImage: "checkmark.shield",
                    fill: Color.appWarning,
                    foreground: Color.appBackground,
                    reply: .always
                )
            }
        }
    }

    private var rejectionExplanation: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 12) {
                SurfaceIconTile(
                    icon: "text.bubble",
                    fill: Color.appTertiary,
                    foreground: Color.appPrimary
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text(AppText.deny)
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.appSecondary)
                        .textCase(.uppercase)

                    Text(title)
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.appPrimary)
                        .lineLimit(2)
                }
            }

            Text(AppText.denialReasonDetail)
                .font(.system(size: 14))
                .foregroundStyle(Color.appSecondary)
                .fixedSize(horizontal: false, vertical: true)

            TextField(AppText.denialReasonPlaceholder, text: $rejectionMessage, axis: .vertical)
                .font(.system(size: 15))
                .lineLimit(3...6)
                .focused($rejectionMessageFocused)
                .padding(12)
                .background(Color.appTertiary.opacity(0.72), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .disabled(isResponding)

            Spacer(minLength: 0)

            HStack(spacing: 10) {
                permissionControlButton(
                    title: AppText.cancel,
                    systemImage: "chevron.left",
                    fill: Color.appTertiary,
                    foreground: Color.appPrimary
                ) {
                    withAnimation(.snappy(duration: 0.2)) {
                        explainsRejection = false
                        selectedDetent = Self.defaultPresentationDetent
                    }
                }

                // The typed reason stays in state, so a failed send can be retried as-is.
                permissionReplyButton(
                    title: AppText.sendDenial,
                    systemImage: "xmark",
                    fill: Color.appPrimary,
                    foreground: Color.appBackground,
                    reply: .reject,
                    message: rejectionMessage
                )
            }
        }
        .onAppear { rejectionMessageFocused = true }
    }

    private var allowAllExplanation: String {
        if hasWildcardAllowAllScope {
            return "Use this only if you trust this agent to continue with this kind of action without asking again."
        }
        return "This keeps the current run moving without approving unrelated future actions."
    }

    private var allowAllScopeCard: some View {
        VStack(spacing: 0) {
            allowAllScopeRow(
                icon: hasWildcardAllowAllScope ? "exclamationmark.triangle" : "scope",
                title: allowAllScopeTitle,
                detail: allowAllScopeDetail,
                emphasis: hasWildcardAllowAllScope
            )

            if hasWildcardAllowAllScope {
                SurfaceDivider(leadingPadding: 28)
                allowAllScopeRow(
                    icon: "asterisk",
                    title: "Wildcard rule from OpenCode",
                    detail: "The raw rule is *, meaning all future prompts of this same type.",
                    emphasis: false
                )
            } else {
                ForEach(Array(allowAllPatterns.prefix(4).enumerated()), id: \.offset) { index, pattern in
                    SurfaceDivider(leadingPadding: 28)
                    allowAllScopeRow(
                        icon: "scope",
                        title: pattern,
                        detail: nil,
                        emphasis: false
                    )

                    if index == 3, allowAllPatterns.count > 4 {
                        SurfaceDivider(leadingPadding: 28)
                        allowAllScopeRow(
                            icon: "ellipsis",
                            title: "\(allowAllPatterns.count - 4) more matching rules",
                            detail: nil,
                            emphasis: false
                        )
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .background(Color.appTertiary.opacity(0.72), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func allowAllScopeRow(icon: String, title: String, detail: String?, emphasis: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(emphasis ? Color.appWarning : Color.appSecondary)
                .frame(width: 18)
                .padding(.top, detail == nil ? 0 : 2)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.appPrimary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.appSecondary)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var metadata: some View {
        let rows = metadataRows

        if !rows.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    HStack(spacing: 10) {
                        Image(systemName: row.icon)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.appSecondary)
                            .frame(width: 18)

                        Text(row.value)
                            .font(.system(size: 13, weight: .medium, design: .rounded))
                            .foregroundStyle(Color.appPrimary)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 10)

                    if index < rows.count - 1 {
                        SurfaceDivider(leadingPadding: 28)
                    }
                }
            }
            .padding(.horizontal, 12)
            .background(Color.appTertiary.opacity(0.72), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private var metadataRows: [(icon: String, value: String)] {
        var rows: [(icon: String, value: String)] = []

        if let toolName {
            rows.append((icon: "wrench.and.screwdriver", value: toolName))
        }

        if let resourceSummary, resourceSummary != detail {
            rows.append((icon: "scope", value: resourceSummary))
        }

        return rows
    }

    private var actions: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                permissionReplyButton(
                    title: AppText.deny,
                    systemImage: "xmark",
                    fill: Color.appTertiary,
                    foreground: Color.appPrimary,
                    reply: .reject
                )

                permissionReplyButton(
                    title: AppText.allowOnce,
                    systemImage: "checkmark",
                    fill: Color.appAccent,
                    foreground: Color.appOnAccent,
                    reply: .once
                )
            }

            if canOfferAllowAll {
                permissionControlButton(
                    title: AppText.allowAll,
                    systemImage: "checkmark.shield",
                    fill: Color.appWarning.opacity(0.14),
                    foreground: Color.appWarning
                ) {
                    withAnimation(.snappy(duration: 0.2)) {
                        confirmsAllowAll = true
                        selectedDetent = Self.allowAllDetent(for: permission)
                    }
                }
            }

            if supportsRejectionMessage {
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        explainsRejection = true
                        selectedDetent = .large
                    }
                } label: {
                    Label(AppText.denyWithReason, systemImage: "text.bubble")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.appSecondary)
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.plain)
                .disabled(isResponding)
            }
        }
        .padding(.top, 2)
    }

    private func permissionReplyButton(
        title: String,
        systemImage: String,
        fill: Color,
        foreground: Color,
        reply: OCPermissionReply,
        message: String? = nil
    ) -> some View {
        permissionControlButton(
            title: title,
            systemImage: systemImage,
            fill: fill,
            foreground: foreground,
            isLoading: pendingReply == reply
        ) {
            Task {
                pendingReply = reply
                let didMovePastCurrentRequest = await onRespond(reply, message)
                if !didMovePastCurrentRequest {
                    pendingReply = nil
                }
            }
        }
    }

    private func permissionControlButton(
        title: String,
        systemImage: String,
        fill: Color,
        foreground: Color,
        isLoading: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            action()
        } label: {
            HStack(spacing: 7) {
                if isLoading {
                    ProgressView()
                        .tint(foreground)
                        .controlSize(.small)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 12, weight: .bold))
                }

                Text(title)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(fill, in: Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isResponding)
    }

    private func compactList(_ values: [String], fallback: [String]) -> String? {
        let visibleValues = (values.isEmpty ? fallback : values)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !visibleValues.isEmpty else { return nil }

        let visiblePrefix = visibleValues.prefix(3).joined(separator: ", ")
        let hiddenCount = visibleValues.count - 3

        guard hiddenCount > 0 else { return visiblePrefix }
        return "\(visiblePrefix) +\(hiddenCount)"
    }
}

#Preview("Permission request") {
    PermissionRequestSheetPreviewHost()
}

#Preview("Always allow confirmation") {
    PermissionRequestSheetPreviewHost(initiallyConfirmsAllowAll: true)
}

private struct PermissionRequestSheetPreviewHost: View {
    @State private var isPresented = true
    @State private var chatClient = ChatClient(demoMode: true)
    @State private var connection = ConnectionManager()
    @State private var selectedDetent = PermissionRequestSheet.defaultPresentationDetent

    private let initiallyConfirmsAllowAll: Bool

    private let permission = OCPermissionRequest(
        id: "preview-permission",
        permission: "bash",
        patterns: ["git push origin feature/app-store-assets"],
        always: ["*"],
        description: "Push the screenshot branch to origin.",
        title: "Permission required",
        toolName: "bash"
    )

    init(initiallyConfirmsAllowAll: Bool = false) {
        self.initiallyConfirmsAllowAll = initiallyConfirmsAllowAll
    }

    var body: some View {
        NavigationStack {
            ChatView(chatClient: chatClient)
        }
        .environment(\.connection, connection)
        .task {
            connection.configureDemoState(projectName: "OpenLens", branch: "feature/permissions")
        }
        .sheet(isPresented: $isPresented) {
            PermissionRequestSheet(
                permission: permission,
                selectedDetent: $selectedDetent,
                initiallyConfirmsAllowAll: initiallyConfirmsAllowAll,
                onRespond: { _, _ in false }
            )
            .presentationDetents(
                PermissionRequestSheet.presentationDetents(for: permission),
                selection: $selectedDetent
            )
            .presentationBackground(Color.appBackground)
            .presentationContentInteraction(.resizes)
            .presentationDragIndicator(.visible)
            .interactiveDismissDisabled()
        }
    }
}

private extension Array where Element == String {
    var cleanedForDisplay: [String] {
        map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

/// Lists the skills a v2 server can attach while an `@` mention is typed, the
/// way the OpenCode TUI does.
/// Lays out the composer like a token field: chips come first, wrapping onto
/// lines at least `lineHeight` tall, and the last subview, the text field,
/// takes the rest of the final line, or a line of its own when less than
/// `minimumFieldWidth` is left.
private struct ComposerTokenLayout: Layout {
    var spacing: CGFloat
    var minimumFieldWidth: CGFloat
    /// The field's single-line height, so chips centre on its first line.
    var lineHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(for: subviews, width: proposal.width)
        return CGSize(
            width: proposal.width ?? frames.map(\.maxX).max() ?? 0,
            height: frames.map(\.maxY).max() ?? 0
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(for: subviews, width: bounds.width)) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func frames(for subviews: Subviews, width: CGFloat?) -> [CGRect] {
        guard let field = subviews.last else { return [] }
        let availableWidth = width ?? .infinity
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var rowY: CGFloat = 0
        var rowHeight: CGFloat = 0

        func startRow() {
            rowY += rowHeight
            x = 0
            rowHeight = 0
        }

        for chip in subviews.dropLast() {
            var size = chip.sizeThatFits(.unspecified)
            size.width = min(size.width, availableWidth)
            if x > 0, x + size.width > availableWidth {
                startRow()
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: rowY + max(0, (lineHeight - size.height) / 2)), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height, lineHeight)
        }

        if x > 0, availableWidth - x < minimumFieldWidth {
            startRow()
        }

        let fieldWidth = availableWidth.isFinite ? availableWidth - x : nil
        let fieldSize = field.sizeThatFits(ProposedViewSize(width: fieldWidth, height: nil))
        frames.append(CGRect(x: x, y: rowY, width: fieldWidth ?? fieldSize.width, height: fieldSize.height))

        return frames
    }
}

private struct SkillCatalogFailureRow: View {
    let message: String
    let isRetrying: Bool
    let visualMode: ChatVisualMode
    let onRetry: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(Color.appWarning)
            VStack(alignment: .leading, spacing: 2) {
                Text(AppText.skillCatalogFailed)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.appPrimary)
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.appSecondary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isRetrying {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button(AppText.skillCatalogRetry, action: onRetry)
                    .font(.system(size: 13, weight: .semibold))
            }
        }
        .padding(12)
        .chatPopoverChrome(visualMode)
        .accessibilityElement(children: .contain)
    }
}

private struct SkillMentionPicker: View {
    let skills: [WorkspaceSkillItem]
    let visualMode: ChatVisualMode
    let onSelect: (WorkspaceSkillItem) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(skills.enumerated()), id: \.element.id) { index, skill in
                    Button {
                        onSelect(skill)
                    } label: {
                        row(for: skill)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Attach skill \(skill.id)")

                    if index < skills.count - 1 {
                        Divider()
                            .overlay(isRetroChat ? RetroChatStyle.ink.opacity(0.6) : Color.clear)
                            .padding(.leading, 50)
                    }
                }
            }
        }
        .frame(maxHeight: 252)
        .fixedSize(horizontal: false, vertical: true)
        .chatPopoverChrome(visualMode)
    }

    private func row(for skill: WorkspaceSkillItem) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "wand.and.sparkles")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(primaryTextColor)
                .frame(width: 22)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(skill.mention)
                        .font(isRetroChat ? RetroChatStyle.bodyFont : .system(size: 17, weight: .semibold, design: .rounded))
                        .foregroundStyle(primaryTextColor)
                        .lineLimit(1)

                    Text("Skill")
                        .font(isRetroChat ? RetroChatStyle.smallFont : .system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(secondaryTextColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .chatModeChipChrome(visualMode, usesGlassInStandardMode: false)
                }
                if !skill.description.isEmpty {
                    Text(skill.description)
                        .font(isRetroChat ? RetroChatStyle.smallFont : .system(size: 14))
                        .foregroundStyle(secondaryTextColor)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
    }

    private var isRetroChat: Bool {
        visualMode.isRetro
    }

    private var primaryTextColor: Color {
        isRetroChat ? RetroChatStyle.ink : Color.appPrimary
    }

    private var secondaryTextColor: Color {
        isRetroChat ? RetroChatStyle.secondaryInk : Color.appSecondary
    }
}

private struct ResponseStatusSiriIndicator: View {
    let state: ChatResponseState
    let label: String
    let icon: String
    let color: Color
    let isRetroChat: Bool

    private var isAnimatedState: Bool {
        state == .generating || state == .stopping
    }

    private var showsTextLabel: Bool {
        state == .stopped || state == .failed
    }

    var body: some View {
        TimelineView(.animation) { timeline in
            ZStack {
                capsuleBackground

                if isAnimatedState {
                    animatedBars(time: timeline.date.timeIntervalSinceReferenceDate)
                } else if showsTextLabel {
                    Text(label)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(color)
                        .contentTransition(.opacity)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(color)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: showsTextLabel ? 74 : 62, height: 34)
            .clipShape(Capsule(style: .continuous))
            .shadow(color: .black.opacity(isRetroChat ? 0 : 0.1), radius: 12, y: 5)
            .animation(.easeInOut(duration: 0.18), value: state)
        }
    }

    @ViewBuilder
    private var capsuleBackground: some View {
        let palette = indicatorPalette

        ZStack {
            Capsule(style: .continuous)
                .fill(isRetroChat ? RetroChatStyle.paperWarm : Color.appSurface.opacity(0.82))

            if !isRetroChat {
                LinearGradient(
                    colors: palette.map { $0.opacity(0.2) },
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .blur(radius: 6)
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
            }

            Capsule(style: .continuous)
                .strokeBorder(
                    isRetroChat ? RetroChatStyle.ink : Color.white.opacity(0.46),
                    lineWidth: isRetroChat ? 2 : 0.7
                )
        }
    }

    private func animatedBars(time: TimeInterval) -> some View {
        HStack(spacing: 4) {
            ForEach(0 ..< 5, id: \.self) { index in
                Capsule(style: .continuous)
                    .fill(barGradient(index: index))
                    .frame(width: 4, height: barHeight(index: index, time: time))
                    .shadow(color: indicatorPalette[index % indicatorPalette.count].opacity(isRetroChat ? 0 : 0.45), radius: 3)
            }
        }
        .frame(height: 24, alignment: .center)
    }

    private func barHeight(index: Int, time: TimeInterval) -> CGFloat {
        let speed = state == .stopping ? 6.2 : 4.7
        let phase = Double(index) * 0.74
        let wave = (sin(time * speed + phase) + 1) / 2
        let accent = (sin(time * (speed * 0.58) - phase) + 1) / 2
        return CGFloat(7 + (wave * 10) + (accent * 4))
    }

    private func barGradient(index: Int) -> LinearGradient {
        let palette = indicatorPalette
        return LinearGradient(
            colors: [
                palette[index % palette.count],
                palette[(index + 1) % palette.count]
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private var indicatorPalette: [Color] {
        if isRetroChat {
            return [
                RetroChatStyle.blueAccent,
                RetroChatStyle.magentaAccent,
                RetroChatStyle.danger,
                RetroChatStyle.blueAccent
            ]
        }

        switch state {
        case .stopping:
            return [
                Color(red: 1.0, green: 0.54, blue: 0.16),
                Color(red: 1.0, green: 0.24, blue: 0.36),
                Color(red: 0.94, green: 0.24, blue: 0.78),
                Color(red: 1.0, green: 0.72, blue: 0.2)
            ]
        case .failed:
            return [.red, .orange]
        case .stopped:
            return [Color.appSecondary, Color.appPrimary]
        case .idle, .generating:
            return [
                Color(red: 0.16, green: 0.73, blue: 1.0),
                Color(red: 0.42, green: 0.38, blue: 1.0),
                Color(red: 0.96, green: 0.24, blue: 0.78),
                Color(red: 0.2, green: 0.86, blue: 0.56)
            ]
        }
    }
}

private struct ChatContextUsageRing: View {
    let summary: ChatClient.ContextUsageSummary

    @Environment(\.chatEasterEgg) private var chatEasterEgg

    private var tintColor: Color {
        if chatEasterEgg.visualMode.isRetro {
            return RetroChatStyle.magentaAccent
        }

        guard let usagePercent = summary.usagePercent else { return Color.appSecondary }

        switch usagePercent {
        case ..<70:
            return Color.appSecondary
        case ..<85:
            return .orange
        default:
            return .red
        }
    }

    private var progressValue: Double {
        guard let usagePercent = summary.usagePercent else { return 0 }
        return min(max(Double(usagePercent) / 100, 0), 1)
    }

    var body: some View {
        ZStack {
            if chatEasterEgg.visualMode.isRetro {
                Circle()
                    .fill(RetroChatStyle.paperWarm)
                    .shadow(color: RetroChatStyle.shadow.opacity(0.75), radius: 0, x: 2, y: 2)
            }

            Circle()
                .stroke(chatEasterEgg.visualMode.isRetro ? RetroChatStyle.ink.opacity(0.5) : Color.appSeparator.opacity(0.7), lineWidth: 3)

            Circle()
                .trim(from: 0, to: progressValue)
                .stroke(tintColor, style: StrokeStyle(lineWidth: 4, lineCap: chatEasterEgg.visualMode.isRetro ? .butt : .round))
                .rotationEffect(.degrees(-90))

            if let trigger = summary.compactionTriggerTokens, let limit = summary.limitTokens, limit > 0, trigger > 0, trigger < limit {
                Capsule()
                    .fill(Color.appPrimary.opacity(0.8))
                    .frame(width: 1.5, height: 5)
                    .offset(y: -10)
                    .rotationEffect(.degrees(360 * Double(trigger) / Double(limit)))
                    .accessibilityHidden(true)
            }

            Text(summary.usagePercent == nil ? "?" : "%")
                .font(chatEasterEgg.visualMode.isRetro ? RetroChatStyle.smallFont : .system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(chatEasterEgg.visualMode.isRetro ? RetroChatStyle.ink : Color.appPrimary)
        }
        .frame(width: 20, height: 20)
        .overlay {
            if chatEasterEgg.visualMode.isRetro {
                Circle()
                    .stroke(RetroChatStyle.ink, lineWidth: 1.5)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(AppText.showContextStatus)
    }

    private var accessibilityLabel: String {
        if summary.isServerMeasured, let percent = summary.usagePercent, let limit = summary.limitTokens {
            var label = AppText.contextUsageLabel(percent, usedTokens: summary.usedTokens, limitTokens: limit)
            if let trigger = summary.compactionTriggerTokens { label += ", compacts automatically at \(trigger) tokens" }
            return label
        }
        if summary.isApproximate {
            if let percent = summary.usagePercent {
                return "Approximate context usage, \(percent) percent, based on the last request"
            }
            return "Approximate context usage, \(summary.usedTokens) tokens, based on the last request"
        }
        if let usagePercent = summary.usagePercent,
           let limitTokens = summary.limitTokens,
           limitTokens > 0
        {
            return AppText.contextUsageLabel(usagePercent, usedTokens: summary.usedTokens, limitTokens: limitTokens)
        }

        return AppText.contextUsageLabel(summary.usedTokens)
    }

    private func format(_ value: Int) -> String {
        ChatView.integerFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }
}

private struct ChatContextStatusSheet: View {
    let summary: ChatClient.ContextUsageSummary
    let visualMode: ChatVisualMode

    private var usedRatio: Double {
        guard let usagePercent = summary.usagePercent else { return 0 }
        return min(max(Double(usagePercent) / 100, 0), 1)
    }

    var body: some View {
        ZStack {
            sheetBackground
                .ignoresSafeArea()

            VStack(spacing: 16) {
                Text("Status")
                    .font(isRetroChat ? RetroChatStyle.headerFont : .system(size: 18, weight: .semibold, design: .rounded))
                    .foregroundStyle(primaryTextColor)
                    .padding(.vertical, 16)

                contextDetails

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .presentationBackground(isRetroChat ? RetroChatStyle.screenBottom : Color.appBackground)
    }

    private var isRetroChat: Bool {
        visualMode.isRetro
    }

    private var primaryTextColor: Color {
        isRetroChat ? RetroChatStyle.ink : Color.appPrimary
    }

    private var secondaryTextColor: Color {
        isRetroChat ? RetroChatStyle.secondaryInk : Color.appSecondary
    }

    private var contextProgressTint: Color {
        guard isRetroChat else { return Color.appPrimary.opacity(0.72) }
        guard let usagePercent = summary.usagePercent else { return RetroChatStyle.blueAccent }

        switch usagePercent {
        case ..<70:
            return RetroChatStyle.blueAccent
        case ..<85:
            return RetroChatStyle.magentaAccent
        default:
            return RetroChatStyle.danger
        }
    }

    @ViewBuilder
    private var sheetBackground: some View {
        if isRetroChat {
            RetroChatScreenBackground()
        } else {
            Color.appBackground
        }
    }

    @ViewBuilder
    private var contextDetails: some View {
        if isRetroChat {
            contextDetailsContent
                .padding(14)
                .modifier(RetroChatPanelChrome(fill: RetroChatStyle.paper, cornerRadius: 7, shadowOffset: 3))
        } else {
            contextDetailsContent
        }
    }

    private var contextDetailsContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            contextUsageHeader

            contextProgressBar

            if let modelLabel = summary.modelLabel {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(secondaryTextColor)
                    Text(modelLabel)
                        .font(isRetroChat ? RetroChatStyle.smallFont : .system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(secondaryTextColor)
                        .lineLimit(2)
                }
            }

            if let compactionCount = summary.compactionCount {
                HStack(spacing: 8) {
                    Image(systemName: "archivebox")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(secondaryTextColor)
                    Text(compactionCount == 0 ? "Not compacted yet" : compactionCount == 1 ? "Compacted once" : "Compacted \(compactionCount) times")
                        .font(isRetroChat ? RetroChatStyle.smallFont : .system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(secondaryTextColor)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder
    private var contextUsageHeader: some View {
        if isRetroChat {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("Context")
                        .font(RetroChatStyle.smallFont)
                        .foregroundStyle(secondaryTextColor)

                    Text(usageText)
                        .font(RetroChatStyle.bodyFont)
                        .foregroundStyle(primaryTextColor)

                    Spacer(minLength: 8)
                }

                Text(tokenDetailText)
                    .font(RetroChatStyle.smallFont)
                    .foregroundStyle(secondaryTextColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Context")
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(secondaryTextColor)

                Text(usageText)
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(primaryTextColor)

                Spacer(minLength: 8)

                Text(tokenDetailText)
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(secondaryTextColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
    }

    private var usageText: String {
        if let usagePercent = summary.usagePercent {
            return "\(usagePercent)% used"
        }
        return "\(format(summary.usedTokens)) used"
    }

    private var tokenDetailText: String {
        if let limitTokens = summary.limitTokens {
            return "(\(compactFormat(summary.usedTokens)) used / \(compactFormat(limitTokens)))"
        }
        return "(\(compactFormat(summary.usedTokens)) used)"
    }

    private var contextProgressBar: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: isRetroChat ? 2 : 4, style: .continuous)
                    .fill(isRetroChat ? RetroChatStyle.paperWarm : Color.appSeparator.opacity(0.65))
                    .frame(height: isRetroChat ? 10 : 8)
                    .overlay {
                        if isRetroChat {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .stroke(RetroChatStyle.ink, lineWidth: 1.5)
                        }
                    }

                if usedRatio > 0 {
                    RoundedRectangle(cornerRadius: isRetroChat ? 1 : 4, style: .continuous)
                        .fill(contextProgressTint)
                        .frame(
                            width: max(isRetroChat ? 8 : 12, proxy.size.width * usedRatio),
                            height: isRetroChat ? 10 : 8
                        )
                }
            }
        }
        .frame(height: isRetroChat ? 10 : 8)
    }

    private func format(_ value: Int) -> String {
        ChatView.integerFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private func compactFormat(_ value: Int) -> String {
        let number = Double(value)
        if number >= 1_000_000 {
            return String(format: "%.1fM", number / 1_000_000)
        }
        if number >= 1_000 {
            return String(format: "%.1fK", number / 1_000)
        }
        return format(value)
    }
}

private struct ChatMessagesListView: View {
    @Binding var jumpToMessageID: String?
    @Bindable var chatClient: ChatClient

    @Environment(\.chatEasterEgg) private var chatEasterEgg
    @AppStorage("showThinking") private var showThinking: Bool = true

    @State private var lastAutoScrollDate: Date = .distantPast
    @State private var lastHandledContentVersion: UInt?
    @State private var followLatest = true
    @State private var scrollInteraction = ChatScrollInteraction.idle
    @State private var isAtBottom = false
    @State private var isPastVisibilityThreshold = false
    @State private var repinGuard = ChatRepinGuard()
    @State private var expansionScope = UUID()
    @State private var pendingForcedScroll = false
    @State private var paginationRestoreAnchorID: String?
    @State private var timelineItems: [ChatTimelineItem] = []

    @State private var scrollPosition = ScrollPosition()
    private let streamingScrollInterval: TimeInterval = 0.18
    private let settledBottomTolerance: CGFloat = 8
    private let scrollToBottomVisibilityThreshold: CGFloat = 56

    var body: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                ScrollView {
                    Color.clear.frame(height: isRetroChat ? 150 : 72)

                    LazyVStack(alignment: .leading, spacing: isRetroChat ? 13 : 16) {
                        if chatClient.hasEarlierMessages {
                            Button {
                                loadEarlierMessages(using: proxy)
                            } label: {
                                Text(chatClient.contextEntries.isEmpty ? "Load earlier messages" : "Load earlier history")
                                    .font(isRetroChat ? RetroChatStyle.smallFont : .system(size: 14, weight: .medium))
                                    .foregroundStyle(isRetroChat ? RetroChatStyle.secondaryInk : .secondary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                                    .ifRetroPanel(isRetroChat)
                            }
                        }

                        ForEach(timelineItems) { item in
                            timelineRow(item)
                                .environment(\.markdownRowScope, MarkdownRowScope(
                                    list: expansionScope, session: chatClient.currentSession?.id, row: item.id
                                ))
                        }

                        let queuePositions = QueuedPrompt.queuePositions(chatClient.queuedPrompts)
                        ForEach(chatClient.queuedPrompts) { prompt in
                            QueuedPromptBubbleView(
                                prompt: prompt,
                                position: queuePositions[prompt.id] ?? 0
                            )
                            .environment(chatClient)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, isRetroChat ? 12 : 16)
                    .animation(.easeOut(duration: 0.22), value: chatClient.queuedPrompts)

                    Color.clear
                        .frame(height: 17)
                        .padding(.horizontal, 16)

                    ChatStreamingAutoFollowObserver(
                        chatClient: chatClient,
                        scrollPosition: $scrollPosition,
                        minimumInterval: streamingScrollInterval,
                        followLatest: $followLatest,
                        scrollInteraction: $scrollInteraction,
                        isAtBottom: $isAtBottom,
                        lastHandledContentVersion: $lastHandledContentVersion,
                        lastAutoScrollDate: $lastAutoScrollDate
                    )
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
                }
                .scrollPosition($scrollPosition)
                .onChange(of: jumpToMessageID) { _, target in
                    guard let target else { return }
                    jumpToMessageID = nil
                    if let item = timelineItems.first(where: { $0.messageID == target }) {
                        followLatest = false
                        proxy.scrollTo(item.id, anchor: .top)
                    }
                }
                .defaultScrollAnchor(ScreenshotFixtures.scrollsToContextDetailsEnd ? .bottom : nil)
                .onScrollGeometryChange(for: ChatScrollState.self) { geometry in
                    ChatScrollPolicy.state(
                        contentHeight: geometry.contentSize.height,
                        containerHeight: geometry.containerSize.height,
                        contentOffsetY: geometry.contentOffset.y,
                        topInset: geometry.contentInsets.top,
                        bottomInset: geometry.contentInsets.bottom,
                        settledBottomTolerance: settledBottomTolerance,
                        visibilityThreshold: scrollToBottomVisibilityThreshold
                    )
                } action: { _, state in
                    isAtBottom = state.isAtBottom
                    isPastVisibilityThreshold = state.isPastVisibilityThreshold
                    if ChatScrollPolicy.shouldRepinToBottom(
                        isLoading: chatClient.isLoading,
                        followLatest: followLatest,
                        interaction: scrollInteraction,
                        isAtBottom: state.isAtBottom,
                        hasPendingRestoration: paginationRestoreAnchorID != nil
                    ), repinGuard.allowRepin(target: state.bottomTarget) {
                        scrollToBottom()
                    }
                }
                .onScrollPhaseChange { _, newPhase, context in
                    let state = ChatScrollPolicy.state(
                        contentHeight: context.geometry.contentSize.height,
                        containerHeight: context.geometry.containerSize.height,
                        contentOffsetY: context.geometry.contentOffset.y,
                        topInset: context.geometry.contentInsets.top,
                        bottomInset: context.geometry.contentInsets.bottom,
                        settledBottomTolerance: settledBottomTolerance,
                        visibilityThreshold: scrollToBottomVisibilityThreshold
                    )
                    isAtBottom = state.isAtBottom
                    isPastVisibilityThreshold = state.isPastVisibilityThreshold
                    handleScrollPhaseChange(
                        newPhase,
                        state: state,
                        using: proxy
                    )
                }
                .onChange(of: chatClient.scrollAnchor) {
                    requestForcedScrollToBottom()
                }
                .scrollDismissesKeyboard(.interactively)
                .onTapGesture {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }

                if showsScrollToBottomButton {
                    Button {
                        guard scrollInteraction.allowsProgrammaticScroll else { return }
                        pendingForcedScroll = false
                        paginationRestoreAnchorID = nil
                        scrollToBottom(forceFollowLatest: true)
                    } label: {
                        scrollToBottomLabel
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 20)
                    .padding(.bottom, 16)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    .accessibilityLabel("Scroll to latest message")
                }
            }
            .animation(.easeOut(duration: 0.18), value: showsScrollToBottomButton)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ChatTimelineObserver(chatClient: chatClient, rebuild: rebuildTimeline)
        }
        .task(id: isAtBottom) {
            // A single bottom sample during oscillating layout must not rearm the guard.
            guard isAtBottom else { return }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            repinGuard.reset()
        }
        .onChange(of: showThinking) { _, _ in
            rebuildTimeline()
        }
    }

    private var isRetroChat: Bool {
        chatEasterEgg.visualMode.isRetro
    }

    private func rebuildTimeline() {
        let items = chatClient.timelineItems(showsThinking: showThinking)
        // Re-assigning an identical timeline still re-runs the whole body.
        if items != timelineItems {
            repinGuard.reset()
            timelineItems = items
        }
#if DEBUG
        print(
            "CHAT_STRESS_TIMELINE_REBUILD displayed=\(chatClient.displayedMessages.count) "
                + "items=\(items.count) version=\(chatClient.timelineVersion)"
        )
#endif
    }

    @ViewBuilder
    private func timelineRow(_ item: ChatTimelineItem) -> some View {
        switch item.content {
        case .context(let entry):
            SessionContextTimelineRow(entry: entry, initiallyExpanded: ScreenshotFixtures.expandsContextDetails)
        case .message(let message):
            MessageBubbleView(
                message: message,
                submissionState: message.role == .user
                    ? chatClient.promptSubmissionState(forMessageID: message.id)
                    : nil
            )
        case .assistantSegment(let message, let segment):
            AssistantSegmentTimelineRow(
                message: message,
                segmentID: segment.id,
                animatesSubagentStatus: item.animatesSubagentStatus
            )
        case .streamingAssistantText(let message, let projection):
            MessageBubbleView(
                message: message,
                assistantSegments: [],
                streamingText: projection
            )
        case .turnFileChanges(let message):
            TurnFileChangesTimelineRow(chatClient: chatClient, message: message)
        }
    }

    @ViewBuilder
    private var scrollToBottomLabel: some View {
        if isRetroChat {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(RetroChatStyle.paperWarm)
                RetroChatDoubleBorder(cornerRadius: 6)
                Image(systemName: "arrow.down")
                    .font(.system(size: 18, weight: .black, design: .monospaced))
                    .foregroundStyle(RetroChatStyle.ink)
            }
            .frame(width: 42, height: 42)
        } else {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 34))
                .symbolRenderingMode(.palette)
                .foregroundStyle(Color.appBackground, Color.appPrimary)
        }
    }

    private func scrollToBottom(forceFollowLatest: Bool = false) {
        if forceFollowLatest {
            followLatest = true
            repinGuard.reset()
        }
        lastAutoScrollDate = Date()
        ChatStreamInstrumentation.recordScrollToBottom()
        // Target the real edge. Animating to an estimated lazy-stack anchor
        // can leave the viewport past the final row after a long jump.
        withTransaction(Transaction(animation: nil)) {
            scrollPosition.scrollTo(edge: .bottom)
        }
    }

    private func requestForcedScrollToBottom() {
        guard followLatest else {
            pendingForcedScroll = false
            return
        }

        guard ChatScrollPolicy.shouldPerformProgrammaticScroll(
            interaction: scrollInteraction
        ) else {
            pendingForcedScroll = true
            return
        }

        pendingForcedScroll = false
        paginationRestoreAnchorID = nil
        scrollToBottom(forceFollowLatest: true)
    }

    private func handleScrollPhaseChange(
        _ phase: ScrollPhase,
        state: ChatScrollState,
        using proxy: ScrollViewProxy
    ) {
        let interaction = ChatScrollPolicy.interaction(for: phase)
        scrollInteraction = interaction
        followLatest = ChatScrollPolicy.updatedFollowLatest(
            currentValue: followLatest,
            interaction: interaction,
            isAtBottom: state.isAtBottom
        )

        if interaction.isUserControlled {
            repinGuard.reset()
            // User intent wins immediately, before the drag has moved far
            // enough for geometry thresholds to change.
            return
        }

        guard interaction == .idle else { return }

        if pendingForcedScroll {
            requestForcedScrollToBottom()
            return
        }

        if let anchorID = paginationRestoreAnchorID {
            restorePositionAfterLoadingEarlierMessages(
                anchorID: anchorID,
                using: proxy
            )
        }
    }

    private func loadEarlierMessages(using proxy: ScrollViewProxy) {
        guard ChatScrollPolicy.shouldLoadEarlierMessages(
            hasEarlierMessages: chatClient.hasEarlierMessages,
            interaction: scrollInteraction,
            hasPendingRestoration: paginationRestoreAnchorID != nil
        ), let anchorID = timelineItems.first?.id else { return }

        paginationRestoreAnchorID = anchorID
        chatClient.loadEarlierMessages()
        restorePositionAfterLoadingEarlierMessages(
            anchorID: anchorID,
            using: proxy
        )
    }

    private func restorePositionAfterLoadingEarlierMessages(
        anchorID: String,
        using proxy: ScrollViewProxy
    ) {
        Task { @MainActor in
            // Give the rebuilt LazyVStack one layout pass before restoring the
            // first item that was visible before older messages were prepended.
            try? await Task.sleep(for: .milliseconds(32))
            guard paginationRestoreAnchorID == anchorID,
                  scrollInteraction.allowsProgrammaticScroll else { return }

            var transaction = Transaction()
            transaction.animation = nil
            withTransaction(transaction) {
                proxy.scrollTo(anchorID, anchor: .top)
            }
            paginationRestoreAnchorID = nil
        }
    }

    private var showsScrollToBottomButton: Bool {
        guard !timelineItems.isEmpty else { return false }
        return ChatScrollPolicy.shouldShowScrollToLatest(
            followLatest: followLatest,
            isPastVisibilityThreshold: isPastVisibilityThreshold
        )
    }
}

private struct QueuedPromptBubbleView: View {
    let prompt: QueuedPrompt
    let position: Int

    @Environment(\.openLensTheme) private var theme
    @Environment(\.chatEasterEgg) private var chatEasterEgg
    @Environment(ChatClient.self) private var chatClient

    var body: some View {
        HStack(alignment: .bottom, spacing: isRetroChat ? 6 : 8) {
            Spacer(minLength: isRetroChat ? 42 : 64)

            VStack(alignment: .trailing, spacing: 6) {
                let images = prompt.attachments.compactMap(\.image)
                if !images.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(images) { image in
                            PromptImageThumbnail(cacheKey: image.id, source: .data(image.data), side: 56)
                        }
                    }
                }
                ForEach(prompt.attachments) { attachment in
                    switch attachment {
                    case .image:
                        EmptyView()
                    case let .textFile(file):
                        PromptAttachmentChip(title: file.name, kind: .textFile)
                    case let .serverFile(reference):
                        PromptAttachmentChip(title: reference.displayName, kind: .serverFile)
                    }
                }
                ForEach(prompt.fileNames, id: \.self) { name in
                    PromptAttachmentChip(title: name, kind: .serverFile)
                }

                if let kindTitle {
                    Text(kindTitle)
                        .font(isRetroChat ? RetroChatStyle.smallFont : .system(size: 12, weight: .semibold))
                        .foregroundStyle(isRetroChat ? RetroChatStyle.secondaryInk : .secondary)
                        .padding(.trailing, 4)
                }

                SkillMentionText(text: bodyText, chipStyle: isRetroChat ? .retro : .standard(.appAccent))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel([kindTitle, bodyText].compactMap { $0 }.joined(separator: ". "))
                    .font(isRetroChat ? RetroChatStyle.bodyFont : .system(size: 16))
                    .foregroundStyle(isRetroChat ? RetroChatStyle.ink : Color.appPrimary)
                    .padding(.horizontal, isRetroChat ? 14 : 16)
                    .padding(.vertical, isRetroChat ? 10 : 11)
                    .background {
                        RoundedRectangle(cornerRadius: isRetroChat ? 7 : theme.radius.card, style: .continuous)
                            .fill(isRetroChat ? RetroChatStyle.paperWarm : Color.appAccent.opacity(0.10))
                            .shadow(
                                color: isRetroChat ? RetroChatStyle.shadow : .clear,
                                radius: 0,
                                x: isRetroChat ? 3 : 0,
                                y: isRetroChat ? 3 : 0
                            )
                    }
                    .overlay {
                        if isRetroChat {
                            RetroChatDoubleBorder(cornerRadius: 7)
                        } else {
                            RoundedRectangle(cornerRadius: theme.radius.card, style: .continuous)
                                .strokeBorder(
                                    Color.appAccent.opacity(0.48),
                                    style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                                )
                        }
                    }

                HStack(spacing: 5) {
                    statusIcon
                        .accessibilityHidden(true)
                    Text(statusText)
                    if chatClient.queuedPromptMutationID == prompt.id {
                        ProgressView()
                            .controlSize(.mini)
                            .accessibilityLabel(AppText.updatingQueuedPrompt)
                    } else if chatClient.supportsQueuedPromptActions(prompt) {
                        promptActions
                    }
                }
                .font(isRetroChat ? RetroChatStyle.smallFont : .system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(isRetroChat ? RetroChatStyle.magentaAccent : Color.appAccent)
                .padding(.trailing, 4)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var promptActions: some View {
        Menu {
            if chatClient.canSteerQueuedPrompt(prompt) {
                Button(AppText.promoteQueuedPrompt, systemImage: "arrow.up.forward") {
                    Task { await chatClient.steerQueuedPrompt(prompt) }
                }
            }
            Button(AppText.cancelQueuedPrompt, systemImage: "xmark", role: .destructive) {
                Task { await chatClient.cancelQueuedPrompt(prompt) }
            }
        } label: {
            Image(systemName: "ellipsis")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(!chatClient.canCancelQueuedPrompt(prompt))
        .accessibilityLabel(AppText.queuedPromptActions)
        .accessibilityIdentifier("queuedPromptActions-\(prompt.messageID)")
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch prompt.state {
        case .submitting:
            ProgressView()
                .controlSize(.mini)
                .tint(isRetroChat ? RetroChatStyle.magentaAccent : Color.appAccent)
        case .queued:
            Image(systemName: "clock.fill")
                .font(.system(size: 10, weight: .semibold))
        }
    }

    private var statusText: String {
        switch prompt.state {
        case .submitting:
            AppText.queuePromptSubmitting
        case .queued where prompt.delivery == .steer:
            "\(AppText.queuePromptQueued) · \(AppText.queuePromptSteers)"
        case .queued where position == 1:
            "\(AppText.queuePromptQueued) · \(AppText.queuePromptRunsNext)"
        case .queued:
            "\(AppText.queuePromptQueued) · \(AppText.queuePromptPosition(position))"
        }
    }

    /// Labels entries that are not plain prompts.
    private var kindTitle: String? {
        switch prompt.kind {
        case .user, .compaction, .move:
            nil
        case let .synthetic(description):
            description?.nilIfBlank ?? AppText.queuedSyntheticDefault
        }
    }

    private var bodyText: String {
        switch prompt.kind {
        case .user, .synthetic:
            prompt.text
        case .compaction:
            AppText.queuedCompaction
        case let .move(directory):
            AppText.queuedMove(to: directory)
        }
    }

    private var isRetroChat: Bool {
        chatEasterEgg.visualMode.isRetro
    }
}

/// The flattened timeline keeps a stable segment identity, while the row reads
/// the current value directly from its observable message. A tool status change
/// therefore invalidates only this row instead of rebuilding the entire chat
/// timeline to replace a copied `AssistantSegment` value.
private struct AssistantSegmentTimelineRow: View {
    let message: ChatMessage
    let segmentID: String
    let animatesSubagentStatus: Bool

    var body: some View {
        if let segment = message.assistantSegment(withID: segmentID) {
            MessageBubbleView(
                message: message,
                assistantSegments: [segment],
                animatesSubagentStatus: animatesSubagentStatus
            )
        }
    }
}

/// Observe version bumps outside the list. Only publish changed row identities.
private struct ChatTimelineObserver: View {
    let chatClient: ChatClient
    let rebuild: () -> Void

    var body: some View {
        Color.clear.onChange(of: chatClient.timelineVersion, initial: true) { rebuild() }
    }
}

/// A deliberately tiny observation subtree for stream ticks. It keeps
/// auto-follow responsive without causing the parent list to materialize its
/// complete timeline again for each text-buffer flush.
private struct ChatStreamingAutoFollowObserver: View {
    @Bindable var chatClient: ChatClient

    @Binding var scrollPosition: ScrollPosition
    let minimumInterval: TimeInterval
    @Binding var followLatest: Bool
    @Binding var scrollInteraction: ChatScrollInteraction
    @Binding var isAtBottom: Bool
    @Binding var lastHandledContentVersion: UInt?
    @Binding var lastAutoScrollDate: Date

    var body: some View {
        Color.clear
            .task(id: chatClient.contentVersion) {
                let contentVersion = chatClient.contentVersion
                guard lastHandledContentVersion != nil else {
                    lastHandledContentVersion = contentVersion
                    return
                }

                // Coalesce a burst and let the new row height reach the scroll
                // geometry before deciding whether any movement is necessary.
                try? await Task.sleep(for: .milliseconds(32))
                guard !Task.isCancelled else { return }

                let now = Date()
                let shouldAutoFollow = ChatScrollPolicy.shouldAutoFollow(
                    isLoading: chatClient.isLoading,
                    followLatest: followLatest,
                    interaction: scrollInteraction,
                    isAtBottom: isAtBottom,
                    contentVersion: contentVersion,
                    lastHandledContentVersion: lastHandledContentVersion,
                    now: now,
                    lastAutoScrollDate: lastAutoScrollDate,
                    minimumInterval: minimumInterval
                )
                lastHandledContentVersion = contentVersion
                guard shouldAutoFollow else { return }

                lastAutoScrollDate = now
                ChatStreamInstrumentation.recordScrollToBottom()
                // A stream emits many small content updates. Scrolling them
                // with a fresh animation every ~180 ms keeps the scroll view
                // in perpetual layout/animation work and can amplify a busy
                // transcript into visible hitching. Auto-follow is therefore
                // deliberately immediate.
                var transaction = Transaction()
                transaction.animation = nil
                withTransaction(transaction) {
                    scrollPosition.scrollTo(edge: .bottom)
                }
            }
    }
}

struct ChatScrollState: Equatable {
    var isAtBottom: Bool
    var isPastVisibilityThreshold: Bool
    /// Half-point buckets for the target offset, independent of scrolling.
    var bottomTarget: Int
}

enum ChatScrollInteraction: Equatable {
    case idle
    case userControlled
    case programmatic

    var isUserControlled: Bool {
        self == .userControlled
    }

    var allowsProgrammaticScroll: Bool {
        self == .idle
    }
}

/// Limit corrections until the layout settles or a new scroll is requested.
struct ChatRepinGuard {
    static let maximumRepins = 5
    private var targets: Set<Int> = []

    mutating func allowRepin(target: Int) -> Bool {
        guard targets.count < Self.maximumRepins else { return false }
        return targets.insert(target).inserted
    }

    mutating func reset() {
        targets.removeAll(keepingCapacity: true)
    }
}

enum ChatScrollPolicy {
    static func bottomMetrics(
        contentHeight: CGFloat,
        containerHeight: CGFloat,
        contentOffsetY: CGFloat,
        topInset: CGFloat,
        bottomInset: CGFloat
    ) -> (distance: CGFloat, overscroll: CGFloat, target: CGFloat) {
        let minimumOffset = -topInset
        let maximumOffset = max(
            minimumOffset,
            contentHeight - containerHeight + bottomInset
        )
        return (
            distance: max(0, maximumOffset - contentOffsetY),
            overscroll: max(0, contentOffsetY - maximumOffset),
            target: maximumOffset
        )
    }

    static func state(
        contentHeight: CGFloat,
        containerHeight: CGFloat,
        contentOffsetY: CGFloat,
        topInset: CGFloat,
        bottomInset: CGFloat,
        settledBottomTolerance: CGFloat,
        visibilityThreshold: CGFloat
    ) -> ChatScrollState {
        let metrics = bottomMetrics(
            contentHeight: contentHeight,
            containerHeight: containerHeight,
            contentOffsetY: contentOffsetY,
            topInset: topInset,
            bottomInset: bottomInset
        )
        return ChatScrollState(
            isAtBottom: isAtBottom(
                bottomDistance: metrics.distance,
                bottomOverscroll: metrics.overscroll,
                tolerance: settledBottomTolerance
            ),
            isPastVisibilityThreshold: metrics.distance > visibilityThreshold,
            bottomTarget: Int((metrics.target * 2).rounded())
        )
    }

    static func isAtBottom(
        bottomDistance: CGFloat,
        bottomOverscroll: CGFloat,
        tolerance: CGFloat
    ) -> Bool {
        bottomDistance <= tolerance && bottomOverscroll <= tolerance
    }

    static func interaction(for phase: ScrollPhase) -> ChatScrollInteraction {
        switch phase {
        case .idle:
            .idle
        case .tracking, .interacting, .decelerating:
            .userControlled
        case .animating:
            .programmatic
        }
    }

    static func updatedFollowLatest(
        currentValue: Bool,
        interaction: ChatScrollInteraction,
        isAtBottom: Bool
    ) -> Bool {
        if interaction.isUserControlled {
            return false
        }
        if interaction == .idle, isAtBottom {
            return true
        }
        return currentValue
    }

    static func shouldAutoFollow(
        isLoading: Bool,
        followLatest: Bool,
        interaction: ChatScrollInteraction,
        isAtBottom: Bool,
        contentVersion: UInt,
        lastHandledContentVersion: UInt?,
        now: Date,
        lastAutoScrollDate: Date,
        minimumInterval: TimeInterval
    ) -> Bool {
        guard isLoading,
              followLatest,
              interaction.allowsProgrammaticScroll,
              !isAtBottom,
              contentVersion != lastHandledContentVersion else { return false }
        return now.timeIntervalSince(lastAutoScrollDate) >= minimumInterval
    }

    /// Finished rows can still grow after a jump to the latest message, for
    /// example when their Markdown finishes parsing. While the person follows
    /// the latest message, keep it pinned instead of stranding them above the
    /// real end. Streaming growth is left to `shouldAutoFollow`'s pacing.
    static func shouldRepinToBottom(
        isLoading: Bool,
        followLatest: Bool,
        interaction: ChatScrollInteraction,
        isAtBottom: Bool,
        hasPendingRestoration: Bool
    ) -> Bool {
        !isLoading
            && followLatest
            && interaction.allowsProgrammaticScroll
            && !isAtBottom
            && !hasPendingRestoration
    }

    static func shouldLoadEarlierMessages(
        hasEarlierMessages: Bool,
        interaction: ChatScrollInteraction,
        hasPendingRestoration: Bool
    ) -> Bool {
        hasEarlierMessages
            && interaction.allowsProgrammaticScroll
            && !hasPendingRestoration
    }

    static func shouldPerformProgrammaticScroll(
        interaction: ChatScrollInteraction
    ) -> Bool {
        interaction.allowsProgrammaticScroll
    }

    static func shouldShowScrollToLatest(
        followLatest: Bool,
        isPastVisibilityThreshold: Bool
    ) -> Bool {
        guard !followLatest else { return false }
        return isPastVisibilityThreshold
    }
}

private enum ComposerAttachmentSource {
    case photos
    case files
    case repository
}


private struct SinceLastVisitBanner: View {
    let report: SinceLastVisitReport
    let onShow: () -> Void
    let onDismiss: () -> Void

    private var summary: String {
        switch report.boundary {
        case .unknown(let last):
            if let last { return "No earlier visit recorded here. Last activity \(last.formatted(.relative(presentation: .named)))." }
            return "No earlier visit recorded here."
        case .seen(_, let at):
            var parts: [String] = []
            if report.newReplies > 0 { parts.append("\(report.newReplies) new \(report.newReplies == 1 ? "reply" : "replies")") }
            if report.failedSteps > 0 { parts.append("\(report.failedSteps) failed \(report.failedSteps == 1 ? "step" : "steps")") }
            if report.waitingForYou { parts.append("waiting for your decision") }
            let text = parts.joined(separator: ", ")
            let since = "since you last looked \(at.formatted(.relative(presentation: .named)))"
            return "\(text) \(since)" + (report.historyIncomplete ? " (loaded history only)" : "")
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath").foregroundStyle(Color.appSecondary)
            Text(summary).font(.system(size: 13)).foregroundStyle(Color.appPrimary).frame(maxWidth: .infinity, alignment: .leading)
            if report.firstNewMessageID != nil {
                Button("Show", action: onShow).font(.system(size: 13, weight: .semibold))
            }
            Button { onDismiss() } label: { Image(systemName: "xmark") }
                .accessibilityLabel("Dismiss")
                .foregroundStyle(Color.appSecondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.appSurface)
    }
}


private struct VisitTrackingModifier: ViewModifier {
    let messageCount: Int
    let sessionID: String?
    let isLoading: Bool
    let scenePhase: ScenePhase
    let prepare: () -> Void
    let record: () -> Void

    func body(content: Content) -> some View {
        content
            .onAppear { prepare() }
            .onChange(of: sessionID) { _, _ in prepare() }
            .onChange(of: messageCount) { _, _ in prepare() }
            .onChange(of: isLoading) { _, _ in prepare() }
            .onChange(of: scenePhase) { _, phase in if phase != .active { record() } }
            .onDisappear { record() }
    }
}
