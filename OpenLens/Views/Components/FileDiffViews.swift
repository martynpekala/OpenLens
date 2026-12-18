import SwiftUI
import UIKit

/// File name above its directory, with the change balance beside the name.
/// The balance never truncates; the name and directory wrap or truncate instead.
struct FileChangeIdentityView: View {
    let file: ReviewFileChange
    var showsBalance = true
    var directoryLineLimit: Int? = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(file.fileName)
                    .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                    .foregroundStyle(Color.appPrimary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if showsBalance {
                    HStack(spacing: 6) {
                        Text("+\(file.additions)")
                            .foregroundStyle(.green)
                        Text("-\(file.deletions)")
                            .foregroundStyle(.red)
                    }
                    .font(.system(.footnote, design: .monospaced, weight: .medium))
                    .fixedSize()
                }
            }
            if let directory = file.directoryPath {
                Text(directory)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Color.appSecondary)
                    .lineLimit(directoryLineLimit)
                    .truncationMode(.head)
                    .textSelection(.enabled)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .help(file.path)
    }

    private var accessibilityLabel: String {
        var parts = [file.fileName]
        if let directory = file.directoryPath {
            parts.append("in \(directory)")
        }
        if showsBalance {
            parts.append("\(file.additions) added, \(file.deletions) removed")
        }
        return parts.joined(separator: ", ")
    }
}

struct FileChangeRow: View {
    let file: ReviewFileChange

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            FileChangeStatusBadge(status: file.status)

            VStack(alignment: .leading, spacing: 8) {
                FileChangeIdentityView(file: file)

                HStack(spacing: 12) {
                    if file.hasReadableDiff {
                        Text("Open diff")
                            .foregroundStyle(Color.appSecondary)
                    }
                }
                .font(.system(size: 12, weight: .medium, design: .rounded))
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.appSecondary)
                .padding(.top, 4)
        }
    }
}

struct FileChangeStatusBadge: View {
    let status: String

    var body: some View {
        Text(statusLabel(status))
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .foregroundStyle(statusForegroundColor(status))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(statusColor(status), in: Capsule())
    }

    private func statusForegroundColor(_ status: String) -> Color {
        switch status.uppercased() {
        case "A", "D", "R":
            .white
        default:
            Color.appOnAccent
        }
    }

    private func statusColor(_ status: String) -> Color {
        switch status.uppercased() {
        case "A": .green
        case "D": .red
        case "R": .orange
        default: Color.appAccent
        }
    }

    private func statusLabel(_ status: String) -> String {
        switch status.uppercased() {
        case "A": "ADDED"
        case "D": "DELETED"
        case "R": "RENAMED"
        default: "MODIFIED"
        }
    }
}

struct FileDiffDetailView: View {
    enum DisplayMode: String, CaseIterable, Identifiable {
        case changed = "Changed"
        case before = "Before"
        case after = "After"
        case sideBySide = "Side by Side"

        var id: String { rawValue }
    }

    let file: ReviewFileChange
    /// Embedded in a split layout: no navigation stack or Done button of its own.
    var isEmbedded = false
    /// Restores the scroll position when the view is rebuilt (for example after folding the device).
    var initialScrollOffset: CGFloat = 0
    var onScrollOffsetChange: ((CGFloat) -> Void)?
    /// When set, diff lines can be picked and a question about them started.
    var onAskAboutSelection: ((DiffLineSelection) -> Void)?
    @State private var selection: DiffLineSelection?

    @Environment(\.dismiss) private var dismiss
    @State private var displayMode: DisplayMode
    @State private var scrollPosition = ScrollPosition()
    @State private var hasRestoredScroll = false
    @State private var contentWidth: CGFloat = 0

    /// Both versions next to each other need room for two code columns.
    static let sideBySideMinimumWidth: CGFloat = 640

    init(
        file: ReviewFileChange,
        isEmbedded: Bool = false,
        initialScrollOffset: CGFloat = 0,
        onScrollOffsetChange: ((CGFloat) -> Void)? = nil,
        onAskAboutSelection: ((DiffLineSelection) -> Void)? = nil
    ) {
        self.onAskAboutSelection = onAskAboutSelection
        self.file = file
        self.isEmbedded = isEmbedded
        self.initialScrollOffset = initialScrollOffset
        self.onScrollOffsetChange = onScrollOffsetChange
        let screenshotSideBySide = ScreenshotFixtures.isEnabled
            && ProcessInfo.processInfo.arguments.contains("SCREENSHOT_REVIEW_SIDE_BY_SIDE")
            && file.supportsSideBySide
        _displayMode = State(initialValue: screenshotSideBySide ? .sideBySide : Self.preferredDisplayMode(for: file))
    }

