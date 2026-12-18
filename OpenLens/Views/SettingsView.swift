import SwiftUI
import UIKit

/// The groups of Settings, shown as a list beside the selected group on wide screens.
enum SettingsCategory: String, CaseIterable, Identifiable {
    case preferences
    case appearance
    case about
    case developer
    case connection

    var id: String { rawValue }

    var title: String {
        switch self {
        case .preferences: AppText.settingsAppPreferences
        case .appearance: AppText.appearance
        case .about: AppText.settingsAboutSupport
        case .developer: AppText.developer
        case .connection: AppText.disconnect
        }
    }

    var icon: String {
        switch self {
        case .preferences: "slider.horizontal.3"
        case .appearance: "paintpalette"
        case .about: "info.circle"
        case .developer: "wrench.and.screwdriver"
        case .connection: "bolt.horizontal"
        }
    }

    /// Categories that exist in this build. Developer is debug-only.
    static var available: [SettingsCategory] {
        #if DEBUG
        allCases
        #else
        allCases.filter { $0 != .developer }
        #endif
    }

    static func resolve(_ rawValue: String?) -> SettingsCategory? {
        rawValue.flatMap { value in available.first { $0.rawValue == value.lowercased() } }
    }
}

struct SettingsView: View {
    /// Shows only this group. `nil` shows every group in one form, as on a phone.
    var category: SettingsCategory?

    private func shows(_ candidate: SettingsCategory) -> Bool {
        category == nil || category == candidate
    }

    private let repositoryURL = URL(string: "https://github.com/martynpekala/OpenLens")!

    @Environment(\.connection) private var connection
    @Environment(\.liveActivity) private var liveActivity
    @Environment(\.requestReviewPrompt) private var requestReviewPrompt
    @Environment(\.gitHubStarsService) private var gitHubStars
    @Environment(\.whatsNewService) private var whatsNew

    @State private var showDisconnectConfirmation = false
    @State private var whatsNewPresentation: WhatsNewPresentation?

    @AppStorage(AppPreferenceKeys.showThinking) private var showThinking = true
    @AppStorage(AppPreferenceKeys.autoReconnect) private var autoReconnect = true
    @AppStorage(AppPreferenceKeys.hapticsEnabled) private var hapticsEnabled = true
    @AppStorage(AppPreferenceKeys.liveActivitiesEnabled) private var liveActivitiesEnabled = true
    @AppStorage(AppPreferenceKeys.chatTextScale) private var chatTextScale = ChatTextScale.defaultValue
    private let accentColor = AccentColorPreference.shared
    @AppStorage(FeatureFlags.debugFeaturesKey) private var debugFeaturesEnabled = FeatureFlags.debugFeaturesDefault

