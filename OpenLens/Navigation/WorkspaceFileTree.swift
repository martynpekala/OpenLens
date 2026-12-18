import Foundation

/// The file browser of the wide Workspace: folders that open on demand and the content of one file.
/// It lives on `AppRouter`, so folding or unfolding the device keeps the open folders and the selected file.
/// A project switch calls `reset`, and answers that were requested before it are dropped.
@MainActor
@Observable
final class WorkspaceFileTree {
    enum FolderState: Equatable {
        case loading
        case loaded([RepositoryEntry])
        case failed(String)
    }

    enum FileState: Equatable {
        case loading
        case text(String)
        case binary
        case tooLarge(Int)
        case missing
        case failed(String)
    }

    /// Text files above this many characters are not rendered inline.
    nonisolated static let maximumCharacters = 400_000

    private(set) var folders: [String: FolderState] = [:]
    private(set) var expanded: Set<String> = []
    private(set) var selectedPath: String?
    private(set) var file: FileState?
    private(set) var rootDirectory: String?

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var fileRequest = 0
    @ObservationIgnored var listEntries: (String) async throws -> [RepositoryEntry] = { _ in [] }
    @ObservationIgnored var readFile: (String) async throws -> String = { _ in "" }

    /// Binds the tree to a project folder. Switching to a different one drops everything read before.
    func bind(directory: String?, revision: UInt) {
        let key = "\(revision)|\(directory ?? "")"
        guard key != boundKey else { return }
        boundKey = key
        reset()
        rootDirectory = directory
    }

    @ObservationIgnored private var boundKey: String?

    func reset() {
        generation += 1
        fileRequest += 1
        folders = [:]
        expanded = []
        selectedPath = nil
        file = nil
    }

    func loadRootIfNeeded() async {
        if folders[""] == nil { await load(folder: "") }
    }

    func toggle(_ folder: String) async {
        if expanded.contains(folder) {
            expanded.remove(folder)
            return
        }
        expanded.insert(folder)
        if folders[folder] == nil || isFailed(folders[folder]) { await load(folder: folder) }
    }

    func retry(folder: String) async { await load(folder: folder) }

    private func isFailed(_ state: FolderState?) -> Bool {
        if case .failed = state { return true }
        return false
    }

    private func load(folder: String) async {
        let token = generation
        folders[folder] = .loading
        do {
            let entries = try await listEntries(folder)
            guard token == generation else { return }
            folders[folder] = .loaded(entries)
        } catch {
            guard token == generation else { return }
            folders[folder] = .failed(error.localizedDescription)
        }
    }

    /// Opens a file. Moving to another file keeps every open folder as it is.
    func select(_ path: String) async {
        selectedPath = path
        fileRequest += 1
        let request = fileRequest
        let token = generation
        file = .loading
        let result = await Self.readState { try await self.readFile(path) }
        guard token == generation, request == fileRequest else { return }
        file = result
    }

    nonisolated static func readState(_ read: () async throws -> String) async -> FileState {
        do {
            let text = try await read()
            return text.count > maximumCharacters ? .tooLarge(text.count) : .text(text)
        } catch {
            return state(for: error)
        }
    }

    nonisolated static func state(for error: Error) -> FileState {
        if case OpenCodeError.invalidPayload(let message) = error, message == AppText.repositoryFileNotText {
            return .binary
        }
        if case OpenCodeError.httpError(let status) = error, status == 404 { return .missing }
        return .failed(error.localizedDescription)
    }

    /// Rows to draw, in order, with their depth. Closed folders show no children.
    func visibleRows() -> [Row] {
        var rows: [Row] = []
        func append(folder: String, depth: Int) {
            guard case .loaded(let entries)? = folders[folder] else { return }
            for entry in entries {
                rows.append(Row(entry: entry, depth: depth))
                if entry.isDirectory, expanded.contains(entry.path) {
                    if case .loaded? = folders[entry.path] {
                        append(folder: entry.path, depth: depth + 1)
                    } else {
                        rows.append(Row(entry: nil, depth: depth + 1, status: folders[entry.path], parent: entry.path))
                    }
                }
            }
        }
        append(folder: "", depth: 0)
        return rows
    }

    struct Row: Identifiable {
        let entry: RepositoryEntry?
        let depth: Int
        var status: FolderState?
        var parent: String?
        var id: String { entry?.path ?? "status-\(parent ?? "")" }
    }
}
