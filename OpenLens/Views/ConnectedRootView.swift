import SwiftUI

func shouldHideConnectedRootTabBar(selectedTab: AppTab, chatPath: [RouterDestination]) -> Bool {
    selectedTab == .chat && !chatPath.isEmpty
}

func shouldUseConnectedRootSidebarLayout(horizontalSizeClass: UserInterfaceSizeClass?) -> Bool {
    horizontalSizeClass == .regular
}

struct ConnectedRootView: View {
    @Bindable var chatClient: ChatClient
    let initialSessions: SessionsListView.InitialState

    @Environment(AppRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var permissionSheetDetent = PermissionRequestSheet.defaultPresentationDetent

    var body: some View {
        @Bindable var router = router

        Group {
            if shouldUseConnectedRootSidebarLayout(horizontalSizeClass: horizontalSizeClass) {
                ConnectedSidebarLayout(
                    chatClient: chatClient,
                    initialSessions: initialSessions
                )
            } else {
                TabView(selection: $router.selectedTab) {
                    Tab(value: AppTab.chat) {
                        tabNavigationView(for: .chat)
                    } label: {
                        tabLabel(for: .chat, selectedTab: router.selectedTab)
                    }
                    Tab(value: AppTab.activity) {
                        tabNavigationView(for: .activity)
                    } label: {
                        tabLabel(for: .activity, selectedTab: router.selectedTab)
                    }
                    Tab(value: AppTab.review) {
                        tabNavigationView(for: .review)
                    } label: {
                        tabLabel(for: .review, selectedTab: router.selectedTab)
                    }
                    Tab(value: AppTab.workspace) {
                        tabNavigationView(for: .workspace)
                    } label: {
                        tabLabel(for: .workspace, selectedTab: router.selectedTab)
                    }
                    if #available(anyAppleOS 27.0, *) {
                        Tab(value: AppTab.settings, role: .prominent) {
                            tabNavigationView(for: .settings)
                        } label: {
                            tabLabel(for: .settings, selectedTab: router.selectedTab)
                        }
                    } else {
                        Tab(value: AppTab.settings, role: .search) {
                            tabNavigationView(for: .settings)
                        } label: {
                            tabLabel(for: .settings, selectedTab: router.selectedTab)
                        }
                    }
                }
            }
        }
        .tint(Color.appPrimary)
        .sheet(item: permissionSheetBinding) { permission in
            PermissionRequestSheet(
                permission: permission,
                selectedDetent: $permissionSheetDetent,
                initiallyConfirmsAllowAll: ScreenshotFixtures.opensPermissionAllowAllConfirmation,
                supportsRejectionMessage: chatClient.supportsPermissionRejectionMessage
            ) { reply, message in
                await chatClient.respondToPermission(requestID: permission.id, reply: reply, message: message)
            }
            .id(permission.id)
            .presentationDetents(
                PermissionRequestSheet.presentationDetents(for: permission),
                selection: $permissionSheetDetent
            )
            .presentationBackground(Color.appBackground)
            .presentationContentInteraction(.resizes)
            .presentationDragIndicator(.visible)
            .interactiveDismissDisabled()
        }
        .onChange(of: chatClient.pendingPermission?.id) { _, _ in
            permissionSheetDetent = PermissionRequestSheet.defaultPresentationDetent
        }
        .task {
            await chatClient.recoverPendingPermission()
        }
        .task(id: chatClient.isLoading) {
            await recoverSessionStateWhileLoading()
        }
        .background { SummaryActivityDriver() }
        .background { PendingProjectOpenDriver() }
    }

    private func tabLabel(for tab: AppTab, selectedTab: AppTab) -> some View {
        Label(tab.title, systemImage: tab.icon)
            .environment(\.symbolVariants, selectedTab == tab ? .fill : .none)
    }

    private var tabBarVisibility: Visibility {
        shouldHideConnectedRootTabBar(
            selectedTab: router.selectedTab,
            chatPath: router.chatPath
        ) ? .hidden : .visible
    }

    private var permissionSheetBinding: Binding<OCPermissionRequest?> {
        Binding(
            get: {
                chatClient.showPermissionAlert ? chatClient.pendingPermission : nil
            },
            set: { permission in
                chatClient.pendingPermission = permission
                chatClient.showPermissionAlert = permission != nil
            }
        )
    }

