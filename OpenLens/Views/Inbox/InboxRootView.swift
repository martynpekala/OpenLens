import SwiftUI

private enum InboxLayout {
    static let screenInset: CGFloat = 20
    static let screenVerticalPadding: CGFloat = 24
    static let sectionGap: CGFloat = 28
    static let rowPaddingHorizontal: CGFloat = 16
    static let rowPaddingVertical: CGFloat = 14
}

struct InboxRootView: View {
    enum ViewState {
        case idle
        case loading
        case loaded
        case error(String)
    }

    @Bindable var chatClient: ChatClient
    /// Rendered inside another screen (Activity): only the sections that have items, no scroll view or title of its own.
    var embedded = false
    /// Changing this reloads the inbox. Lets a host screen drive refreshes.
    var refreshToken = 0

    @Environment(\.inboxService) private var inboxService
    @Environment(\.sessionsService) private var sessionsService
    @State private var owners: [String: OCSession] = [:]

    @State private var viewState: ViewState = .idle
    @State private var snapshot = InboxSnapshot(permissions: [], questions: [], forms: [])
    @State private var activeQuestion: OCQuestionRequest?
    @State private var activeForm: OCFormRequest?
    @State private var isResolvingForm = false
    @State private var formSubmissionError: String?
    @AppStorage(AppPreferenceKeys.chatTextScale) private var chatTextScale = ChatTextScale.defaultValue

    var body: some View {
        Group {
            if embedded {
                embeddedContent
            } else if isInitialLoading {
                ProgressView()
                    .tint(Color.appSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.appBackground)
            } else {
                content
            }
        }
        .modifier(InboxNavigationTitle(isEnabled: !embedded))
        .task(id: refreshToken) {
            await loadInbox(force: refreshToken > 0)
            if ScreenshotFixtures.opensGlobalFormSheet, !embedded {
                activeForm = snapshot.globalForms.first
            }
        }
        .task(id: ownerSessionIDs) {
            await loadOwners()
        }
        .refreshable {
            await loadInbox(force: true)
        }
        .sheet(item: $activeQuestion) { question in
            QuestionView(
                request: question,
                onSubmit: { answers in
                    Task {
                        await submitQuestion(question, answers: answers)
                    }
                },
                onDismiss: {
                    Task {
                        await rejectQuestion(question)
                    }
                }
            )
        }
        .sheet(item: $activeForm, onDismiss: { formSubmissionError = nil }) { form in
            FormView(
                form: form,
                onSubmit: { answer in
                    Task {
                        await submitForm(form, answer: answer)
                    }
                },
                onCancel: {
                    Task {
                        await cancelForm(form)
                    }
                },
                isSubmitting: isResolvingForm,
                submissionError: formSubmissionError
            )
            .environment(\.chatTextScale, ChatTextScale.clamped(chatTextScale))
            .interactiveDismissDisabled(isResolvingForm)
        }
    }