    var body: some View {
        if isEmbedded {
            detailScroll
        } else {
            NavigationStack {
                detailScroll
                    .navigationTitle(fileTitle)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") {
                                dismiss()
                            }
                        }
                    }
            }
        }
    }

    private var detailScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerCard

                if file.hasReadableDiff {
                    if hasModePicker {
                        Picker("View", selection: Binding(get: { effectiveMode }, set: { displayMode = $0 })) {
                            ForEach(availableModes) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    content
                } else {
                    ContentUnavailableView(
                        "Preview Unavailable",
                        systemImage: "doc.questionmark",
                        description: Text("This file has no readable text diff. It may be binary or too large to show.")
                    )
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 20)
        }
        .safeAreaInset(edge: .bottom) {
            if let selection, let onAskAboutSelection {
                Button {
                    onAskAboutSelection(selection)
                } label: {
                    Label("Ask about \(selection.summary)", systemImage: "questionmark.bubble")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.appAccent)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }
        }
        .onChange(of: file) { _, _ in selection = nil }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
        .scrollPosition($scrollPosition)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, offset in
            if hasRestoredScroll { onScrollOffsetChange?(offset) }
        }
        .task {
            if initialScrollOffset > 1 {
                // Let the diff lay out before restoring the offset.
                try? await Task.sleep(for: .milliseconds(150))
                scrollPosition.scrollTo(y: initialScrollOffset)
                try? await Task.sleep(for: .milliseconds(100))
            }
            hasRestoredScroll = true
        }
        .background(Color.appBackground)
        .onChange(of: file) { oldFile, newFile in
            let modes = Self.availableModes(for: newFile, width: Self.sideBySideMinimumWidth)
            if !modes.contains(displayMode) || (!oldFile.hasReadableDiff && newFile.hasReadableDiff) {
                displayMode = Self.preferredDisplayMode(for: newFile)
            }
        }
    }

    private var headerCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    FileChangeIdentityView(file: file, showsBalance: false, directoryLineLimit: nil)

                    FileChangeStatusBadge(status: file.status)
                }

                HStack(spacing: 10) {
                    metricPill(title: "Added", value: "\(file.additions)", tint: .green)
                    metricPill(title: "Removed", value: "\(file.deletions)", tint: .red)
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch effectiveMode {
        case .sideBySide:
            SideBySideDiffView(file: file)
        case .changed:
            UnifiedDiffView(
                file: file,
                onSelectionChange: onAskAboutSelection == nil ? nil : { selection = $0 }
            )
        case .before:
            codeCard(title: "Before", text: file.beforeText ?? "No previous content.", tint: Color.red.opacity(0.08))
        case .after:
            codeCard(title: "After", text: file.afterText ?? "No current content.", tint: Color.green.opacity(0.08))
        }
    }

    private var fileTitle: String {
        file.fileName
    }

    private var availableModes: [DisplayMode] {
        Self.availableModes(for: file, width: contentWidth)
    }

    /// The mode shown. A side-by-side choice quietly falls back to the single diff while the view is too narrow
    /// and returns when it widens again.
    private var effectiveMode: DisplayMode {
        availableModes.contains(displayMode) ? displayMode : .changed
    }

    /// `width` is nil when the width is not known yet; side by side then stays hidden.
    static func availableModes(for file: ReviewFileChange, width: CGFloat? = nil) -> [DisplayMode] {
        DisplayMode.allCases.filter { mode in
            switch mode {
            case .changed:
                return file.hasReadableDiff
            case .before:
                return file.beforeText != nil
            case .after:
                return file.afterText != nil
            case .sideBySide:
                return file.supportsSideBySide && (width ?? 0) >= sideBySideMinimumWidth
            }
        }
    }

    static func preferredDisplayMode(for file: ReviewFileChange) -> DisplayMode {
        if !file.patchHunks.isEmpty {
            return .changed
        } else if file.beforeText == nil, file.afterText != nil {
            return .after
        } else if file.afterText == nil, file.beforeText != nil {
            return .before
        } else if file.hasReadableDiff {
            return .changed
        } else {
            return .after
        }
    }

    private var hasModePicker: Bool {
        availableModes.count > 1
    }

    private func metricPill(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(Color.appSecondary)
            Text(value)
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.appTertiary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func codeCard(title: String, text: String, tint: Color) -> some View {
        SurfaceCard(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.appPrimary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)

                SurfaceDivider()

                CodeListingView(text: text, tint: tint)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
            }
        }
    }
}