    private func recoverSessionStateWhileLoading() async {
        guard chatClient.isLoading else { return }

        while !Task.isCancelled, chatClient.isLoading {
            await chatClient.refreshCurrentSessionStatus()
            await chatClient.recoverPendingPermission()
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    private func tabNavigationView(for tab: AppTab) -> some View {
        NavigationStack(path: pathBinding(for: tab)) {
            tabRootView(for: tab)
                .navigationDestination(for: RouterDestination.self) { destination in
                    ConnectedDestinationView(chatClient: chatClient, destination: destination)
                }
        }
        // Keep this on the tab NavigationStack so TabView reliably hides the bar when Chat pushes a session.
        .toolbar(tabBarVisibility, for: .tabBar)
    }

    private func pathBinding(for tab: AppTab) -> Binding<[RouterDestination]> {
        Binding(
            get: { router.path(for: tab) },
            set: { router.setPath($0, for: tab) }
        )
    }

    @ViewBuilder
    private func tabRootView(for tab: AppTab) -> some View {
        switch tab {
        case .chat:
            SessionsListView(
                initialState: initialSessions,
                onSelect: selectChatSession,
                onDelete: handleDeletedSession,
                newSessionModel: { await chatClient.newSessionModelPreference() }
            )
        case .activity:
            ActivityRootView(chatClient: chatClient, openSession: selectChatSession)
        case .review:
            ReviewRootView(chatClient: chatClient)
        case .workspace:
            WorkspaceRootView(chatClient: chatClient)
        case .settings:
            SettingsView()
        }
    }

    private func selectChatSession(_ session: OCSession) {
        router.selectChatSession(session)
    }

    private func handleDeletedSession(_ session: OCSession) {
        router.clearChatSession(ifMatching: session.id)
        chatClient.unloadSession(ifMatching: session.id)
    }
}

private struct ConnectedSidebarLayout: View {
    @Bindable var chatClient: ChatClient
    let initialSessions: SessionsListView.InitialState

    @Environment(AppRouter.self) private var router
    @State private var isSidebarCollapsed = ScreenshotFixtures.isEnabled
        && ProcessInfo.processInfo.arguments.contains("SCREENSHOT_SIDEBAR_COLLAPSED")
    /// Width saved per tab, as JSON in `[tab.rawValue: points]`.
    @AppStorage("connectedSidebarWidths") private var storedWidths = ""
    @State private var containerWidth: CGFloat = 0
    @State private var dragStartWidth: CGFloat?
    @State private var dragWidth: CGFloat?

    private var savedWidths: [String: Double] {
        get { (try? JSONDecoder().decode([String: Double].self, from: Data(storedWidths.utf8))) ?? [:] }
    }

    private func saveWidth(_ width: CGFloat?, for tab: AppTab) {
        var widths = savedWidths
        widths[tab.rawValue] = width.map(Double.init)
        storedWidths = (try? String(data: JSONEncoder().encode(widths), encoding: .utf8)) ?? ""
    }

    private var sidebarWidth: CGFloat {
        SidebarWidth.clamped(
            dragWidth ?? savedWidths[router.selectedTab.rawValue].map { CGFloat($0) } ?? SidebarWidth.defaultWidth,
            containerWidth: containerWidth
        )
    }

    private func setWidth(_ width: CGFloat) {
        saveWidth(SidebarWidth.clamped(width, containerWidth: containerWidth), for: router.selectedTab)
    }

    private var showsSidebar: Bool {
        shouldShowConnectedRootSidebar(isCollapsed: isSidebarCollapsed)
    }

    var body: some View {
        HStack(spacing: 0) {
            if showsSidebar {
                sidebar
                    .frame(width: sidebarWidth)
                    .transition(.move(edge: .leading))

                sidebarResizeHandle
            }

            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
            Color.appBackground
                .ignoresSafeArea()
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
    }

    /// The divider doubles as the drag handle. Buttons in its menu and VoiceOver actions do the same without dragging.
    private var sidebarResizeHandle: some View {
        Rectangle()
            .fill(Color.appSeparator)
            .frame(width: 1)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
            .ignoresSafeArea()
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStartWidth ?? sidebarWidth
                        dragStartWidth = start
                        dragWidth = SidebarWidth.clamped(start + value.translation.width, containerWidth: containerWidth)
                    }
                    .onEnded { _ in
                        if let dragWidth { setWidth(dragWidth) }
                        dragWidth = nil
                        dragStartWidth = nil
                    }
            )
            .contextMenu {
                Button("Narrow", systemImage: "arrow.left.to.line") { setWidth(SidebarWidth.narrow) }
                Button("Default", systemImage: "sidebar.leading") { setWidth(SidebarWidth.defaultWidth) }
                Button("Wide", systemImage: "arrow.right.to.line") { setWidth(SidebarWidth.wide) }
                Button("Reset Width", systemImage: "arrow.counterclockwise") { saveWidth(nil, for: router.selectedTab) }
            }
            .accessibilityElement()
            .accessibilityLabel("Sidebar width")
            .accessibilityValue("\(Int(sidebarWidth)) points")
            .accessibilityAdjustableAction { direction in
                let step: CGFloat = 40
                setWidth(sidebarWidth + (direction == .increment ? step : -step))
            }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            ConnectedSidebarNavigation(
                selectedTab: router.selectedTab,
                onSelect: { router.selectedTab = $0 }
            )

            Rectangle()
                .fill(Color.appSeparator)
                .frame(height: 1)
                .padding(.horizontal, 12)

            sidebarPanel
        }
        .background {
            Color.appSurface
                .ignoresSafeArea()
        }
    }