    /// Requests that need a reply, grouped by kind. Empty sections are left out.
    private var embeddedContent: some View {
        // Always a real view, so the load tasks run even when nothing is pending.
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 0.5)
            if snapshot.pendingRequestCount > 0 || errorMessage != nil || snapshot.warning != nil {
              VStack(alignment: .leading, spacing: 20) {
                if let errorMessage { errorCard(errorMessage) }
                if let warning = snapshot.warning { errorCard(warning) }
                if !snapshot.globalForms.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        sectionHeader(title: "Global MCP forms", count: snapshot.globalForms.count)
                        formsCard(snapshot.globalForms)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !snapshot.permissions.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        sectionHeader(title: "Permissions", count: snapshot.permissions.count)
                        permissionsCard
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !snapshot.questions.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        sectionHeader(title: "Questions", count: snapshot.questions.count)
                        questionsCard
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !snapshot.sessionForms.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        sectionHeader(title: "Forms", count: snapshot.sessionForms.count)
                        formsCard(snapshot.sessionForms)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
              }
              .padding(.horizontal, InboxLayout.screenInset)
              .padding(.vertical, 12)
            }
        }
    }

    private var ownerSessionIDs: [String] {
        let ids = snapshot.permissions.compactMap(\.sessionID)
            + snapshot.questions.map(\.sessionID)
            + snapshot.sessionForms.map(\.sessionID)
        return Array(Set(ids)).sorted()
    }

    /// Reads the owning session records only, never their conversations.
    private func loadOwners() async {
        for id in ownerSessionIDs where owners[id] == nil {
            if let session = try? await sessionsService.getSession(id: id) {
                owners[id] = session
            }
        }
    }

    /// "Project · Session title" for the session a request belongs to.
    private func ownerLine(for sessionID: String?) -> some View {
        Group {
            if let sessionID, let line = Self.ownerLine(for: owners[sessionID]) {
                Text(line)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.appSecondary)
                    .lineLimit(2)
            }
        }
    }

    static func ownerLine(for session: OCSession?) -> String? {
        guard let session else { return nil }
        let parts = [ActivityJobSummary.projectName(for: session), session.title.nilIfBlank].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var content: some View {
        if let errorMessage,
           snapshot.permissions.isEmpty,
           snapshot.questions.isEmpty,
           snapshot.forms.isEmpty {
            FeaturePlaceholderView(
                title: "Inbox",
                subtitle: errorMessage,
                symbol: "exclamationmark.triangle",
                highlights: [
                    "Pull to refresh and retry",
                    "Inbox reads pending permissions, questions, and forms",
                    "Chat keeps working while inbox reloads"
                ]
            )
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: InboxLayout.sectionGap) {
                    if let errorMessage {
                        errorCard(errorMessage)
                    }
                    if let warning = snapshot.warning {
                        errorCard(warning)
                    }

                    if !snapshot.globalForms.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            sectionHeader(title: "Global MCP forms", count: snapshot.globalForms.count)
                            formsCard(snapshot.globalForms)
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        sectionHeader(title: "Permissions", count: snapshot.permissions.count)
                        permissionsCard
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        sectionHeader(title: "Questions", count: snapshot.questions.count)
                        questionsCard
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        sectionHeader(title: "Forms", count: snapshot.sessionForms.count)
                        formsCard(snapshot.sessionForms)
                    }
                }
                .padding(.horizontal, InboxLayout.screenInset)
                .padding(.bottom, InboxLayout.screenVerticalPadding)
            }
            .background(Color.appBackground)
        }
    }

    private func sectionHeader(title: String, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title.uppercased())
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.appSecondary)
                .kerning(0.5)

            Spacer(minLength: 8)

            Text(count == 1 ? "1 item" : "\(count) items")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(Color.appSecondary)
        }
    }

    private var permissionsCard: some View {
        SurfaceCard(padding: 0) {
            if snapshot.permissions.isEmpty {
                emptyRow(symbol: "checkmark.circle", text: "No pending permission requests.")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(snapshot.permissions.enumerated()), id: \.element.id) { index, permission in
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(alignment: .top, spacing: 12) {
                                itemBadge(title: "Permission", tint: .orange)

                                VStack(alignment: .leading, spacing: 6) {
                                    Text(permission.title?.nilIfBlank ?? "Permission request")
                                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                                        .foregroundStyle(Color.appPrimary)

                                    if let description = permission.description?.nilIfBlank {
                                        Text(description)
                                            .font(.system(size: 13))
                                            .foregroundStyle(Color.appSecondary)
                                    }

                                    ownerLine(for: permission.sessionID)

                                    if let tool = permission.toolDisplayName?.nilIfBlank {
                                        metadataChip(text: tool, monospaced: true)
                                    }
                                }
                            }

                            HStack(spacing: 10) {
                                actionButton(title: AppText.deny, fill: Color.appTertiary, foreground: Color.appPrimary) {
                                    Task {
                                        await respondToPermission(permission, reply: .reject)
                                    }
                                }
                                actionButton(title: AppText.allowOnce, fill: Color.appAccent, foreground: Color.appOnAccent) {
                                    Task {
                                        await respondToPermission(permission, reply: .once)
                                    }
                                }
                                actionButton(title: AppText.allowAll, fill: Color.appWarning.opacity(0.14), foreground: Color.appWarning) {
                                    Task {
                                        await respondToPermission(permission, reply: .always)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, InboxLayout.rowPaddingHorizontal)
                        .padding(.vertical, InboxLayout.rowPaddingVertical)

                        if index < snapshot.permissions.count - 1 {
                            SurfaceDivider()
                        }
                    }
                }
            }
        }
    }

    private var questionsCard: some View {
        SurfaceCard(padding: 0) {
            if snapshot.questions.isEmpty {
                emptyRow(symbol: "checkmark.circle", text: "No pending questions from the agent.")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(snapshot.questions.enumerated()), id: \.element.id) { index, question in
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(alignment: .top, spacing: 12) {
                                itemBadge(title: "Question", tint: Color.appPrimary)

                                VStack(alignment: .leading, spacing: 6) {
                                    Text(question.questions.first?.header.nilIfBlank ?? "Agent question")
                                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                                        .foregroundStyle(Color.appPrimary)

                                    Text(question.questions.first?.question.nilIfBlank ?? "Open the sheet to answer this question.")
                                        .font(.system(size: 13))
                                        .foregroundStyle(Color.appSecondary)
                                        .lineLimit(3)

                                    ownerLine(for: question.sessionID)

                                    metadataChip(
                                        text: "\(question.questions.count) prompt\(question.questions.count == 1 ? "" : "s")",
                                        monospaced: false
                                    )
                                }
                            }

                            HStack(spacing: 10) {
                                actionButton(title: "Answer", fill: Color.appAccent, foreground: Color.appOnAccent) {
                                    activeQuestion = question
                                }
                                actionButton(title: "Dismiss", fill: Color.appTertiary, foreground: Color.appPrimary) {
                                    Task {
                                        await rejectQuestion(question)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, InboxLayout.rowPaddingHorizontal)
                        .padding(.vertical, InboxLayout.rowPaddingVertical)

                        if index < snapshot.questions.count - 1 {
                            SurfaceDivider()
                        }
                    }
                }
            }
        }
    }

    private func formsCard(_ forms: [OCFormRequest]) -> some View {
        SurfaceCard(padding: 0) {
            if forms.isEmpty {
                emptyRow(symbol: "checkmark.circle", text: "No pending forms from the agent.")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(forms.enumerated()), id: \.element.identity) { index, form in
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(alignment: .top, spacing: 12) {
                                itemBadge(title: form.isGlobal ? "MCP" : "Form", tint: Color.appPrimary)

                                VStack(alignment: .leading, spacing: 6) {
                                    Text(form.title.nilIfBlank ?? "Agent form")
                                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                                        .foregroundStyle(Color.appPrimary)

                                    Text(form.hasUnsupportedFields
                                        ? "Open this form to see fields OpenLens cannot safely submit."
                                        : "\(form.fields.count) field\(form.fields.count == 1 ? "" : "s") ready for review.")
                                        .font(.system(size: 13))
                                        .foregroundStyle(Color.appSecondary)
                                        .lineLimit(3)

                                    if !form.isGlobal {
                                        ownerLine(for: form.sessionID)
                                    }

                                    if form.isGlobal {
                                        Text("Workspace interaction · no chat owner")
                                            .font(.system(size: 12))
                                            .foregroundStyle(Color.appSecondary)
                                        if let directory = form.globalDirectory {
                                            Text(directory)
                                                .font(.system(size: 12, design: .monospaced))
                                                .foregroundStyle(Color.appSecondary)
                                                .lineLimit(2)
                                        }
                                    }
                                }
                            }

                            HStack(spacing: 10) {
                                actionButton(title: "Open", fill: Color.appAccent, foreground: Color.appOnAccent) {
                                    activeForm = form
                                }
                                actionButton(title: "Cancel", fill: Color.appTertiary, foreground: Color.appPrimary) {
                                    Task {
                                        await cancelForm(form)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, InboxLayout.rowPaddingHorizontal)
                        .padding(.vertical, InboxLayout.rowPaddingVertical)

                        if index < forms.count - 1 {
                            SurfaceDivider()
                        }
                    }
                }
            }
        }
    }

    private func actionButton(title: String, fill: Color, foreground: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(foreground)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(fill, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func itemBadge(title: String, tint: Color) -> some View {
        Text(title.uppercased())
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.appSurface, in: Capsule())
            .overlay(
                Capsule()
                    .stroke(tint.opacity(0.3), lineWidth: 1)
            )
    }

    private func metadataChip(text: String, monospaced: Bool) -> some View {
        Text(text)
            .font(monospaced ? .system(size: 12, weight: .medium, design: .monospaced) : .system(size: 12, weight: .medium, design: .rounded))
            .foregroundStyle(Color.appSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.appTertiary, in: Capsule())
    }

    private func emptyRow(symbol: String, text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.appSecondary)

            Text(text)
                .font(.system(size: 14))
                .foregroundStyle(Color.appSecondary)

            Spacer()
        }
        .padding(.horizontal, InboxLayout.rowPaddingHorizontal)
        .padding(.vertical, InboxLayout.rowPaddingVertical)
    }

    private func errorCard(_ message: String) -> some View {
        SurfaceCard {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.appSecondary)
                Spacer()
            }
        }
    }

    private var isInitialLoading: Bool {
        if case .loading = viewState {
            return snapshot.permissions.isEmpty && snapshot.questions.isEmpty && snapshot.forms.isEmpty
        }
        return false
    }

    private var errorMessage: String? {
        if case .error(let message) = viewState {
            return message
        }
        return nil
    }

    private func loadInbox(force: Bool = false) async {
        if !force, case .loaded = viewState {
            return
        }

        viewState = .loading
        do {
            snapshot = try await inboxService.loadInbox()
            viewState = .loaded
        } catch {
            viewState = .error(error.localizedDescription)
        }
    }

    private func respondToPermission(_ permission: OCPermissionRequest, reply: OCPermissionReply) async {
        do {
            try await inboxService.respondToPermission(permission, reply: reply)
            if chatClient.pendingPermission?.id == permission.id {
                chatClient.pendingPermission = nil
                chatClient.showPermissionAlert = false
            }
            await loadInbox(force: true)
        } catch {
            viewState = .error(error.localizedDescription)
        }
    }

    private func submitQuestion(_ question: OCQuestionRequest, answers: [[String]]) async {
        do {
            try await inboxService.respondToQuestion(requestID: question.id, answers: answers)
            if chatClient.pendingQuestion?.id == question.id {
                chatClient.pendingQuestion = nil
                chatClient.showQuestionSheet = false
            }
            activeQuestion = nil
            await loadInbox(force: true)
        } catch {
            viewState = .error(error.localizedDescription)
        }
    }

    private func rejectQuestion(_ question: OCQuestionRequest) async {
        do {
            try await inboxService.rejectQuestion(requestID: question.id)
            if chatClient.pendingQuestion?.id == question.id {
                chatClient.pendingQuestion = nil
                chatClient.showQuestionSheet = false
            }
            activeQuestion = nil
            await loadInbox(force: true)
        } catch {
            viewState = .error(error.localizedDescription)
        }
    }

    private func submitForm(_ form: OCFormRequest, answer: [String: OCFormValue]) async {
        guard !isResolvingForm else { return }
        isResolvingForm = true
        formSubmissionError = nil
        defer { isResolvingForm = false }

        do {
            try await inboxService.respondToForm(form, answer: answer)
            closeResolvedForm(form)
            await loadInbox(force: true)
        } catch {
            switch OCFormReplyFailure(error) {
            case .settledElsewhere:
                closeResolvedForm(form)
                await loadInbox(force: true)
            case .invalidAnswer(let message):
                formSubmissionError = message
            case .other:
                viewState = .error(error.localizedDescription)
            }
        }
    }

    private func closeResolvedForm(_ form: OCFormRequest) {
        if chatClient.pendingForm?.id == form.id, chatClient.pendingForm?.owner == form.owner {
            chatClient.pendingForm = nil
            chatClient.showFormSheet = false
        }
        activeForm = nil
    }

    private func cancelForm(_ form: OCFormRequest) async {
        guard !isResolvingForm else { return }
        isResolvingForm = true
        defer { isResolvingForm = false }

        do {
            try await inboxService.cancelForm(form)
            if chatClient.pendingForm?.id == form.id, chatClient.pendingForm?.owner == form.owner {
                chatClient.pendingForm = nil
                chatClient.showFormSheet = false
            }
            activeForm = nil
            await loadInbox(force: true)
        } catch {
            viewState = .error(error.localizedDescription)
        }
    }
}

private struct InboxNavigationTitle: ViewModifier {
    let isEnabled: Bool

    func body(content: Content) -> some View {
        if isEnabled {
            content
                .navigationTitle("Inbox")
                .navigationBarTitleDisplayMode(.inline)
        } else {
            content
        }
    }
}
