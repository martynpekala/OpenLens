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
        case .connection: "Connection"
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
    @AppStorage(AppPreferenceKeys.summaryLiveActivityEnabled) private var summaryLiveActivityEnabled = false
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
                Toggle(isOn: $summaryLiveActivityEnabled) {
                    preferenceLabel(
                        "Activity Summary",
                        subtitle: "Shows how many sessions are working and how many decisions wait on the Lock Screen. Counts only, never prompts or paths. Updates only while the app is running.",
                        icon: "square.stack.3d.up"
                    )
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

            if shows(.connection) {
                ServerHealthSection()
            }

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


/// Connection state, version, last contact, response time and feature support for the connected server.
/// Everything shown comes from read-only requests; nothing about credentials is shown.
struct ServerHealthSection: View {
    @Environment(\.connection) private var connection
    @Environment(AppRouter.self) private var router

    private var health: ServerHealthService { router.serverHealth }

    private var serverKey: String? { connection.serverURL?.absoluteString }

    var body: some View {
        Section {
            switch connection.state {
            case .disconnected:
                row("Connection", "Not connected", tone: .secondary)
            case .connecting:
                row("Connection", "Connecting…", tone: .secondary)
            case .error(let message):
                row("Connection", message, tone: .red)
            case .connected, .reconnecting:
                content
            }
            Button {
                Task { await refresh() }
            } label: {
                HStack {
                    Label("Check Again", systemImage: "arrow.clockwise")
                    if health.isRefreshing { Spacer(); ProgressView() }
                }
            }
            .disabled(health.isRefreshing || serverKey == nil)
        } header: {
            Text("Server Health")
        } footer: {
            Text("Checked with read-only requests. Features the server does not report show as unknown.")
        }
        .task(id: serverKey) {
            health.reset()
            await refresh()
        }
    }

    @ViewBuilder
    private var content: some View {
        if connection.state == .reconnecting {
            row("Connection", "Reconnecting…", tone: .orange)
        }
        if let report = health.report(for: serverKey) {
            switch report.reachability {
            case .reachable:
                row("Connection", "Reachable", tone: .green)
            case .authorizationProblem:
                row("Connection", "Server refused the sign-in", tone: .red)
            case .unreachable(let message):
                row("Connection", "No answer: \(message)", tone: .red)
            case .failed(let message):
                row("Connection", "Unexpected answer: \(message)", tone: .orange)
            }
            if let version = report.serverVersion { row("Server version", version) }
            if let protocolVersion = report.protocolVersion { row("Protocol", protocolVersion.uppercased()) }
            if let latency = report.latency {
                row("Response time", "\(Int(latency.components.seconds * 1000 + latency.components.attoseconds / 1_000_000_000_000_000)) ms")
            }
            row("Checked", report.checkedAt.formatted(date: .omitted, time: .standard))
            ForEach(report.features) { feature in
                switch feature.support {
                case .supported: row(feature.name, "Supported", tone: .green)
                case .unsupported: row(feature.name, "Not offered by this protocol", tone: .secondary)
                case .unknown: row(feature.name, "Unknown", tone: .secondary)
                }
            }
        } else {
            row("Connection", health.isRefreshing ? "Checking…" : "Not checked yet", tone: .secondary)
        }
        if let last = connection.lastContactAt {
            row("Last contact", last.formatted(.relative(presentation: .named)))
        }
    }

    private func row(_ title: String, _ value: String, tone: Color = .primary) -> some View {
        LabeledContent(title) {
            Text(value).foregroundStyle(tone).multilineTextAlignment(.trailing)
        }
    }

    private func refresh() async {
        guard let key = serverKey else { return }
        await health.refresh(serverKey: key, client: connection.client)
    }
}
