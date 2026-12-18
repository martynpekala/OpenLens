import SwiftUI

/// Shows a question drafted from selected diff lines and the session it will go to.
/// Nothing is sent from here: confirming puts the text in that session's composer.
struct AskAboutChangesSheet: View {
    struct Draft: Identifiable {
        let id = UUID()
        let session: OCSession
        var text: String
        /// Set when the text comes from selected lines, so it can become a review comment.
        var comment: CommentTarget?
    }

    struct CommentTarget: Equatable {
        let filePath: String
        let location: String
        let fingerprint: String
    }

    @State var draft: Draft
    let currentChatSessionID: String?
    let onConfirm: (String) -> Void
    var onAddComment: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var isConfirmingSwitch = false

    init(
        draft: Draft,
        currentChatSessionID: String?,
        onAddComment: ((String) -> Void)? = nil,
        onConfirm: @escaping (String) -> Void
    ) {
        _draft = State(initialValue: draft)
        self.currentChatSessionID = currentChatSessionID
        self.onAddComment = onAddComment
        self.onConfirm = onConfirm
    }

    /// Chat is showing a different conversation than the one under review.
    var switchesConversation: Bool {
        currentChatSessionID != nil && currentChatSessionID != draft.session.id
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("To") {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(draft.session.title.nilIfBlank ?? AppText.titleUntitled)
                            .font(.headline)
                        if let project = ActivityJobSummary.projectName(for: draft.session) {
                            Text(project)
                                .font(.footnote)
                                .foregroundStyle(Color.appSecondary)
                        }
                    }
                    if switchesConversation {
                        Label("Chat will switch to this conversation. Your draft in the current one is kept.", systemImage: "arrow.triangle.swap")
                            .font(.footnote)
                            .foregroundStyle(Color.appSecondary)
                    }
                }
                Section("Question") {
                    TextEditor(text: $draft.text)
                        .font(.system(size: 14, design: .monospaced))
                        .frame(minHeight: 220)
                }
            }
            .navigationTitle("Ask")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppText.cancel) { dismiss() }
                }
                if let onAddComment {
                    ToolbarItem(placement: .bottomBar) {
                        Button("Add to Review Comments", systemImage: "text.bubble") {
                            onAddComment(draft.text)
                        }
                        .disabled(draft.text.nilIfBlank == nil)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Continue in Chat") {
                        if switchesConversation {
                            isConfirmingSwitch = true
                        } else {
                            onConfirm(draft.text)
                        }
                    }
                    .disabled(draft.text.nilIfBlank == nil)
                }
            }
            .confirmationDialog("Switch Chat?", isPresented: $isConfirmingSwitch, titleVisibility: .visible) {
                Button("Switch and Add Draft") { onConfirm(draft.text) }
            } message: {
                Text("The question goes into the draft of “\(draft.session.title.nilIfBlank ?? AppText.titleUntitled)”. Nothing is sent until you send it in Chat.")
            }
        }
        .presentationDetents([.medium, .large])
    }
}