    /// The area under the main navigation. Chat keeps its project-grouped sessions;
    /// other tabs get their own slot here (sessions stay reachable until a tab supplies its own panel).
    @ViewBuilder
    private var sidebarPanel: some View {
        switch router.selectedTab {
        case .chat, .activity, .review, .workspace, .settings:
            SessionsListView(
                initialState: initialSessions,
                presentationStyle: .sidebar,
                selectedSessionID: router.selectedChatSessionID,
                onSelect: selectChatSession,
                onDelete: handleDeletedSession,
                newSessionModel: { await chatClient.newSessionModelPreference() }
            )
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch router.selectedTab {
        case .chat:
            // The selected chat is the detail root, so it has no back button; deeper pushes stay on the stack.
            NavigationStack(path: sidebarChatDetailPathBinding) {
                Group {
                    if case .chatSession(let session) = router.chatPath.first {
                        SessionChatDestinationView(chatClient: chatClient, session: session)
                            .id(session.id)
                            .toolbar { sidebarToggleToolbar }
                    } else {
                        ChatDetailPlaceholderView()
                            .toolbar { sidebarToggleToolbar }
                    }
                }
                .navigationDestination(for: RouterDestination.self) { destination in
                    ConnectedDestinationView(chatClient: chatClient, destination: destination)
                        .toolbar { sidebarToggleToolbar }
                }
            }
        case .activity:
            sidebarNavigationStack(for: .activity) {
                ActivityRootView(chatClient: chatClient, openSession: selectChatSession)
            }
        case .review:
            sidebarNavigationStack(for: .review) {
                ReviewRootView(chatClient: chatClient)
            }
        case .workspace:
            sidebarNavigationStack(for: .workspace) {
                WorkspaceRootView(chatClient: chatClient)
            }
        case .settings:
            sidebarNavigationStack(for: .settings) {
                SettingsSplitView()
            }
        }
    }

    @ToolbarContentBuilder
    private var sidebarToggleToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            sidebarToggleButton
        }
    }

    private var sidebarToggleButton: some View {
        Button {
            withAnimation(.snappy) {
                isSidebarCollapsed.toggle()
            }
        } label: {
            Label(
                showsSidebar ? AppText.hideSidebar : AppText.showSidebar,
                systemImage: "sidebar.leading"
            )
        }
    }

    private func sidebarNavigationStack<Root: View>(
        for tab: AppTab,
        @ViewBuilder root: () -> Root
    ) -> some View {
        NavigationStack(path: pathBinding(for: tab)) {
            root()
                .toolbar { sidebarToggleToolbar }
                .navigationDestination(for: RouterDestination.self) { destination in
                    ConnectedDestinationView(chatClient: chatClient, destination: destination)
                        .toolbar { sidebarToggleToolbar }
                }
        }
    }

    private func pathBinding(for tab: AppTab) -> Binding<[RouterDestination]> {
        Binding(
            get: { router.path(for: tab) },
            set: { router.setPath($0, for: tab) }
        )
    }

    private var sidebarChatDetailPathBinding: Binding<[RouterDestination]> {
        Binding(
            get: { sidebarChatDetailPath(chatPath: router.chatPath) },
            set: { router.chatPath = chatPath(fromSidebarDetailPath: $0, chatPath: router.chatPath) }
        )
    }

    private func selectChatSession(_ session: OCSession) {
        router.selectChatSession(session)
    }

    private func handleDeletedSession(_ session: OCSession) {
        router.clearChatSession(ifMatching: session.id)
        chatClient.unloadSession(ifMatching: session.id)
    }
}

/// The sidebar can be hidden and restored from every tab and every detail screen.
func shouldShowConnectedRootSidebar(isCollapsed: Bool) -> Bool {
    !isCollapsed
}

