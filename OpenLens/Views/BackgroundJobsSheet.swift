import SwiftUI

/// Background jobs of the open session and its child sessions, with cancel.
struct BackgroundJobsSheet: View {
    let sessionID: String
    /// Opens a subagent's child session. Nil where navigation is unavailable.
    let openChildSession: OpenChildSessionAction?

    @Environment(\.backgroundJobs) private var backgroundJobs
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(AppText.backgroundJobsTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(AppText.done) { dismiss() }
                    }
                }
                .refreshable { await backgroundJobs.refresh(sessionID: sessionID) }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private var content: some View {
        switch backgroundJobs.list(for: sessionID) {
        case .loaded(let jobs) where !jobs.isEmpty:
            List(Self.sorted(jobs)) { job in
                BackgroundJobRow(
                    job: job,
                    isCancelling: backgroundJobs.isCancelling(job.id),
                    outcome: backgroundJobs.cancelOutcome(for: job.id),
                    onCancel: {
                        Task { await backgroundJobs.cancel(jobID: job.id, sessionID: sessionID) }
                    },
                    onOpenChild: openChildSession.map { action in
                        { childSessionID in
                            dismiss()
                            action(childSessionID)
                        }
                    }
                )
            }
            .listStyle(.insetGrouped)
        case .loaded:
            ContentUnavailableView(AppText.backgroundJobsEmpty, systemImage: "checkmark.circle")
        case .failed(let message):
            ContentUnavailableView {
                Label(AppText.backgroundJobsFailed, systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button(AppText.tryAgain) {
                    Task { await backgroundJobs.refresh(sessionID: sessionID) }
                }
            }
        case .unsupported:
            ContentUnavailableView(AppText.backgroundJobsUnsupported, systemImage: "gearshape.2")
        case .loading, nil:
            ProgressView()
        }
    }

    /// Running jobs first, then the most recently started.
    private static func sorted(_ jobs: [OCV2Job]) -> [OCV2Job] {
        jobs.sorted {
            if $0.isRunning != $1.isRunning { return $0.isRunning }
            return $0.startedAt > $1.startedAt
        }
    }
}

private struct BackgroundJobRow: View {
    let job: OCV2Job
    let isCancelling: Bool
    let outcome: BackgroundJobsService.CancelOutcome?
    let onCancel: () -> Void
    let onOpenChild: ((String) -> Void)?
    @State private var isConfirmingCancel = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: Self.systemImage(for: job.kind))
                    .foregroundStyle(Color.appSecondary)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.title(for: job))
                        .font(job.kind == .shell ? .system(size: 14, design: .monospaced) : .system(size: 15, weight: .medium))
                        .lineLimit(3)
                    detailLine
                        .font(.system(size: 12))
                        .foregroundStyle(Color.appSecondary)
                }
                Spacer(minLength: 8)
                trailingControl
            }

            if let outcome {
                Text(Self.message(for: outcome))
                    .font(.system(size: 12))
                    .foregroundStyle(outcome.isFailure ? Color.appWarning : Color.appSecondary)
                    .padding(.leading, 30)
            }

            if let childSessionID = job.childSessionID, let onOpenChild {
                Button {
                    onOpenChild(childSessionID)
                } label: {
                    Label(AppText.openChildSession, systemImage: "arrow.up.right.circle")
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .padding(.leading, 30)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("background-job-\(job.id)")
    }

    private var detailLine: some View {
        let kind = Self.kindName(for: job.kind)
        let started = Date(timeIntervalSince1970: job.startedAt / 1000)
        return Group {
            if job.isRunning {
                Text("\(kind) · \(AppText.backgroundJobsRunningFor) ") + Text(started, style: .relative)
            } else {
                let status = Self.statusName(for: job.status)
                if let completedAt = job.completedAt {
                    let seconds = max(0, (completedAt - job.startedAt) / 1000)
                    Text("\(kind) · \(status) · \(Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow)))")
                } else {
                    Text("\(kind) · \(status)")
                }
            }
        }
    }

    @ViewBuilder
    private var trailingControl: some View {
        if isCancelling {
            ProgressView()
                .accessibilityLabel(AppText.backgroundJobsCancelling)
        } else if job.isRunning {
            Button(AppText.backgroundJobsCancel, role: .destructive) {
                isConfirmingCancel = true
            }
            .buttonStyle(.borderless)
            .font(.system(size: 13, weight: .semibold))
            .confirmationDialog(AppText.backgroundJobsCancelTitle, isPresented: $isConfirmingCancel, titleVisibility: .visible) {
                Button(AppText.backgroundJobsCancelConfirm, role: .destructive, action: onCancel)
            } message: {
                Text(Self.title(for: job))
            }
        }
    }

    static func title(for job: OCV2Job) -> String {
        let candidates: [String?] = switch job.kind {
        case .shell: [job.command, job.title]
        case .subagent: [job.description, job.title, job.agent]
        default: [job.title]
        }
        return candidates.compactMap { $0?.nilIfBlank }.first ?? kindName(for: job.kind)
    }

    static func systemImage(for kind: OCV2Job.Kind) -> String {
        switch kind {
        case .shell: "terminal"
        case .subagent: "person.2"
        case .image: "photo"
        case .video: "film"
        case .codeMode: "curlybraces"
        case .other: "gearshape"
        }
    }

    static func kindName(for kind: OCV2Job.Kind) -> String {
        switch kind {
        case .shell: AppText.backgroundJobKindShell
        case .subagent: AppText.backgroundJobKindSubagent
        case .image: AppText.backgroundJobKindImage
        case .video: AppText.backgroundJobKindVideo
        case .codeMode: AppText.backgroundJobKindCodeMode
        case .other(let name): name.capitalized
        }
    }

    static func statusName(for status: OCV2Job.Status) -> String {
        switch status {
        case .running: AppText.backgroundJobStatusRunning
        case .completed: AppText.backgroundJobStatusCompleted
        case .error: AppText.backgroundJobStatusError
        case .cancelled: AppText.backgroundJobStatusCancelled
        case .other(let name): name.capitalized
        }
    }

    static func message(for outcome: BackgroundJobsService.CancelOutcome) -> String {
        switch outcome {
        case .cancelled: AppText.backgroundJobsOutcomeCancelled
        case .alreadyEnded: AppText.backgroundJobsOutcomeEnded
        case .requested: AppText.backgroundJobsOutcomeRequested
        case .failed(let message): message
        }
    }
}

private extension BackgroundJobsService.CancelOutcome {
    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}