/// Code never wraps: every line stays on one row and the listing scrolls
/// horizontally. Rows are built lazily, so each one reserves the width of the
/// longest line (known up front, since the font is monospaced) to keep the
/// row backgrounds the same width without laying every line out first.
private enum CodeFont {
    static let size: CGFloat = 12

    static let columnWidth: CGFloat = {
        let font = UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        return ("0" as NSString).size(withAttributes: [.font: font]).width
    }()

    static func width(forColumns columns: Int) -> CGFloat {
        CGFloat(columns) * columnWidth
    }
}

private extension View {
    func unwrappedCodeLine(minWidth: CGFloat) -> some View {
        self
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .frame(minWidth: minWidth, alignment: .leading)
    }
}

private struct CodeListingView: View {
    let text: String
    let tint: Color

    var body: some View {
        // Split in `body` rather than `init`: SwiftUI skips `body` when the
        // inputs are unchanged, but `init` runs on every parent update.
        let lines = Self.makeLines(from: text)
        let codeWidth = CodeFont.width(forColumns: lines.map(\.utf16.count).max() ?? 0)

        ScrollView(.horizontal, showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(lines.indices, id: \.self) { index in
                    let line = lines[index]
                    HStack(alignment: .top, spacing: 12) {
                        Text("\(index + 1)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Color.appSecondary)
                            .frame(width: 36, alignment: .trailing)

                        Text(line.isEmpty ? " " : line)
                            .font(.system(size: CodeFont.size, design: .monospaced))
                            .foregroundStyle(Color.appPrimary)
                            .textSelection(.enabled)
                            .unwrappedCodeLine(minWidth: codeWidth)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(tint)
                    )
                }
            }
        }
    }

    private static func makeLines(from text: String) -> [String] {
        let splitLines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return splitLines.isEmpty ? [text] : splitLines
    }
}

struct UnifiedDiffView: View {
    let file: ReviewFileChange
    /// When set, lines can be picked (tap the first and last line) and the pick is reported here.
    var onSelectionChange: ((DiffLineSelection?) -> Void)?
    /// `nil` until the diff for `file` has been built.
    @State private var hunks: [UnifiedDiffHunk]?
    @State private var picker = DiffLinePicker()

