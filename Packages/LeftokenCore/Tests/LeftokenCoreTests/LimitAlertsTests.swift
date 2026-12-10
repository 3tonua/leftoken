import Foundation
import Testing
@testable import LeftokenCore

@Suite struct LimitAlertsTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let rules = LimitAlertRules(shortThreshold: 10, weeklyThreshold: 20)

    func snapshot(_ provider: ProviderID = .claude, short: Double? = nil, weekly: Double? = nil) -> UsageSnapshot {
        var windows: [UsageWindow] = []
        if let short { windows.append(UsageWindow(kind: .fiveHour, remainingPercent: short, resetsAt: now + 4800)) }
        if let weekly { windows.append(UsageWindow(kind: .weekly, remainingPercent: weekly, resetsAt: now + 86400)) }
        return UsageSnapshot(provider: provider, windows: windows, fetchedAt: now)
    }

    @Test func firesOnceWhenCrossingThreshold() {
        var tracker = LimitAlertTracker()
        #expect(tracker.evaluate(snapshot(short: 40, weekly: 60), rules: rules).isEmpty)
        let alerts = tracker.evaluate(snapshot(short: 9.6, weekly: 60), rules: rules)
        #expect(alerts.map(\.window.kind) == [.fiveHour])
        #expect(alerts.first?.threshold == 10)
        #expect(tracker.evaluate(snapshot(short: 5, weekly: 60), rules: rules).isEmpty)
    }

    @Test func firesAtExactlyTheThreshold() {
        var tracker = LimitAlertTracker()
        #expect(tracker.evaluate(snapshot(weekly: 20), rules: rules).count == 1)
    }

    @Test func rearmsAfterReset() {
        var tracker = LimitAlertTracker()
        _ = tracker.evaluate(snapshot(short: 8), rules: rules)
        #expect(tracker.evaluate(snapshot(short: 100), rules: rules).isEmpty)
        #expect(tracker.evaluate(snapshot(short: 7), rules: rules).count == 1)
    }

    @Test func lowerThresholdFiresAgain() {
        var tracker = LimitAlertTracker()
        _ = tracker.evaluate(snapshot(short: 15), rules: LimitAlertRules(shortThreshold: 20))
        #expect(tracker.evaluate(snapshot(short: 15), rules: LimitAlertRules(shortThreshold: 20)).isEmpty)
        // Lowered to 10 while at 15: re-armed; fires when it reaches 10.
        #expect(tracker.evaluate(snapshot(short: 15), rules: LimitAlertRules(shortThreshold: 10)).isEmpty)
        #expect(tracker.evaluate(snapshot(short: 10), rules: LimitAlertRules(shortThreshold: 10)).count == 1)
    }

    @Test func offMeansNoAlerts() {
        var tracker = LimitAlertTracker()
        #expect(tracker.evaluate(snapshot(short: 1, weekly: 1), rules: LimitAlertRules()).isEmpty)
    }

    @Test func providersAreIndependent() {
        var tracker = LimitAlertTracker()
        _ = tracker.evaluate(snapshot(.claude, short: 5), rules: rules)
        #expect(tracker.evaluate(snapshot(.codex, short: 5), rules: rules).count == 1)
    }

    @Test func weeklyOnlyTool() {
        var tracker = LimitAlertTracker()
        let alerts = tracker.evaluate(snapshot(.antigravity, weekly: 12), rules: rules)
        #expect(alerts.map(\.identifier) == ["low.antigravity.weekly"])
    }

    @Test func survivesRelaunch() throws {
        var tracker = LimitAlertTracker()
        _ = tracker.evaluate(snapshot(short: 5), rules: rules)
        var restored = try JSONDecoder().decode(LimitAlertTracker.self, from: JSONEncoder().encode(tracker))
        #expect(restored.evaluate(snapshot(short: 5), rules: rules).isEmpty)
    }

    @Test func keepOnlyDropsRemovedTools() {
        var tracker = LimitAlertTracker()
        _ = tracker.evaluate(snapshot(.claude, short: 5), rules: rules)
        _ = tracker.evaluate(snapshot(.codex, short: 5), rules: rules)
        tracker.keep(only: [.codex])
        #expect(tracker.alerted.keys.sorted() == ["codex.fiveHour"])
    }

    @Test func text() {
        let alert = LimitAlert(provider: .claude,
                               window: UsageWindow(kind: .fiveHour, remainingPercent: 9.6, resetsAt: now + 4800),
                               threshold: 10)
        #expect(alert.title == "Claude: 9% of the 5-hour limit left")
        #expect(alert.body(now: now).hasPrefix("Resets in 1h 20m ("))
    }

    @Test func resetReminder() {
        #expect(ResetReminder.date(for: snapshot(short: 70), now: now) == now + 4800)
        #expect(ResetReminder.date(for: snapshot(short: 100), now: now) == nil) // unused window
        #expect(ResetReminder.date(for: snapshot(weekly: 50), now: now) == nil) // no short window
        #expect(ResetReminder.title(snapshot(short: 70)) == "Claude: 5-hour limit has reset")
    }

    @Test func weeklyResetReminder() {
        #expect(ResetReminder.date(for: snapshot(weekly: 50), short: false, now: now) != nil)
        #expect(ResetReminder.date(for: snapshot(weekly: 100), short: false, now: now) == nil) // unused window
        #expect(ResetReminder.date(for: snapshot(short: 70), short: false, now: now) == nil) // no weekly window
        #expect(ResetReminder.title(snapshot(weekly: 50), short: false) == "Claude: weekly limit has reset")
        #expect(ResetReminder.identifier(.claude) == "reset.claude")
        #expect(ResetReminder.identifier(.claude, short: false) == "reset.claude.weekly")
    }
}
