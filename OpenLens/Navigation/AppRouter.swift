import Foundation

@Observable
final class AppRouter {
    var selectedTab: AppTab = .chat
    var chatPath: [RouterDestination] = []
    var activityPath: [RouterDestination] = []
    var reviewPath: [RouterDestination] = []
    var workspacePath: [RouterDestination] = []
    var settingsPath: [RouterDestination] = []
    let reviewContinuity = ReviewContinuity()
    let reviewComments = ReviewCommentsStore()
    let workspaceFiles = WorkspaceFileTree()
    let serverHealth = ServerHealthService()
    let usageStats = UsageStatsService()
    let visits = SessionVisitStore()
    /// The group selected in wide Settings. Setting it opens that group directly.
    var settingsCategory: SettingsCategory = .preferences

    var selectedChatSessionID: String? {
        guard let firstDestination = chatPath.first,
              case .chatSession(let session) = firstDestination else { return nil }
        return session.id
    }

    func path(for tab: AppTab) -> [RouterDestination] {
        switch tab {
        case .chat: chatPath
        case .activity: activityPath
        case .review: reviewPath
        case .workspace: workspacePath
        case .settings: settingsPath
        }
    }

    func setPath(_ path: [RouterDestination], for tab: AppTab) {
        switch tab {
        case .chat:
            chatPath = path
        case .activity:
            activityPath = path
        case .review:
            reviewPath = path
        case .workspace:
            workspacePath = path
        case .settings:
            settingsPath = path
        }
    }

    func navigate(to destination: RouterDestination, in tab: AppTab? = nil) {
        let targetTab = tab ?? selectedTab
        var path = path(for: targetTab)
        path.append(destination)
        setPath(path, for: targetTab)
        selectedTab = targetTab
    }

    func selectChatSession(_ session: OCSession) {
        chatPath = [.chatSession(session: session)]
        selectedTab = .chat
    }

    func clearChatSession(ifMatching sessionID: String) {
        guard selectedChatSessionID == sessionID else { return }
        chatPath = []
    }
}
