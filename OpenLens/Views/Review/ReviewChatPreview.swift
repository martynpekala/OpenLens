import SwiftUI

/// A read-only look at the conversation of the session under review.
/// It reads the messages directly: it never changes the active chat, its draft or what counts as read.
struct ReviewChatPreview: View {
    enum LoadState {
        case loading
        case failed(String)
        case loaded([PreviewMessage])
    }

    struct PreviewMessage: Identifiable, Equatable {
        let id: String
        let isUser: Bool
        let text: String
    }

    /// Only the most recent messages are shown; this is a glance, not the transcript.
    static let visibleMessageLimit = 30

    let session: OCSession
    let onOpenInChat: () -> Void

    @Environment(\.messagesService) private var messagesService
    @State private var state = LoadState.loading

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.title.nilIfBlank ?? AppText.titleUntitled)
                        .font(.headline)
                        .lineLimit(1)
                    Text("Preview only. Opening it in Chat is a separate step.")
                        .font(.caption)
                        .foregroundStyle(Color.appSecondary)
                }
                Spacer(minLength: 8)
                Button("Open in Chat", action: onOpenInChat)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            switch state {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ContentUnavailableView(
                    "Conversation Unavailable",
                    systemImage: "exclamationmark.bubble",
                    description: Text(message)
                )
            case .loaded(let messages) where messages.isEmpty:
                ContentUnavailableView("No Messages Yet", systemImage: "bubble.left")
            case .loaded(let messages):
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(messages) { message in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(message.isUser ? "You" : "Agent")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.appSecondary)
                                Text(message.text)
                                    .font(.subheadline)
                                    .lineLimit(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(12)
                            .background(
                                message.isUser ? Color.appTertiary : Color.appSurface,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                        }
                    }
                    .padding(16)
                }
                .defaultScrollAnchor(.bottom)
            }
        }
        .task(id: session.id) { await load() }
    }

    private func load() async {
        state = .loading
        if ScreenshotFixtures.isEnabled, let fixture = ScreenshotFixtures.reviewChatPreview {
            state = .loaded(fixture)
            return
        }
        do {
            let messages = try await messagesService.loadMessages(sessionID: session.id)
            guard !Task.isCancelled else { return }
            state = .loaded(Self.previewMessages(from: messages.map { ($0.id, $0.role == .user, $0.content) }))
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed(error.localizedDescription)
        }
    }

    /// Skips empty messages (tool-only turns) and keeps the latest ones.
    static func previewMessages(from messages: [(id: String, isUser: Bool, text: String)]) -> [PreviewMessage] {
        messages
            .compactMap { message -> PreviewMessage? in
                guard let text = message.text.nilIfBlank else { return nil }
                return PreviewMessage(id: message.id, isUser: message.isUser, text: text)
            }
            .suffix(visibleMessageLimit)
            .map { $0 }
    }
}