    var body: some View {
        Group {
            if let hunks {
                diff(hunks)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .onChange(of: picker) { _, picker in
            guard let onSelectionChange else { return }
            guard !picker.isEmpty,
                  let lines = hunks?.lazy.map(\.lines).first(where: { $0.contains { picker.selectedIDs.contains($0.id) } }) else {
                onSelectionChange(nil)
                return
            }
            onSelectionChange(DiffLineSelection(
                filePath: file.path,
                lines: lines.filter { picker.selectedIDs.contains($0.id) }
            ))
        }
        .onChange(of: file) { _, _ in picker.clear() }
        .task(id: file) {
            // Files without a server patch fall back to an O(n·m) line diff,
            // so build it off the main thread and outside `init` (which runs
            // on every parent update) to let the sheet appear immediately.
            let file = file
            hunks = await Task.detached(priority: .userInitiated) {
                UnifiedDiffBuilder.makeHunks(file: file)
            }.value
        }
    }

    @ViewBuilder
    private func diff(_ hunks: [UnifiedDiffHunk]) -> some View {
        if hunks.isEmpty {
            SurfaceCard {
                Text("No line-level diff available for this file.")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.appSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(hunks) { hunk in
                    SurfaceCard(padding: 0) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(hunk.header)
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Color.appSecondary)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)

                            SurfaceDivider()

                            let codeWidth = CodeFont.width(forColumns: hunk.maxLineLength)

                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyVStack(alignment: .leading, spacing: 2) {
                                    let lineIDs = hunk.lines.map(\.id)
                                    ForEach(hunk.lines) { line in
                                        UnifiedDiffLineRow(
                                            line: line,
                                            codeWidth: codeWidth,
                                            isSelected: picker.selectedIDs.contains(line.id),
                                            isSelectable: onSelectionChange != nil
                                        )
                                        .onTapGesture {
                                            guard onSelectionChange != nil else { return }
                                            picker.tap(line.id, in: lineIDs)
                                        }
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 10)
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct UnifiedDiffLineRow: View {
    let line: UnifiedDiffLine
    let codeWidth: CGFloat
    var isSelected = false
    var isSelectable = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(line.prefix)
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(prefixColor)
                .frame(width: 12)

            Text(line.oldLineNumber.map(String.init) ?? "")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color.appSecondary)
                .frame(width: 38, alignment: .trailing)

            Text(line.newLineNumber.map(String.init) ?? "")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color.appSecondary)
                .frame(width: 38, alignment: .trailing)

            Text(line.text.isEmpty ? " " : line.text)
                .font(.system(size: CodeFont.size, design: .monospaced))
                .foregroundStyle(Color.appPrimary)
                .modifier(OptionalTextSelection(isEnabled: !isSelectable))
                .unwrappedCodeLine(minWidth: codeWidth)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(backgroundColor)
        )
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.appAccent, lineWidth: 2)
            }
        }
        .contentShape(Rectangle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var backgroundColor: Color {
        switch line.kind {
        case .context:
            Color.appTertiary.opacity(0.45)
        case .added:
            Color.green.opacity(0.14)
        case .removed:
            Color.red.opacity(0.14)
        }
    }

    private var prefixColor: Color {
        switch line.kind {
        case .context:
            Color.appSecondary
        case .added:
            .green
        case .removed:
            .red
        }
    }
}

private struct OptionalTextSelection: ViewModifier {
    let isEnabled: Bool

