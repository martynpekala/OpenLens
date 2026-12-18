import CoreGraphics
import Foundation

/// What the user was looking at in Review, kept outside the view so it survives the
/// phone/tablet layout switch (folding or unfolding rebuilds the view tree).
///
/// Everything is scoped to a server and a session: state saved for another server or
/// session is never applied, so a late layout change cannot show the wrong document.
@Observable
final class ReviewContinuity {
    private(set) var connectionID: String?
    private(set) var session: OCSession?
    private(set) var scopeID: String?
    private(set) var lastUpdateScopeID: String?
    private(set) var fileID: String?
    /// The diff is on screen (a sheet when narrow, the detail pane when wide) and not just auto-selected.
    private(set) var isViewingFile = false
    private var offsets: [String: CGFloat] = [:]

    /// Starts a clean slate unless `connectionID` is the one already remembered.
    func bind(connectionID: String?) {
        guard connectionID != self.connectionID else { return }
        self.connectionID = connectionID
        session = nil
        scopeID = nil
        lastUpdateScopeID = nil
        fileID = nil
        isViewingFile = false
        offsets = [:]
    }

    func select(session: OCSession?) {
        guard session?.id != self.session?.id else {
            self.session = session ?? self.session
            return
        }
        self.session = session
        scopeID = nil
        lastUpdateScopeID = nil
        fileID = nil
        isViewingFile = false
        offsets = [:]
    }

    func select(scopeID: String, lastUpdateScopeID: String?) {
        guard scopeID != self.scopeID else {
            self.lastUpdateScopeID = lastUpdateScopeID
            return
        }
        self.scopeID = scopeID
        self.lastUpdateScopeID = lastUpdateScopeID
        fileID = nil
        isViewingFile = false
    }

    func select(fileID: String?, isViewing: Bool) {
        if self.fileID != fileID { self.fileID = fileID }
        isViewingFile = isViewing && fileID != nil
    }

    func closeFile() {
        isViewingFile = false
    }

    func recordOffset(_ offset: CGFloat, forFile fileID: String) {
        guard let key = offsetKey(fileID: fileID) else { return }
        offsets[key] = offset
    }

    func offset(forFile fileID: String) -> CGFloat {
        offsetKey(fileID: fileID).flatMap { offsets[$0] } ?? 0
    }

    /// The scope to restore for `sessionID`, if it is still one of `validScopeIDs`.
    func restorableScope(sessionID: String, validScopeIDs: Set<String>) -> (scopeID: String, lastUpdateScopeID: String?)? {
        guard session?.id == sessionID, let scopeID, validScopeIDs.contains(scopeID) else { return nil }
        let update = lastUpdateScopeID.flatMap { validScopeIDs.contains($0) ? $0 : nil }
        return (scopeID, update)
    }

    private func offsetKey(fileID: String) -> String? {
        guard let sessionID = session?.id, let scopeID else { return nil }
        return "\(sessionID)|\(scopeID)|\(fileID)"
    }
}
