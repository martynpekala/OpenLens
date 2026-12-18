import ActivityKit
import SwiftUI
import WidgetKit

struct OpenLensSummaryLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: OpenLensSummaryAttributes.self) { context in
            SummaryLockScreenView(state: context.state, isStale: context.isStale)
                .widgetURL(OpenLensSummaryAttributes.activityURL)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.headline).font(.subheadline.weight(.semibold))
                }
            } compactLeading: {
                Image(systemName: context.state.waiting > 0 ? "exclamationmark.bubble" : "square.stack.3d.up")
            } compactTrailing: {
                Text("\(context.state.working + context.state.waiting)")
            } minimal: {
                Image(systemName: "square.stack.3d.up")
            }
            .widgetURL(OpenLensSummaryAttributes.activityURL)
        }
    }
}

private struct SummaryLockScreenView: View {
    let state: OpenLensSummaryAttributes.ContentState
    let isStale: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: state.waiting > 0 ? "exclamationmark.bubble.fill" : "square.stack.3d.up.fill")
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.headline).font(.subheadline.weight(.semibold))
                Text(isStale ? "Not updated since \(state.updatedAt.formatted(date: .omitted, time: .shortened))" : "Updated \(state.updatedAt.formatted(date: .omitted, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(16)
    }
}
