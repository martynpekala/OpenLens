import SwiftUI

/// The reader-chosen size of chat message text, relative to the default.
/// Chat text uses fixed point sizes, so Dynamic Type alone does not reach it.
enum ChatTextScale {
    static let defaultValue = 1.0
    static let range = 0.8...1.8
    static let step = 0.1

    static func clamped(_ value: Double) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }

    static func percentLabel(_ value: Double) -> String {
        "\(Int((clamped(value) * 100).rounded()))%"
    }
}

extension EnvironmentValues {
    /// Multiplier applied to chat message text sizes.
    @Entry var chatTextScale: CGFloat = 1
}
