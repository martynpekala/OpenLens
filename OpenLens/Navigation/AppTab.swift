import SwiftUI

enum AppTab: String, CaseIterable, Identifiable {
    case chat
    case activity
    case review
    case workspace
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chat: "Sessions"
        case .activity: "Activity"
        case .review: "Review"
        case .workspace: "Workspace"
        case .settings: "Settings"
        }
    }

    var icon: String {
        switch self {
        case .chat: "message"
        case .activity: "waveform.path.ecg"
        case .review: "magnifyingglass.circle"
        case .workspace: "folder"
        case .settings: "gearshape"
        }
    }
}