    private var chatTextSizeRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(AppText.settingsChatTextSize)
                Spacer()
                Text(ChatTextScale.percentLabel(chatTextScale))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Slider(value: $chatTextScale, in: ChatTextScale.range, step: ChatTextScale.step) {
                Text(AppText.settingsChatTextSize)
            } minimumValueLabel: {
                Image(systemName: "textformat.size.smaller")
            } maximumValueLabel: {
                Image(systemName: "textformat.size.larger")
            }
            .tint(Color.appUserAccent)
            .accessibilityValue(ChatTextScale.percentLabel(chatTextScale))
            Text(AppText.settingsChatTextSizePreview)
                .font(.system(size: 16 * ChatTextScale.clamped(chatTextScale)))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    var body: some View {
        Form {
            if shows(.preferences) {
            Section(AppText.settingsAppPreferences) {
                Toggle(isOn: $showThinking) {
                    preferenceLabel(AppText.showThinking, subtitle: AppText.showThinkingSubtitle, icon: "brain")
                }
                Toggle(isOn: $hapticsEnabled) {
                    preferenceLabel(AppText.settingsHaptics, subtitle: AppText.settingsHapticsSubtitle, icon: "hand.tap")
                }
                Toggle(isOn: $liveActivitiesEnabled) {
                    preferenceLabel(AppText.settingsLiveActivities, subtitle: AppText.settingsLiveActivitiesSubtitle, icon: "platter.filled.top.iphone")
                }
                Toggle(isOn: $autoReconnect) {
                    preferenceLabel(AppText.autoReconnect, subtitle: AppText.autoReconnectSubtitle, icon: "arrow.triangle.2.circlepath")
                }
            }
            .tint(Color.appUserAccent)
            }

            if shows(.appearance) {
            Section(AppText.appearance) {
                ColorPicker(
                    AppText.settingsAccentColor,
                    selection: accentColor.binding,
                    supportsOpacity: false
                )
                if accentColor.hasCustomColor {
                    Button(AppText.settingsAccentColorReset, role: .destructive) {
                        accentColor.reset()
                    }
                }
                chatTextSizeRow
            }
            }

            if shows(.about) {
            Section {
                if gitHubStars.state != .failed {
                    starGoalRow
                }
                Link(destination: repositoryURL) {
                    Label(AppText.settingsSupportGitHubCTA, systemImage: "arrow.up.right.square")
                }
                .tint(Color.appUserAccent)
                Button {
                    requestReviewPrompt()
                } label: {
                    Label(AppText.settingsSupportReviewCTA, systemImage: "star.bubble.fill")
                }
                if let release = whatsNew.latestReleaseHighlights {
                    Button {
                        whatsNewPresentation = WhatsNewPresentation(releases: [release])
                    } label: {
                        Label(AppText.whatsNewSettingsRow, systemImage: "sparkles")
                    }
                    .accessibilityIdentifier("settings.whatsNew")
                }
            } header: {
                Text(AppText.settingsAboutSupport)
            }

            Text(appVersionBuild)
            }

            #if DEBUG
            if shows(.developer) {
            Section(AppText.developer) {
                Toggle(isOn: $debugFeaturesEnabled) {
                    preferenceLabel(
                        AppText.settingsDebugFeatures,
                        subtitle: AppText.settingsDebugFeaturesSubtitle,
                        icon: "wrench.and.screwdriver"
                    )
                }

                if debugFeaturesEnabled {
                    Button {
                        liveActivity.previewLiveActivity()
                    } label: {
                        Label(AppText.settingsLiveActivityDebugTitle, systemImage: "waveform.path.ecg")
                    }
                    Button {
                        liveActivity.dismissAll()
                    } label: {
                        Label(AppText.settingsLiveActivityDismissTitle, systemImage: "xmark.circle")
                    }
                }
            }
            }
            #endif

            if showsDisconnectToolbarButton, shows(.connection) {
                Section {
                    Button(role: .destructive) {
                        showDisconnectConfirmation = true
                    } label: {
                        HStack {
                            Spacer()
                            Text(AppText.disconnect)
                            Spacer()
                        }
                    }
                    .accessibilityHint(AppText.disconnectMessage)
                    .confirmationDialog(
                        AppText.disconnect,
                        isPresented: $showDisconnectConfirmation
                    ) {
                        Button(AppText.disconnect, role: .destructive) {
                            liveActivity.dismissAll()
                            connection.manualDisconnect()
                        }
                        Button(AppText.done, role: .cancel) {}
                    } message: {
                        Text(AppText.disconnectMessage)
                    }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .onChange(of: liveActivitiesEnabled) { _, enabled in
            if !enabled {
                liveActivity.dismissAll()
            }
        }
        .task {
            await gitHubStars.refresh()
        }
        .sheet(item: $whatsNewPresentation) { presentation in
            WhatsNewView(releases: presentation.releases)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationBackground(Color.appBackground)
        }
    }

    private var starGoalRow: some View {
        let isLoaded = gitHubStars.starCount != nil
        let count = gitHubStars.starCount ?? 0

        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(AppText.settingsStarGoalTitle, systemImage: "star.fill")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(AppText.settingsStarGoalProgress(count, goal: gitHubStars.goal))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: gitHubStars.progress)
                    .tint(Color.appUserAccent)
            }
            .redacted(reason: isLoaded ? [] : .placeholder)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(AppText.settingsStarGoalTitle)
            .accessibilityValue(isLoaded ? AppText.settingsStarGoalProgress(count, goal: gitHubStars.goal) : "")

            Text(AppText.settingsStarGoalBody(goal: gitHubStars.goal))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private func preferenceLabel(_ title: String, subtitle: String, icon: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func detailRow(_ title: String, value: String) -> some View {
        LabeledContent(title) {
            Text(value)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private var showsDisconnectToolbarButton: Bool {
        switch connection.state {
        case .connected, .reconnecting, .connecting:
            true
        case .disconnected, .error:
            false
        }
    }

    private var appVersionBuild: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String

        guard let build, !build.isEmpty, build != version else {
            return version
        }
        return "Version \(version) (\(build))"
    }
}
