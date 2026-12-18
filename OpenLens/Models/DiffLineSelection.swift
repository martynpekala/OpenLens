import Foundation

extension UnifiedDiffLine: Equatable {
    nonisolated static func == (lhs: UnifiedDiffLine, rhs: UnifiedDiffLine) -> Bool {
        lhs.id == rhs.id
    }
}

/// A run of lines the user picked in a diff, and the question draft built from it.
nonisolated struct DiffLineSelection: Equatable, Sendable {
    let filePath: String
    let lines: [UnifiedDiffLine]

    var addedCount: Int { lines.count { $0.kind == .added } }
    var removedCount: Int { lines.count { $0.kind == .removed } }

    /// Which side of the change the lines are on.
    enum Side: Equatable { case added, removed, mixed, context }

    var side: Side {
        switch (addedCount > 0, removedCount > 0) {
        case (true, true): .mixed
        case (true, false): .added
        case (false, true): .removed
        case (false, false): .context
        }
    }

    private static func range(_ numbers: [Int]) -> String? {
        guard let low = numbers.min(), let high = numbers.max() else { return nil }
        return low == high ? "\(low)" : "\(low)–\(high)"
    }

    var oldRange: String? { Self.range(lines.compactMap(\.oldLineNumber)) }
    var newRange: String? { Self.range(lines.compactMap(\.newLineNumber)) }

    /// Where the lines are, in words: the side of the change and its line numbers.
    var locationDescription: String {
        switch side {
        case .added:
            return "added, new lines \(newRange ?? "?")"
        case .removed:
            return "removed, old lines \(oldRange ?? "?")"
        case .mixed:
            return "changed, old lines \(oldRange ?? "?") → new lines \(newRange ?? "?")"
        case .context:
            return "unchanged, new lines \(newRange ?? "?")"
        }
    }

    /// Short label for the button that asks about the selection.
    var summary: String {
        lines.count == 1 ? "1 line" : "\(lines.count) lines"
    }

    /// An editable draft: where the lines are, the lines themselves, and room for the question.
    var draftText: String {
        let snippet = lines.map { "\($0.prefix)\($0.text)" }.joined(separator: "\n")
        return "About `\(filePath)` (\(locationDescription)):\n```diff\n\(snippet)\n```\n\n"
    }
}

/// Picks a run of lines by tapping its first and last line.
nonisolated struct DiffLinePicker: Equatable, Sendable {
    private(set) var anchorID: String?
    private(set) var selectedIDs: Set<String> = []
    private var isRangeComplete = false

    var isEmpty: Bool { selectedIDs.isEmpty }

    /// `lineIDs` are the ids of the hunk's lines in order. A range never crosses hunks.
    mutating func tap(_ id: String, in lineIDs: [String]) {
        guard lineIDs.contains(id) else { return }
        // A new gesture starts when nothing is picked, a range is finished, or the anchor is in another hunk.
        guard let anchor = anchorID, !isRangeComplete, lineIDs.contains(anchor) else {
            anchorID = id
            selectedIDs = [id]
            isRangeComplete = false
            return
        }
        if anchor == id {
            clear()
            return
        }
        guard let a = lineIDs.firstIndex(of: anchor), let b = lineIDs.firstIndex(of: id) else { return }
        selectedIDs = Set(lineIDs[min(a, b)...max(a, b)])
        isRangeComplete = true
    }

    mutating func clear() {
        anchorID = nil
        selectedIDs = []
        isRangeComplete = false
    }
}
