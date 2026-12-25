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

    let resets = ResetReminderRules(short: true, weekly: true)

    func scheduled(_ snapshot: UsageSnapshot, short: Bool = true, _ rules: ResetReminderRules? = nil) -> ResetReminder? {
        ResetReminder.scheduled(for: snapshot, short: short, rules: rules ?? resets, now: now)
    }

    @Test func resetReminder() {
        let reminder = scheduled(snapshot(short: 70))
        #expect(reminder?.date == now + 4800)
        #expect(reminder?.title == "Claude: 5-hour limit has reset")
        #expect(reminder?.identifier == "reset.claude")
        #expect(scheduled(snapshot(short: 100)) == nil) // unused window
        #expect(scheduled(snapshot(weekly: 50)) == nil) // no short window
        #expect(scheduled(snapshot(short: 70), ResetReminderRules(weekly: true)) == nil) // turned off
    }

    @Test func weeklyResetReminder() {
        let reminder = scheduled(snapshot(weekly: 50), short: false)
        #expect(reminder?.title == "Claude: weekly limit has reset")
        #expect(reminder?.identifier == "reset.claude.weekly")
        #expect(scheduled(snapshot(weekly: 100), short: false) == nil) // unused window
        #expect(scheduled(snapshot(short: 70), short: false) == nil) // no weekly window
    }

    @Test func resetReminderOnlyWhenLow() {
        let low = ResetReminderRules(short: true, weekly: true, onlyWhenLow: true)
        #expect(scheduled(snapshot(short: 21), low) == nil)
        #expect(scheduled(snapshot(short: 20), low) != nil)
    }

    @Test func resetBodyTellsTheOtherLimit() {
        #expect(scheduled(snapshot(short: 5))?.body == "The full limit is available again.")
        // The weekly time left is counted from the moment the reminder arrives.
        #expect(scheduled(snapshot(short: 5, weekly: 8.9))?.body == "Weekly limit: 8% left, resets in 22h 40m.")
        #expect(scheduled(snapshot(short: 5, weekly: 0))?.body == "Weekly limit is used up, resets in 22h 40m.")
        // By the weekly reset this 5-hour window is over, too.
        #expect(scheduled(snapshot(short: 5, weekly: 8), short: false)?.body == "The full limit is available again.")
    }

    @Test func earlyReset() {
        let early = ResetReminder.early(from: snapshot(short: 60, weekly: 8), to: snapshot(short: 60, weekly: 99), rules: resets)
        #expect(early.map(\.title) == ["Claude: weekly limit has reset early"])
        #expect(early.first?.identifier == "reset.claude.weekly.early")
        #expect(early.first?.body == "5-hour limit: 60% left, resets in 1h 20m.")
    }

    @Test func earlyResetRequiresMatchingAccountsOnTheSamePlan() {
        var old = snapshot(.antigravity, short: 10, weekly: 10)
        var new = snapshot(.antigravity, short: 97, weekly: 97)
        old.planName = "Pro"
        new.planName = "Pro"
        old.historyAccount = HistoryAccount("first")
        new.historyAccount = HistoryAccount("second")
        #expect(ResetReminder.early(from: old, to: new, rules: resets).isEmpty)
        new.historyAccount = nil
        #expect(ResetReminder.early(from: old, to: new, rules: resets).isEmpty)
        new.historyAccount = old.historyAccount
        #expect(ResetReminder.early(from: old, to: new, rules: resets).count == 2)
    }

    @Test func notAnEarlyReset() {
        func early(_ old: UsageSnapshot, _ new: UsageSnapshot) -> [ResetReminder] {
            ResetReminder.early(from: old, to: new, rules: resets)
        }
        #expect(early(snapshot(short: 50), snapshot(short: 60)).isEmpty) // a correction
        #expect(early(snapshot(short: 95), snapshot(short: 100)).isEmpty) // hardly used
        var later = snapshot(short: 100)
        later.fetchedAt = now + 4800 // on schedule
        #expect(early(snapshot(short: 5), later).isEmpty)
        var otherPlan = snapshot(short: 100)
        otherPlan.planName = "Max"
        #expect(early(snapshot(short: 5), otherPlan).isEmpty)
        #expect(ResetReminder.early(from: snapshot(short: 5), to: snapshot(short: 100), rules: .init(weekly: true)).isEmpty)
    }
}
