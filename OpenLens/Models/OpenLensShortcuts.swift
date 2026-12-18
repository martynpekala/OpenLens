import AppIntents

// App Shortcuts show up in Spotlight when someone searches for OpenLens, and in Siri and the
// Shortcuts app. Shipped phrases and intent type names are a public contract: saved shortcuts
// and voice commands depend on them, so add new ones instead of renaming or removing these.

struct OpenLensShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: NewSessionIntent(),
            phrases: [
                "Start a new session in \(.applicationName)",
                "New \(.applicationName) session",
                "Create a session in \(.applicationName)"
            ],
            shortTitle: "New Session",
            systemImageName: "plus.bubble"
        )
        AppShortcut(
            intent: RunningTasksIntent(),
            phrases: [
                "What is running in \(.applicationName)",
                "Check \(.applicationName) activity"
            ],
            shortTitle: "Check Activity",
            systemImageName: "square.stack.3d.up"
        )
        AppShortcut(
            intent: OpenProjectIntent(),
            phrases: ["Open a project in \(.applicationName)"],
            shortTitle: "Open Project",
            systemImageName: "folder"
        )
    }
}

/// Asks for a name, then opens OpenLens and starts a new chat session with it in the current
/// workspace. The app creates the session once it's connected, so this also works when the
/// intent launches the app cold.
struct NewSessionIntent: AppIntent {
    static let title: LocalizedStringResource = "New Session"
    static let description = IntentDescription("Asks for a name, then opens OpenLens and starts a new chat session.")
    // The system resolves `name` before switching to the app, so the prompt appears in
    // Spotlight or Siri first.
    static var supportedModes: IntentModes { .foreground(.immediate) }

    static var parameterSummary: some ParameterSummary {
        Summary("Start a new session named \(\.$name)")
    }

    @Parameter(title: "Name", requestValueDialog: "What should the session be called?")
    var name: String

    @Dependency private var pendingActions: PendingAppActions

    func perform() async throws -> some IntentResult {
        await pendingActions.requestNewSession(title: name)
        return .result()
    }
}
