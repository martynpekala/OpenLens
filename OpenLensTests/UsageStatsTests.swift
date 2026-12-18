import Foundation
import Testing
@testable import OpenLens

@MainActor
struct UsageStatsTests {
    @Test func decodesServerStatsAndKeepsUnknownCostUnknown() throws {
        let json = """
        {"range":{"from":1,"to":2},"sessions":2,"subagents":1,"prompts":3,"steps":9,
         "tokens":{"input":10,"output":5,"reasoning":1,"cache":{"read":100,"write":4}},
         "cost":1.5,"activeDays":2,"streak":1,"activity":[{"date":"2026-12-01","steps":4}],
         "models":[{"model":{"id":"m","providerID":"p"},"steps":9,"tokens":{"input":10,"output":5,"reasoning":1,"cache":{"read":100,"write":4}}}]}
        """
        let stats = try JSONDecoder().decode(OCV2SessionStats.self, from: Data(json.utf8))
        #expect(stats.tokens.total == 120)
        #expect(stats.models[0].cost == nil)
        #expect(stats.models[0].id == "p/m")
    }

    @Test func periodWindowCoversWholeLocalDaysIncludingToday() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Pacific/Auckland")!
        let now = ISO8601DateFormatter().date(from: "2026-12-18T11:30:00Z")! // already 19 Dec in Auckland
        let window = UsagePeriod.week.window(now: now, calendar: calendar)
        let from = calendar.dateComponents([.year, .month, .day, .hour], from: window.from)
        let to = calendar.dateComponents([.year, .month, .day, .hour], from: window.to)
        #expect(from.day == 13 && from.hour == 0)
        #expect(to.day == 20 && to.hour == 0)
    }

    @Test func scopesWithDifferentPeriodOrTimeZoneAreDifferent() {
        let a = UsageScope(projectID: "p", period: .week, timeZoneID: "UTC", serverKey: "s")
        #expect(a != UsageScope(projectID: "p", period: .month, timeZoneID: "UTC", serverKey: "s"))
        #expect(a != UsageScope(projectID: "p", period: .week, timeZoneID: "Europe/Warsaw", serverKey: "s"))
        #expect(a != UsageScope(projectID: "q", period: .week, timeZoneID: "UTC", serverKey: "s"))
    }

    @Test func noClientFailsInsteadOfShowingZeros() async {
        let service = UsageStatsService()
        await service.load(scope: UsageScope(projectID: nil, period: .week, timeZoneID: "UTC", serverKey: "s"), client: nil)
        if case .failed = service.phase {} else if ScreenshotFixtures.isEnabled {} else { Issue.record("expected failure") }
    }
}
