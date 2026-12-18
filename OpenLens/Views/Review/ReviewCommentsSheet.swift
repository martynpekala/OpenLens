import SwiftUI

/// All comments collected for one reviewed session. They are sent together as one message.
struct ReviewCommentsSheet: View {
    let session: OCSession
    let key: ReviewCommentsStore.Key
    let currentFingerprints: [String: String]
    let send: (_ sessionID: String, _ text: String, _ messageID: String) async throws -> Void

    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var editing: ReviewCommentsStore.Comment?
    @State private var editText = ""
    @State private var isConfirmingSend = false

    private var store: ReviewCommentsStore { router.reviewComments }
    private var comments: [ReviewCommentsStore.Comment] { store.comments(for: key) }
    private var state: ReviewCommentsStore.SendState { store.sendState(for: key) }
    private var staleIDs: Set<UUID> { store.staleCommentIDs(for: key, currentFingerprints: currentFingerprints) }

    private var groups: [(path: String, comments: [ReviewCommentsStore.Comment])] {
        var order: [String] = []
        var byPath: [String: [ReviewCommentsStore.Comment]] = [:]
        for comment in comments {
            if byPath[comment.filePath] == nil { order.append(comment.filePath) }
            byPath[comment.filePath, default: []].append(comment)
        }
        return order.map { ($0, byPath[$0] ?? []) }
    }

    var body: some View {
        NavigationStack {
            List {
                statusSection
                if comments.isEmpty {
                    ContentUnavailableView(
                        "No Review Comments",
                        systemImage: "text.bubble",
                        description: Text("Select lines in a diff, then choose Ask and Add to Review Comments.")
                    )
                } else {
                    summarySection
                    ForEach(groups, id: \.path) { group in
                        Section(group.path) {
                            ForEach(group.comments) { comment in
                                commentRow(comment)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Review Comments")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppText.done) { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) { sendBar }
            .sheet(item: $editing) { comment in
                editSheet(comment)
            }
            .confirmationDialog("Send Review Comments?", isPresented: $isConfirmingSend, titleVisibility: .visible) {
                Button("Send \(comments.count) to the Agent") {
                    Task { await store.send(key, using: send) }
                }
            } message: {
                Text("One message with all comments goes to “\(session.title.nilIfBlank ?? AppText.titleUntitled)”. It is sent once and is not retried automatically.")
            }
        }
        .presentationDetents([.large])
    }

    @ViewBuilder
    private var statusSection: some View {
        switch state {
        case .failed(let message):
            Section {
                Label("Not sent: \(message). Your comments are kept.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Color.red)
            }
        case .unconfirmed(let message):
            Section {
                Label(
                    "No confirmation (\(message)). The agent may already have received this. Check the conversation before sending again. Your comments are kept.",
                    systemImage: "questionmark.circle"
                )
                .foregroundStyle(Color.orange)
            }
        case .sent:
            Section {
                Label("Sent to the agent.", systemImage: "checkmark.circle")
                    .foregroundStyle(Color.green)
            }
        case .idle, .sending:
            EmptyView()
        }
    }

    private var summarySection: some View {
        Section("Summary") {
            let fileCount = groups.count
            Text("\(comments.count) comments in \(fileCount) \(fileCount == 1 ? "file" : "files"), for “\(session.title.nilIfBlank ?? AppText.titleUntitled)”.")
                .font(.subheadline)
            if !staleIDs.isEmpty {
                Label("\(staleIDs.count) may no longer match the code. Review them before sending.", systemImage: "arrow.triangle.2.circlepath")
                    .font(.footnote)
                    .foregroundStyle(Color.orange)
            }
        }
    }

    private func commentRow(_ comment: ReviewCommentsStore.Comment) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(comment.location)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.appSecondary)
                if staleIDs.contains(comment.id) {
                    Text("Changed since")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.2), in: Capsule())
                        .foregroundStyle(Color.orange)
                }
            }
            Text(comment.body)
                .font(.system(size: 13, design: .monospaced))
                .lineLimit(8)
            if staleIDs.contains(comment.id) {
                Button("Still Applies") {
                    if let fingerprint = currentFingerprints[comment.filePath] {
                        store.markChecked(comment.id, fingerprint: fingerprint, in: key)
                    }
                }
                .font(.footnote)
                .disabled(currentFingerprints[comment.filePath] == nil)
            }
        }
        .swipeActions {
            Button(AppText.delete, role: .destructive) { store.remove(comment.id, from: key) }
            Button("Edit") {
                editText = comment.body
                editing = comment
            }
            .tint(Color.appAccent)
        }
        .contextMenu {
            Button("Edit", systemImage: "pencil") {
                editText = comment.body
                editing = comment
            }
            Button(AppText.delete, systemImage: "trash", role: .destructive) { store.remove(comment.id, from: key) }
        }
    }

    private func editSheet(_ comment: ReviewCommentsStore.Comment) -> some View {
        NavigationStack {
            TextEditor(text: $editText)
                .font(.system(size: 14, design: .monospaced))
                .padding()
                .navigationTitle("Edit Comment")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(AppText.cancel) { editing = nil }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(AppText.done) {
                            store.update(comment.id, body: editText, in: key)
                            editing = nil
                        }
                        .disabled(editText.nilIfBlank == nil)
                    }
                }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private var sendBar: some View {
        if !comments.isEmpty {
            Button {
                isConfirmingSend = true
            } label: {
                Group {
                    if state == .sending {
                        ProgressView()
                    } else {
                        Label(sendTitle, systemImage: "paperplane")
                    }
                }
                .font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.appAccent)
            .disabled(state == .sending)
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
        }
    }

    private var sendTitle: String {
        switch state {
        case .failed, .unconfirmed: "Send Again (\(comments.count))"
        default: "Send \(comments.count) Comments"
        }
    }
}
