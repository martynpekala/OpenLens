import Foundation

/// `GET /api/experimental/session/stats`: the server's own aggregation of local session activity.
/// It is local accounting, not a provider invoice, and every figure is only valid for the scope it was requested with.
nonisolated struct OCV2SessionStats: Decodable, Equatable, Sendable {
    struct Range: Decodable, Equatable, Sendable { let from: Double; let to: Double }
    struct Tokens: Decodable, Equatable, Sendable {
        struct Cache: Decodable, Equatable, Sendable { let read: Double; let write: Double }
        let input: Double
        let output: Double
        let reasoning: Double
        let cache: Cache
        var total: Double { input + output + reasoning + cache.read + cache.write }
    }
    struct ModelRef: Decodable, Equatable, Sendable { let id: String; let providerID: String; let variant: String? }
    struct ModelUsage: Decodable, Equatable, Sendable, Identifiable {
        let model: ModelRef
        let steps: Int
        let tokens: Tokens
        /// Absent or null cost is unknown, never zero.
        let cost: Double?
        var id: String { "\(model.providerID)/\(model.id)\(model.variant.map { "#\($0)" } ?? "")" }
    }
    struct Activity: Decodable, Equatable, Sendable { let date: String; let steps: Int }

    let range: Range
    let sessions: Int
    let subagents: Int
    let prompts: Int
    let steps: Int
    let tokens: Tokens
    let cost: Double?
    let activeDays: Int
    let streak: Int
    let activity: [Activity]
    let models: [ModelUsage]
}

enum UsagePeriod: String, CaseIterable, Identifiable, Sendable {
    case week, month, quarter
    var id: String { rawValue }
    var days: Int { switch self { case .week: 7; case .month: 30; case .quarter: 90 } }
    var label: String { switch self { case .week: "7 days"; case .month: "30 days"; case .quarter: "90 days" } }

    /// The request window: whole calendar days in `calendar`'s time zone, ending at the end of today.
    func window(now: Date, calendar: Calendar) -> (from: Date, to: Date) {
        let startOfToday = calendar.startOfDay(for: now)
        let from = calendar.date(byAdding: .day, value: -(days - 1), to: startOfToday) ?? startOfToday
        let to = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now
        return (from, to)
    }
}

/// What a stats result was requested for. A result is only shown for the scope it belongs to.
nonisolated struct UsageScope: Hashable, Sendable {
    let projectID: String?
    let period: UsagePeriod
    let timeZoneID: String
    let serverKey: String
}

extension UsagePeriod: Hashable {}

@MainActor
@Observable
final class UsageStatsService {
    enum Phase: Equatable {
        case idle
        case loading
        case loaded(OCV2SessionStats)
        /// The server has no stats endpoint (v1, or an older v2). The per-session figures below stay available.
        case unsupported
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var scope: UsageScope?
    @ObservationIgnored private var generation = 0

    func load(scope newScope: UsageScope, client: OpenCodeClient?, now: Date = Date(), calendar: Calendar = .current) async {
        generation += 1
        let token = generation
        scope = newScope
        phase = .loading
        if ScreenshotFixtures.isEnabled {
            phase = .loaded(ScreenshotFixtures.usageStats(period: newScope.period, now: now, calendar: calendar))
            return
        }
        guard let client else { phase = .failed(OpenCodeError.notConnected.localizedDescription); return }
        var calendar = calendar
        calendar.timeZone = TimeZone(identifier: newScope.timeZoneID) ?? calendar.timeZone
        let window = newScope.period.window(now: now, calendar: calendar)
        do {
            let stats = try await client.sessionStats(
                from: window.from, to: window.to, projectID: newScope.projectID, timeZoneID: newScope.timeZoneID
            )
            guard token == generation else { return }
            phase = stats.map(Phase.loaded) ?? .unsupported
        } catch {
            guard token == generation else { return }
            phase = .failed(error.localizedDescription)
        }
    }

    func reset() {
        generation += 1
        phase = .idle
        scope = nil
    }
}
