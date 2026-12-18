import SwiftUI

/// Wide Workspace: the project's folders on the left, the selected file on the right.
struct WorkspaceFileBrowserView: View {
    let directory: String?

    @Environment(AppRouter.self) private var router
    @Environment(\.connection) private var connection
    @Environment(\.workspaceService) private var workspaceService

    private var tree: WorkspaceFileTree { router.workspaceFiles }

    var body: some View {
        HStack(spacing: 0) {
            treePane.frame(width: 320)
            Divider()
            contentPane.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: "\(connection.projectContextRevision)|\(directory ?? "")") {
            guard let directory else { return }
            tree.listEntries = { path in
                try await workspaceService.loadRepositoryEntries(at: path, in: directory)
            }
            tree.readFile = { path in
                try await workspaceService.readRepositoryFile(at: path, in: directory)
            }
            tree.bind(directory: directory, revision: connection.projectContextRevision)
            await tree.loadRootIfNeeded()
            if ScreenshotFixtures.isEnabled, tree.selectedPath == nil,
               ProcessInfo.processInfo.arguments.contains("SCREENSHOT_WORKSPACE_FILES") {
                if case .loaded(let entries)? = tree.folders[""] {
                    if let folder = entries.first(where: \.isDirectory) { await tree.toggle(folder.path) }
                    if let file = entries.first(where: { !$0.isDirectory }) { await tree.select(file.path) }
                }
            }
            if let path = tree.selectedPath, tree.file == nil { await tree.select(path) }
        }
    }

    @ViewBuilder
    private var treePane: some View {
        if directory == nil {
            ContentUnavailableView("No Project Folder", systemImage: "folder.badge.questionmark")
        } else if case .failed(let message)? = tree.folders[""] {
            ContentUnavailableView {
                Label("Files Unavailable", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { Task { await tree.retry(folder: "") } }
            }
        } else if tree.folders[""] == nil || tree.folders[""] == .loading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(tree.visibleRows()) { row in
                    rowView(row)
                        .listRowInsets(EdgeInsets(top: 4, leading: 12 + CGFloat(row.depth) * 16, bottom: 4, trailing: 12))
                }
            }
            .listStyle(.plain)
        }
    }

    @ViewBuilder
    private func rowView(_ row: WorkspaceFileTree.Row) -> some View {
        if let entry = row.entry {
            Button {
                Task {
                    if entry.isDirectory { await tree.toggle(entry.path) } else { await tree.select(entry.path) }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: entry.isDirectory
                          ? (tree.expanded.contains(entry.path) ? "chevron.down" : "chevron.right")
                          : "doc.text")
                        .font(.footnote)
                        .frame(width: 14)
                        .foregroundStyle(Color.appSecondary)
                    Text(entry.name)
                        .font(.body.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)
                .background(tree.selectedPath == entry.path ? Color.appTertiary : .clear, in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(entry.isDirectory ? "\(entry.name), folder, \(tree.expanded.contains(entry.path) ? "expanded" : "collapsed")" : entry.name)
        } else if let parent = row.parent {
            switch row.status {
            case .failed(let message):
                HStack {
                    Text(message).font(.footnote).foregroundStyle(.red).lineLimit(2)
                    Button("Retry") { Task { await tree.retry(folder: parent) } }.font(.footnote)
                }
            default:
                ProgressView().controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private var contentPane: some View {
        if let path = tree.selectedPath {
            VStack(spacing: 0) {
                HStack {
                    Text(path).font(.footnote.monospaced()).lineLimit(1).truncationMode(.head)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                Divider()
                fileBody
            }
        } else {
            ContentUnavailableView("No File Selected", systemImage: "doc.text.magnifyingglass", description: Text("Pick a file to read it here."))
        }
    }

    @ViewBuilder
    private var fileBody: some View {
        switch tree.file {
        case nil, .loading?:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .text(let text)?:
            ScrollView([.vertical, .horizontal]) {
                Text(text)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .binary?:
            ContentUnavailableView("Not a Text File", systemImage: "doc.zipper", description: Text("This file can't be shown as text."))
        case .tooLarge(let count)?:
            ContentUnavailableView("File Too Large", systemImage: "doc.badge.ellipsis", description: Text("This file has \(count.formatted()) characters, more than can be shown here."))
        case .missing?:
            ContentUnavailableView("File Not Found", systemImage: "questionmark.folder", description: Text("It may have been deleted or moved. Refresh the folder to see what is there now."))
        case .failed(let message)?:
            ContentUnavailableView {
                Label("File Unavailable", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                if let path = tree.selectedPath {
                    Button("Try Again") { Task { await tree.select(path) } }
                }
            }
        }
    }
}
