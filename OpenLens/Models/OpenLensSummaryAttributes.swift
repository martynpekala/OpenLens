import ActivityKit
import Foundation

/// The optional "everything at a glance" Live Activity: how many conversations are working and how many
/// decisions wait, never any prompt text, path or project name.
/// This file must be compiled into both the main app target and the widget extension target.
nonisolated struct OpenLensSummaryAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Outcome: String, Codable, Hashable {
            case completed, failed
        }

        var working: Int
        var waiting: Int
        /// The most recent job that ended while the app was watching, if any.
        var lastOutcome: Outcome?
        var updatedAt: Date
        var isDisconnected = false

        /// A line that is safe on the Lock Screen: counts only.
        var headline: String {
            if isDisconnected { return "Disconnected" }
            var parts: [String] = []
            if working > 0 { parts.append(working == 1 ? "1 session working" : "\(working) sessions working") }
            if waiting > 0 { parts.append(waiting == 1 ? "1 decision waiting" : "\(waiting) decisions waiting") }
            if parts.isEmpty {
                switch lastOutcome {
                case .completed?: return "Last job finished"
                case .failed?: return "Last job failed"
                case nil: return "Nothing running"
                }
            }
            return parts.joined(separator: " · ")
        }

        var hasContent: Bool { working > 0 || waiting > 0 || lastOutcome != nil || isDisconnected }
    }

    static let activityURL = URL(string: "openlens://activity")!

    static func isActivityLink(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "openlens" && url.host?.lowercased() == "activity"
    }
}