    func body(content: Content) -> some View {
        if isEnabled {
            content.textSelection(.enabled)
        } else {
            content
        }
    }
}

nonisolated struct UnifiedDiffHunk: Identifiable {
    let id: String
    let header: String
    let lines: [UnifiedDiffLine]
    /// Length of the longest line, in characters (UTF-16 units).
    let maxLineLength: Int

    init(id: String, header: String, lines: [UnifiedDiffLine]) {
        self.id = id
        self.header = header
        self.lines = lines
        self.maxLineLength = lines.map(\.text.utf16.count).max() ?? 0
    }
}

nonisolated struct UnifiedDiffLine: Identifiable {
    enum Kind {
        case context
        case added
        case removed
    }

    let id: String
    let kind: Kind
    let oldLineNumber: Int?
    let newLineNumber: Int?
    let text: String

    var prefix: String {
        switch kind {
        case .context:
            " "
        case .added:
            "+"
        case .removed:
            "-"
        }
    }
}

nonisolated enum UnifiedDiffBuilder {
    private enum DiffOperation {
        case equal(String)
        case added(String)
        case removed(String)
    }

    static func makeHunks(file: ReviewFileChange, contextSize: Int = 3) -> [UnifiedDiffHunk] {
        if !file.patchHunks.isEmpty {
            return makePatchHunks(file.patchHunks, contextSize: contextSize)
        }

        return makeHunks(before: file.beforeText, after: file.afterText, contextSize: contextSize)
    }

    static func makeHunks(before: String?, after: String?, contextSize: Int = 3) -> [UnifiedDiffHunk] {
        let operations = buildOperations(before: splitLines(before), after: splitLines(after))
        return windowedHunks(from: annotateLines(operations), idPrefix: "hunk", contextSize: contextSize)
    }

    /// Keeps only the changed lines plus `contextSize` lines around them, and
    /// starts a new hunk wherever the unchanged stretch between two changes is
    /// longer than that. Like a GitHub diff, an unchanged file yields no hunks.
    ///
    /// `fullHeader` is kept when nothing had to be trimmed, so a server patch
    /// that is already tight renders exactly as it was sent.
    private static func windowedHunks(
        from diffLines: [UnifiedDiffLine],
        idPrefix: String,
        fullHeader: String? = nil,
        contextSize: Int
    ) -> [UnifiedDiffHunk] {
        var ranges: [ClosedRange<Int>] = []

        for index in diffLines.indices where diffLines[index].kind != .context {
            let start = max(diffLines.startIndex, index - contextSize)
            let end = min(diffLines.index(before: diffLines.endIndex), index + contextSize)

            if let lastRange = ranges.last, start <= lastRange.upperBound + 1 {
                ranges[ranges.count - 1] = lastRange.lowerBound...max(lastRange.upperBound, end)
            } else {
                ranges.append(start...end)
            }
        }

        return ranges.enumerated().map { offset, range in
            let lines = Array(diffLines[range])
            let keepsFullHunk = ranges.count == 1 && lines.count == diffLines.count
            return UnifiedDiffHunk(
                id: "\(idPrefix)-\(offset)",
                header: keepsFullHunk ? fullHeader ?? makeHeader(lines) : makeHeader(lines),
                lines: lines
            )
        }
    }

    private static func makePatchHunks(_ patchHunks: [ReviewFilePatchHunk], contextSize: Int) -> [UnifiedDiffHunk] {
        patchHunks.enumerated().flatMap { offset, hunk in
            var oldLineNumber = hunk.oldStart
            var newLineNumber = hunk.newStart

            let lines = hunk.lines.enumerated().map { index, rawLine in
                let prefix = rawLine.first
                let text = prefix.map { _ in String(rawLine.dropFirst()) } ?? rawLine

                switch prefix {
                case "-":
                    defer { oldLineNumber += 1 }
                    return UnifiedDiffLine(
                        id: "patch-del-\(offset)-\(index)-\(oldLineNumber)",
                        kind: .removed,
                        oldLineNumber: lineNumberOrNil(oldLineNumber),
                        newLineNumber: nil,
                        text: text
                    )
                case "+":
                    defer { newLineNumber += 1 }
                    return UnifiedDiffLine(
                        id: "patch-add-\(offset)-\(index)-\(newLineNumber)",
                        kind: .added,
                        oldLineNumber: nil,
                        newLineNumber: lineNumberOrNil(newLineNumber),
                        text: text
                    )
                default:
                    let currentOldLine = lineNumberOrNil(oldLineNumber)
                    let currentNewLine = lineNumberOrNil(newLineNumber)
                    if prefix != "\\" {
                        oldLineNumber += 1
                        newLineNumber += 1
                    }
                    return UnifiedDiffLine(
                        id: "patch-ctx-\(offset)-\(index)-\(currentOldLine ?? 0)-\(currentNewLine ?? 0)",
                        kind: .context,
                        oldLineNumber: currentOldLine,
                        newLineNumber: currentNewLine,
                        text: prefix == "\\" ? rawLine : text
                    )
                }
            }

            // A server patch may carry far more context than is useful (up to
            // the whole file), so trim it the same way as a locally built diff.
            return windowedHunks(
                from: lines,
                idPrefix: "patch-hunk-\(offset)",
                fullHeader: "@@ -\(hunk.oldStart),\(hunk.oldLines) +\(hunk.newStart),\(hunk.newLines) @@",
                contextSize: contextSize
            )
        }
    }

    private static func lineNumberOrNil(_ value: Int) -> Int? {
        value > 0 ? value : nil
    }

    private static func splitLines(_ text: String?) -> [String] {
        guard let text else { return [] }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    private static func buildOperations(before: [String], after: [String]) -> [DiffOperation] {
        // Most edits touch a small part of a file. Matching the shared head and
        // tail directly keeps the O(n·m) table limited to the lines in between.
        let maxShared = min(before.count, after.count)
        var prefixCount = 0
        while prefixCount < maxShared, before[prefixCount] == after[prefixCount] {
            prefixCount += 1
        }
        var suffixCount = 0
        while suffixCount < maxShared - prefixCount,
              before[before.count - 1 - suffixCount] == after[after.count - 1 - suffixCount] {
            suffixCount += 1
        }

        let head = before[..<prefixCount].map(DiffOperation.equal)
        let tail = before[(before.count - suffixCount)...].map(DiffOperation.equal)
        let middle = buildOperationsWithTable(
            before: Array(before[prefixCount..<(before.count - suffixCount)]),
            after: Array(after[prefixCount..<(after.count - suffixCount)])
        )
        return head + middle + tail
    }

    private static func buildOperationsWithTable(before: [String], after: [String]) -> [DiffOperation] {
        let beforeCount = before.count
        let afterCount = after.count

        var table = Array(
            repeating: Array(repeating: 0, count: afterCount + 1),
            count: beforeCount + 1
        )

        if beforeCount > 0 && afterCount > 0 {
            for beforeIndex in stride(from: beforeCount - 1, through: 0, by: -1) {
                for afterIndex in stride(from: afterCount - 1, through: 0, by: -1) {
                    if before[beforeIndex] == after[afterIndex] {
                        table[beforeIndex][afterIndex] = table[beforeIndex + 1][afterIndex + 1] + 1
                    } else {
                        table[beforeIndex][afterIndex] = max(
                            table[beforeIndex + 1][afterIndex],
                            table[beforeIndex][afterIndex + 1]
                        )
                    }
                }
            }
        }

        var operations: [DiffOperation] = []
        var beforeIndex = 0
        var afterIndex = 0

        while beforeIndex < beforeCount, afterIndex < afterCount {
            if before[beforeIndex] == after[afterIndex] {
                operations.append(.equal(before[beforeIndex]))
                beforeIndex += 1
                afterIndex += 1
            } else if table[beforeIndex + 1][afterIndex] >= table[beforeIndex][afterIndex + 1] {
                operations.append(.removed(before[beforeIndex]))
                beforeIndex += 1
            } else {
                operations.append(.added(after[afterIndex]))
                afterIndex += 1
            }
        }

        while beforeIndex < beforeCount {
            operations.append(.removed(before[beforeIndex]))
            beforeIndex += 1
        }

        while afterIndex < afterCount {
            operations.append(.added(after[afterIndex]))
            afterIndex += 1
        }

        return operations
    }

    private static func annotateLines(_ operations: [DiffOperation]) -> [UnifiedDiffLine] {
        var oldLineNumber = 1
        var newLineNumber = 1

        return operations.enumerated().map { index, operation in
            switch operation {
            case .equal(let text):
                defer {
                    oldLineNumber += 1
                    newLineNumber += 1
                }
                return UnifiedDiffLine(
                    id: "ctx-\(index)-\(oldLineNumber)-\(newLineNumber)",
                    kind: .context,
                    oldLineNumber: oldLineNumber,
                    newLineNumber: newLineNumber,
                    text: text
                )
            case .removed(let text):
                defer { oldLineNumber += 1 }
                return UnifiedDiffLine(
                    id: "del-\(index)-\(oldLineNumber)",
                    kind: .removed,
                    oldLineNumber: oldLineNumber,
                    newLineNumber: nil,
                    text: text
                )
            case .added(let text):
                defer { newLineNumber += 1 }
                return UnifiedDiffLine(
                    id: "add-\(index)-\(newLineNumber)",
                    kind: .added,
                    oldLineNumber: nil,
                    newLineNumber: newLineNumber,
                    text: text
                )
            }
        }
    }

    private static func makeHeader(_ lines: [UnifiedDiffLine]) -> String {
        let oldNumbers = lines.compactMap(\.oldLineNumber)
        let newNumbers = lines.compactMap(\.newLineNumber)

        let oldStart = oldNumbers.first ?? max((newNumbers.first ?? 1) - 1, 0)
        let newStart = newNumbers.first ?? max((oldNumbers.first ?? 1) - 1, 0)
        let oldCount = max(oldNumbers.count, 1)
        let newCount = max(newNumbers.count, 1)

        return "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@"
    }
}


// MARK: - Side by side

/// One row of the side-by-side view. A hunk header row has neither line.
nonisolated struct SideBySideRow: Identifiable {
    let id: String
    var header: String?
    var left: UnifiedDiffLine?
    var right: UnifiedDiffLine?
}

nonisolated enum SideBySideBuilder {
    /// Context lines sit on both sides. A run of removed lines followed by added lines is paired row by row,
    /// so replaced lines face each other; whatever is left over faces an empty cell. Inserting or removing
    /// many lines therefore never shifts the matching code out of line.
    static func rows(from hunks: [UnifiedDiffHunk]) -> [SideBySideRow] {
        var rows: [SideBySideRow] = []
        for hunk in hunks {
            rows.append(SideBySideRow(id: "\(hunk.id)-header", header: hunk.header))
            var removed: [UnifiedDiffLine] = []
            var added: [UnifiedDiffLine] = []

            func flush() {
                for index in 0..<max(removed.count, added.count) {
                    let left = index < removed.count ? removed[index] : nil
                    let right = index < added.count ? added[index] : nil
                    rows.append(SideBySideRow(id: "\(left?.id ?? "-")|\(right?.id ?? "-")", left: left, right: right))
                }
                removed = []
                added = []
            }

            for line in hunk.lines {
                switch line.kind {
                case .removed:
                    // Removed lines after added ones start a new block.
                    if !added.isEmpty { flush() }
                    removed.append(line)
                case .added:
                    added.append(line)
                case .context:
                    flush()
                    rows.append(SideBySideRow(id: "ctx-\(line.id)", left: line, right: line))
                }
            }
            flush()
        }
        return rows
    }
}

extension ReviewFileChange {
    /// Both versions are known and small enough to lay out as two columns.
    var supportsSideBySide: Bool {
        guard let beforeText, let afterText else { return false }
        return beforeText.utf8.count <= 400_000 && afterText.utf8.count <= 400_000
    }
}

private struct SideBySideDiffView: View {
    let file: ReviewFileChange
    @State private var rows: [SideBySideRow]?
    @State private var codeColumns = 0

    var body: some View {
        Group {
            if let rows {
                if rows.isEmpty {
                    SurfaceCard {
                        Text("No line-level diff available for this file.")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.appSecondary)
                    }
                } else {
                    listing(rows)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .task(id: file) {
            let file = file
            let built = await Task.detached(priority: .userInitiated) { () -> ([SideBySideRow], Int) in
                let hunks = UnifiedDiffBuilder.makeHunks(file: file)
                return (SideBySideBuilder.rows(from: hunks), hunks.map(\.maxLineLength).max() ?? 0)
            }.value
            rows = built.0
            codeColumns = built.1
        }
    }

    private func listing(_ rows: [SideBySideRow]) -> some View {
        let cellWidth = 38 + 12 + CodeFont.width(forColumns: codeColumns) + 20
        return SurfaceCard(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                // One horizontal scroll for both columns and one vertical scroll (the page's), so they never drift apart.
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Before").frame(minWidth: cellWidth, maxWidth: .infinity, alignment: .leading)
                            Text("After").frame(minWidth: cellWidth, maxWidth: .infinity, alignment: .leading)
                        }
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.appPrimary)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 6)
                        ForEach(rows) { row in
                            if let header = row.header {
                                Text(header)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(Color.appSecondary)
                                    .padding(.vertical, 8)
                                    .padding(.horizontal, 10)
                            } else {
                                HStack(spacing: 6) {
                                    cell(row.left, side: .old, width: cellWidth)
                                    cell(row.right, side: .new, width: cellWidth)
                                }
                            }
                        }
                    }
                    .padding(10)
                    .frame(minWidth: 0, alignment: .leading)
                }
            }
        }
        .accessibilityLabel("Side by side comparison")
    }

    private enum Side { case old, new }

    @ViewBuilder
    private func cell(_ line: UnifiedDiffLine?, side: Side, width: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text((side == .old ? line?.oldLineNumber : line?.newLineNumber).map(String.init) ?? "")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color.appSecondary)
                .frame(width: 38, alignment: .trailing)
            Text(line.map { $0.text.isEmpty ? " " : $0.text } ?? " ")
                .font(.system(size: CodeFont.size, design: .monospaced))
                .foregroundStyle(Color.appPrimary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .frame(minWidth: width, maxWidth: .infinity, alignment: .leading)
        .background(background(for: line), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText(line, side: side))
    }

    private func background(for line: UnifiedDiffLine?) -> Color {
        switch line?.kind {
        case .removed: Color.red.opacity(0.12)
        case .added: Color.green.opacity(0.12)
        case .context: Color.clear
        case nil: Color.appSeparator.opacity(0.18)
        }
    }

    private func accessibilityText(_ line: UnifiedDiffLine?, side: Side) -> String {
        guard let line else { return side == .old ? "No line before" : "No line after" }
        let number = (side == .old ? line.oldLineNumber : line.newLineNumber).map { "line \($0), " } ?? ""
        let kind = line.kind == .removed ? "removed, " : line.kind == .added ? "added, " : ""
        return "\(side == .old ? "Before" : "After"), \(number)\(kind)\(line.text)"
    }
}
