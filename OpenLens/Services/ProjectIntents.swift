import AppIntents
import Foundation

/// One project on one saved server. The id carries both, so two projects with the same name on different
/// servers are different entities, and the title says which server each belongs to.
struct ProjectEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Project")
    static let defaultQuery = ProjectEntityQuery()

    var id: String
    var name: String
    var serverName: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(serverName)")
    }

    static let separator = "\u{1F}"

    var connectionID: String { id.components(separatedBy: Self.separator).first ?? "" }
    var directory: String { id.components(separatedBy: Self.separator).dropFirst().joined(separator: Self.separator) }

    static func make(connection: SavedConnection, directory: String) -> ProjectEntity {
        let name = URL(fileURLWithPath: directory).lastPathComponent
        return ProjectEntity(
            id: connection.id + separator + directory,
            name: name.isEmpty ? directory : name,
            serverName: connection.displayName
        )
    }
}

struct ProjectEntityQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [ProjectEntity] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [ProjectEntity] {
        let store = SavedConnectionsStore()
        return store.connections.flatMap { connection -> [ProjectEntity] in
            var directories = connection.recentProjectDirectories ?? []
            if let selected = connection.selectedProjectDirectory, !directories.contains(selected) { directories.insert(selected, at: 0) }
            return directories.map { ProjectEntity.make(connection: connection, directory: $0) }
        }
    }
}

struct RunningTasksIntent: AppIntent {
    static let title: LocalizedStringResource = "Check OpenLens Activity"
    static let description = IntentDescription("Says how many sessions are working and how many decisions wait. It reads counts only.")

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let snapshot = IntentStore.snapshot()
        return .result(value: snapshot?.working ?? 0, dialog: IntentDialog(stringLiteral: IntentStore.spokenSummary(snapshot)))
    }
}

struct OpenProjectIntent: AppIntent {
    static let title: LocalizedStringResource = "Open OpenLens Project"
    static let description = IntentDescription("Opens a project on one of your saved servers.")
    static var supportedModes: IntentModes { .foreground(.immediate) }

    @Parameter(title: "Project")
    var project: ProjectEntity

    func perform() async throws -> some IntentResult {
        IntentStore.savePending(PendingProjectOpen(connectionID: project.connectionID, directory: project.directory, requestedAt: Date()))
        return .result()
    }
}