/// In the sidebar layout the selected chat is the detail root, so the detail stack holds only what was pushed after it.
func sidebarChatDetailPath(chatPath: [RouterDestination]) -> [RouterDestination] {
    guard case .chatSession = chatPath.first else { return chatPath }
    return Array(chatPath.dropFirst())
}

func chatPath(fromSidebarDetailPath detailPath: [RouterDestination], chatPath: [RouterDestination]) -> [RouterDestination] {
    guard let root = chatPath.first, case .chatSession = root else { return detailPath }
    return [root] + detailPath
}

private struct ConnectedSidebarNavigation: View {
    let selectedTab: AppTab
    let onSelect: (AppTab) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("OpenLens", systemImage: "circle.hexagongrid.fill")
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundStyle(Color.appPrimary)
                .padding(.horizontal, 10)
                .padding(.bottom, 10)

            ForEach(AppTab.allCases) { tab in
                Button {
                    onSelect(tab)
                } label: {
                    Label(sidebarTitle(for: tab), systemImage: tab.icon)
                        .font(.system(size: 15, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.appPrimary)
                        .symbolVariant(selectedTab == tab ? .fill : .none)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .frame(height: 42)
                        .background(
                            selectedTab == tab ? Color.appTertiary : Color.clear,
                            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selectedTab == tab ? [.isSelected] : [])
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    private func sidebarTitle(for tab: AppTab) -> String {
        tab == .chat ? "Chat" : tab.title
    }
}

private struct ConnectedDestinationView: View {
    @Bindable var chatClient: ChatClient
    let destination: RouterDestination

    @ViewBuilder
    var body: some View {
        switch destination {
        case .chatSession(let session):
            SessionChatDestinationView(chatClient: chatClient, session: session)
        case .sessionInsights(let sessionID):
            InsightsRootView(chatClient: chatClient, sessionID: sessionID)
        case .reviewMessage, .reviewFile, .workspacePath:
            EmptyView()
        }
    }
}

private struct SessionChatDestinationView: View {
    @Bindable var chatClient: ChatClient
    let session: OCSession

    private enum Phase { case loading, preview, ready }
    @State private var phase = Phase.loading

    var body: some View {
        Group {
            if phase != .loading {
                ChatView(chatClient: chatClient, initialSession: session, isOpening: phase == .preview)
                    .disabled(phase == .preview)
                    .id(session.id)
            } else {
                ProgressView()
                    .tint(Color.appSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.appBackground)
        .toolbar(.visible, for: .navigationBar)
        .onChange(of: chatClient.hasOpeningPreview) { _, available in
            if available, phase == .loading, chatClient.currentSession?.id == session.id {
                phase = .preview
            }
        }
        .task(id: session.id) {
            phase = .loading
            if chatClient.currentSession?.id != session.id {
                await chatClient.loadSession(session)
            } else {
                await chatClient.restoreProjectContext(for: session)
            }
            guard !Task.isCancelled, chatClient.currentSession?.id == session.id else { return }
            phase = .ready
        }
    }
}

private struct ChatDetailPlaceholderView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(Color.appSecondary)
                .frame(width: 72, height: 72)
                .background(Color.appTertiary, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

            VStack(spacing: 6) {
                Text(AppText.selectSessionTitle)
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.appPrimary)

                Text(AppText.selectSessionSubtitle)
                    .font(.system(size: 14, design: .rounded))
                    .foregroundStyle(Color.appSecondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.appBackground)
        .navigationBarTitleDisplayMode(.inline)
    }
}


/// Allowed sidebar widths. Both columns keep a usable minimum however the window is resized.
enum SidebarWidth {
    static let minimum: CGFloat = 260
    static let maximum: CGFloat = 480
    static let narrow: CGFloat = 260
    static let defaultWidth: CGFloat = 320
    static let wide: CGFloat = 400
    /// The detail column never gets narrower than this.
    static let minimumDetail: CGFloat = 420

    static func clamped(_ width: CGFloat, containerWidth: CGFloat) -> CGFloat {
        var upper = maximum
        if containerWidth > 0 {
            upper = min(upper, max(containerWidth - minimumDetail, minimum))
        }
        return min(max(width, minimum), upper)
    }
}


/// Wide Settings: the groups on the left, the chosen group's form on the right. The forms themselves are unchanged.
/// Narrow windows keep the single form.
struct SettingsSplitView: View {
    @Environment(AppRouter.self) private var router
    @Environment(\.connection) private var connection
    @State private var width: CGFloat = 0

    private var categories: [SettingsCategory] {
        SettingsCategory.available.filter { category in
            if category == .connection {
                switch connection.state {
                case .connected, .reconnecting, .connecting: return true
                case .disconnected, .error: return false
                }
            }
            return true
        }
    }

    var body: some View {
        Group {
            if width >= 640 {
                HStack(spacing: 0) {
                    List(categories, selection: Binding(
                        get: { router.settingsCategory },
                        set: { if let value = $0 { router.settingsCategory = value } }
                    )) { category in
                        Label(category.title, systemImage: category.icon)
                            .tag(category)
                    }
                    .listStyle(.sidebar)
                    .frame(width: 240)
                    Divider()
                    SettingsView(category: categories.contains(router.settingsCategory) ? router.settingsCategory : categories.first)
                        .id(router.settingsCategory)
                }
            } else {
                SettingsView()
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onAppear {
            if ScreenshotFixtures.isEnabled, let section = SettingsCategory.resolve(ScreenshotFixtures.settingsSection) {
                router.settingsCategory = section
            }
        }
    }
}

/// Feeds the optional summary Live Activity while the app is running and connected.
/// Nothing is sent anywhere: counts go to ActivityKit only, and only when the user has switched it on.
private struct SummaryActivityDriver: View {
    @Environment(\.backgroundJobs) private var backgroundJobs
    @Environment(\.inboxService) private var inboxService
    @Environment(\.connection) private var connection
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.savedConnections) private var savedConnections
    @AppStorage(AppPreferenceKeys.summaryLiveActivityEnabled) private var enabled = false
    @State private var controller = SummaryLiveActivityController()
    @State private var waiting = 0

    private struct Key: Equatable {
        let enabled: Bool
        let working: Int
        let waiting: Int
        let outcome: OpenLensSummaryAttributes.ContentState.Outcome?
        let connected: Bool
        let active: Bool
    }

    private var lastOutcome: OpenLensSummaryAttributes.ContentState.Outcome? {
        let latest = backgroundJobs.history.max { ($0.endedAt ?? .distantPast) < ($1.endedAt ?? .distantPast) }
        switch latest?.ending {
        case .completed?: return .completed
        case .failed?: return .failed
        default: return nil
        }
    }

    private var key: Key {
        Key(enabled: enabled, working: backgroundJobs.sessionIDsWithRunningJobs.count, waiting: waiting,
            outcome: lastOutcome, connected: connection.isConnected, active: scenePhase == .active)
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .task(id: key) {
                let current = key
                // Counts for Shortcuts are kept whether or not the Live Activity is on.
                IntentStore.saveSnapshot(IntentSnapshot(
                    working: current.working, waiting: current.waiting, updatedAt: Date(),
                    serverName: savedConnections.activeConnection?.displayName
                ))
                guard current.enabled else { await controller.end(); return }
                if !current.connected {
                    await controller.end()
                    return
                }
                await controller.update(.init(
                    working: current.working, waiting: current.waiting, lastOutcome: current.outcome, updatedAt: Date()
                ))
            }
            .task(id: enabled && scenePhase == .active) {
                guard enabled, scenePhase == .active else { return }
                while !Task.isCancelled {
                    if let snapshot = try? await inboxService.loadInbox() {
                        waiting = snapshot.pendingRequestCount
                    }
                    try? await Task.sleep(for: .seconds(30))
                }
            }
    }
}


/// Applies an "Open Project" request from Shortcuts. A project on another saved server needs that server
/// first: the app switches to it (the connection flow then reconnects) and applies the project afterwards.
private struct PendingProjectOpenDriver: View {
    @Environment(\.connection) private var connection
    @Environment(\.savedConnections) private var savedConnections
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppRouter.self) private var router
    @State private var waitingForServer: PendingProjectOpen?

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                if let pending = IntentStore.takePending() { await apply(pending) }
            }
            .task(id: connection.isConnected) {
                guard connection.isConnected, let pending = waitingForServer else { return }
                waitingForServer = nil
                await apply(pending)
            }
    }

    private func apply(_ pending: PendingProjectOpen) async {
        guard savedConnections.connections.contains(where: { $0.id == pending.connectionID }) else { return }
        if savedConnections.activeConnection?.id == pending.connectionID, connection.isConnected {
            await connection.setProjectContext(directory: pending.directory)
            router.selectedTab = .chat
        } else {
            // Different server: connect to it first, keep the request for after the connection is up.
            savedConnections.prepareSwitch(to: pending.connectionID)
            waitingForServer = pending
            connection.disconnect()
        }
    }
}
