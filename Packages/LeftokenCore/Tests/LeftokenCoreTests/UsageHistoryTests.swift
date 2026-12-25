import Foundation
import Testing
@testable import LeftokenCore

struct UsageHistoryTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func snapshot(_ minute: Double, _ short: Double, weekly: Double = 80,
                          plan: String = "Pro", reset: Double = 18000) -> UsageSnapshot {
        var snapshot = UsageSnapshot(provider: .codex, windows: [
            UsageWindow(kind: .fiveHour, remainingPercent: short, resetsAt: start + reset),
            UsageWindow(kind: .weekly, remainingPercent: weekly, resetsAt: start + 5 * 86400)
        ], fetchedAt: start + minute * 60, planName: plan)
        snapshot.historyAccount = HistoryAccount("test-account")
        return snapshot
    }

    @Test func shortForecastSurvivesIdleDialAndRollsForward() {
        var history = UsageHistory()
        for minute in 0...36 {
            let pair = history.record(snapshot(Double(minute), minute < 6 ? 90 : 88), pool: nil)
            if minute < 3 { #expect(pair.recent[.fiveHour] == nil) }
            if minute < 15 { #expect(pair.forecast[.fiveHour] == nil) }
            if minute == 15 {
                #expect(pair.recent[.fiveHour]?.value == 0)
                #expect(pair.forecast[.fiveHour] == UsageRate(value: 8, interval: 900))
            }
            if minute == 35 { #expect(pair.forecast[.fiveHour] == UsageRate(value: 4, interval: 1800)) }
            if minute == 36 { #expect(pair.forecast[.fiveHour] == UsageRate(value: 0, interval: 1800)) }
        }
        #expect(history.record(snapshot(46, 80), pool: nil).isEmpty)
    }

    @Test func weeklyDialAndForecastWarmUpIndependently() throws {
        var history = UsageHistory()
        _ = history.record(snapshot(0, 80, weekly: 91), pool: nil)
        let first = history.record(snapshot(59, 80, weekly: 90), pool: nil)
        #expect(first.isEmpty)
        let hour = history.record(snapshot(60, 80, weekly: 90), pool: nil)
        #expect(hour.recent[.weekly] == UsageRate(value: 24, interval: 3600))
        #expect(hour.forecast[.weekly] == nil)
        let two = history.record(snapshot(120, 80, weekly: 90), pool: nil)
        #expect(two.recent[.weekly] == UsageRate(value: 12, interval: 7200))
        #expect(two.forecast[.weekly] == nil)
        let data = try PropertyListEncoder().encode(history)
        var restored = try PropertyListDecoder().decode(UsageHistory.self, from: data)
        let three = restored.record(snapshot(180, 80, weekly: 90), pool: nil)
        #expect(three.recent[.weekly] == UsageRate(value: 0, interval: 7200))
        #expect(three.forecast[.weekly] == UsageRate(value: 8, interval: 10800))
        let afterSleep = restored.record(snapshot(400, 80, weekly: 89), pool: nil)
        #expect(afterSleep.recent[.weekly] == nil)
        #expect(afterSleep.forecast[.weekly]?.interval == 24000)
    }

    @Test func sparseForecastPrefersCloserSampleAndShorterTie() {
        var history = UsageHistory()
        for minute in [0.0, 4, 9, 14, 19, 24, 29] {
            _ = history.record(snapshot(minute, 80), pool: nil)
        }
        let tied = history.record(snapshot(32, 79), pool: nil)
        #expect(tied.forecast[.fiveHour]?.interval == 1680)
        let delayed = history.record(snapshot(35, 78), pool: nil)
        #expect(delayed.forecast[.fiveHour]?.interval == 1860)
    }

    @Test func periodLabelsRoundWithoutLosingPrecisionInHelp() {
        #expect(MeasurementPeriodFormatter.string(7187.68) == "2h")
        #expect(MeasurementPeriodFormatter.string(7187.68, precise: true) == "1h 59m 48s")
        #expect(MeasurementPeriodFormatter.string(18189) == "5h 3m")
        #expect(MeasurementPeriodFormatter.string(320) == "5m")
    }

    @Test func weeklyCorrectionDoesNotEraseLongerForecast() {
        var history = UsageHistory()
        _ = history.record(snapshot(0, 90, weekly: 95), pool: nil)
        _ = history.record(snapshot(60, 89, weekly: 90), pool: nil)
        let pair = history.record(snapshot(180, 88, weekly: 91), pool: nil)
        #expect(pair.recent[.weekly] == UsageRate(value: 0, interval: 7200))
        #expect(pair.forecast[.weekly] == UsageRate(value: 32, interval: 10800))
    }

    @Test func slidingRateAndManualRefresh() {
        var history = UsageHistory()
        #expect(history.record(snapshot(0, 80), pool: nil).isEmpty)
        #expect(history.record(snapshot(5, 77), pool: nil).recent[.fiveHour]?.value == 36)
        #expect(history.record(snapshot(10, 76), pool: nil).recent[.fiveHour]?.value == 12)
        for _ in 0..<100 { _ = history.record(snapshot(10, 76), pool: nil) }
        #expect(history.record(snapshot(15, 73), pool: nil).recent[.fiveHour]?.value == 36)
        #expect(history.record(snapshot(20, 72), pool: nil).recent[.fiveHour]?.value == 12)
    }

    @Test func warmupAndSparsePolls() {
        var history = UsageHistory()
        _ = history.record(snapshot(0, 90), pool: nil)
        #expect(history.record(snapshot(179.0 / 60, 89), pool: nil).recent[.fiveHour] == nil)
        #expect(history.record(snapshot(3, 89), pool: nil).recent[.fiveHour] == UsageRate(value: 20, interval: 180))
        #expect(history.record(snapshot(6, 88), pool: nil).recent[.fiveHour] == UsageRate(value: 20, interval: 360))
        #expect(history.record(snapshot(11.1, 87), pool: nil).recent[.fiveHour]?.interval == 306)
        #expect(history.record(snapshot(21.1, 86), pool: nil).recent[.fiveHour] == nil)
    }

    @Test func minutePollsDropOldSpending() {
        var history = UsageHistory()
        _ = history.record(snapshot(0, 90), pool: nil)
        for minute in 1...4 { _ = history.record(snapshot(Double(minute), 89), pool: nil) }
        #expect(history.record(snapshot(5, 89), pool: nil).recent[.fiveHour] == UsageRate(value: 12, interval: 300))
        #expect(history.record(snapshot(6, 89), pool: nil).recent[.fiveHour] == UsageRate(value: 0, interval: 300))
    }

    @Test func smallCorrectionPreservesAntigravityHistory() throws {
        var history = UsageHistory()
        _ = history.record(snapshot(0, 93.445295), pool: .gemini)
        _ = history.record(snapshot(5, 93.445295), pool: .gemini)
        let corrected = history.record(snapshot(10, 93.484706), pool: .gemini)
        #expect(corrected.recent[.fiveHour] == UsageRate(value: 0, interval: 300))
        let saved = try PropertyListEncoder().encode(history)
        var restored = try PropertyListDecoder().decode(UsageHistory.self, from: saved)
        let next = restored.record(snapshot(15, 92.484706), pool: .gemini)
        #expect(next.recent[.fiveHour] == UsageRate(value: 12, interval: 300))
    }

    @Test func repeatedCorrectionsAndWindowChange() {
        var history = UsageHistory()
        _ = history.record(snapshot(0, 95), pool: nil)
        _ = history.record(snapshot(5, 93), pool: nil)
        let edge = history.record(snapshot(10, 93.5), pool: nil)
        #expect(edge.recent[.fiveHour]?.value == 0)
        #expect(history.record(snapshot(11, 93.51), pool: nil).recent[.fiveHour]?.interval == 360)
        _ = history.record(snapshot(16, 93), pool: nil)
        #expect(history.record(snapshot(21, 93.01, reset: 19000), pool: nil).recent[.fiveHour] == nil)
    }

    @Test func antigravityCorrectionsPreserveBothWindows() throws {
        var history = UsageHistory()
        for minute in [0.0, 170, 175] {
            _ = history.record(snapshot(minute, 90.031636, weekly: 94.84972), pool: .gemini)
        }
        let saved = try PropertyListEncoder().encode(history)
        var restored = try PropertyListDecoder().decode(UsageHistory.self, from: saved)
        let rates = restored.record(snapshot(180, 91.298825, weekly: 95.41652), pool: .gemini)
        #expect(rates.recent[.fiveHour] == UsageRate(value: 0, interval: 300))
        #expect(rates.forecast[.weekly] == UsageRate(value: 0, interval: 10800))
        let next = restored.record(snapshot(185, 90.298825, weekly: 93.84972), pool: .gemini)
        #expect(next.recent[.fiveHour] == UsageRate(value: 12, interval: 300))
        #expect(next.forecast[.weekly]?.interval == 11100)
    }

    @Test func earlyResetUsesPreviousSampleAndLeavesOtherWindowAlone() {
        var history = UsageHistory()
        for minute in [0.0, 170, 175] {
            _ = history.record(snapshot(minute, 80, weekly: 70), pool: nil)
        }
        let rates = history.record(snapshot(180, 90, weekly: 81), pool: nil)
        #expect(rates.recent[.fiveHour] == nil)
        #expect(rates.forecast[.weekly] == UsageRate(value: 0, interval: 10800))
    }

    @Test func correctionNearScheduledResetIsNotEarly() {
        var history = UsageHistory()
        _ = history.record(snapshot(288, 80), pool: nil)
        _ = history.record(snapshot(293, 80), pool: nil)
        let rates = history.record(snapshot(298, 100), pool: nil)
        #expect(rates.recent[.fiveHour] == UsageRate(value: 0, interval: 300))
    }

    @Test func weeklyCorrectionsKeepTheBaseline() {
        var history = UsageHistory()
        _ = history.record(snapshot(0, 100, weekly: 80), pool: nil)
        _ = history.record(snapshot(90, 95, weekly: 78.75), pool: nil)
        let rates = history.record(snapshot(180, 90, weekly: 79), pool: nil)
        #expect(rates.forecast[.weekly] == UsageRate(value: 8, interval: 10800))
    }

    @Test func firstResetExcludesIdleTime() {
        var history = UsageHistory()
        for minute in stride(from: 0, through: 12, by: 3) {
            var idle = snapshot(Double(minute), 100)
            idle.windows[0].resetsAt = nil
            _ = history.record(idle, pool: nil)
        }
        let first = snapshot(15, 99, reset: 18000 + 840)
        let rates = history.record(first, pool: nil)
        #expect(rates.recent[.fiveHour] == nil)
        let dial = SpeedometerLayout(snapshot: first, rates: rates.recent, choice: .short, scale: .automatic,
                                     hourly: 30, daily: 21, stale: false, now: first.fetchedAt)
        #expect(dial.usesWindowAverage && dial.rate == 60)
        _ = history.record(snapshot(20, 98, reset: 18840), pool: nil)
        #expect(history.record(snapshot(25, 97, reset: 18840), pool: nil).recent[.fiveHour]?.value == 12)
    }

    @Test func sleepAndWeeklyLookback() {
        var history = UsageHistory()
        _ = history.record(snapshot(0, 80), pool: nil)
        _ = history.record(snapshot(5, 78), pool: nil)
        let rates = history.record(snapshot(180, 60, weekly: 77), pool: nil)
        #expect(rates.recent[.fiveHour] == nil)
        #expect(rates.forecast[.weekly]?.value == 24)
        #expect(history.record(snapshot(1440, 100, weekly: 70), pool: nil).forecast[.weekly]?.value == 10)
        #expect(history.record(snapshot(1620, 100, weekly: 65), pool: nil).forecast[.weekly]?.value == 12)
    }

    @Test func resetIsIndependent() {
        var history = UsageHistory()
        _ = history.record(snapshot(0, 80), pool: nil)
        _ = history.record(snapshot(170, 70), pool: nil)
        _ = history.record(snapshot(175, 69), pool: nil)
        let rates = history.record(snapshot(180, 100, weekly: 79, reset: 28800), pool: nil)
        #expect(rates.recent[.fiveHour] == nil)
        #expect(rates.forecast[.weekly]?.value == 8)
    }

    @Test func contextChangesAndCorrections() {
        var history = UsageHistory()
        _ = history.record(snapshot(0, 80), pool: .gemini)
        #expect(history.record(snapshot(180, 70), pool: .claudeGPT).isEmpty)
        #expect(history.record(snapshot(360, 60, plan: "Max"), pool: .claudeGPT).isEmpty)
        #expect(history.record(snapshot(540, 60, weekly: 95, plan: "Max"), pool: .claudeGPT).isEmpty)
    }

    @Test func missingAccountDoesNotReplaceVerifiedMeasurements() throws {
        var history = UsageHistory()
        for minute in [0.0, 175, 180] {
            _ = history.record(snapshot(minute, 90), pool: .gemini)
        }
        var unknown = snapshot(181, 10, weekly: 5)
        unknown.historyAccount = nil
        unknown.planName = nil
        #expect(history.record(unknown, pool: .gemini).isEmpty)
        #expect(history.canPersist)
        let saved = try PropertyListEncoder().encode(history)
        var restored = try PropertyListDecoder().decode(UsageHistory.self, from: saved)
        let rates = restored.record(snapshot(182, 89, weekly: 79), pool: .gemini)
        #expect(rates.recent[.fiveHour]?.interval == 420)
        #expect(rates.forecast[.weekly]?.interval == 10920)

        var other = snapshot(182, 89, weekly: 79)
        other.historyAccount = HistoryAccount("other")
        #expect(history.record(other, pool: .gemini).isEmpty)
    }

    @Test(arguments: [WindowKind.fiveHour, .weekly])
    func missingWindowCanResume(_ missing: WindowKind) {
        var history = UsageHistory()
        _ = history.record(snapshot(0, 90), pool: nil)
        _ = history.record(snapshot(175, 90), pool: nil)
        var partial = snapshot(179, 88, weekly: 79)
        partial.windows.removeAll { $0.kind == missing }
        let partialRates = history.record(partial, pool: nil)
        #expect(partialRates.recent[missing] == nil && partialRates.forecast[missing] == nil)
        let rates = history.record(snapshot(180, 89, weekly: 79), pool: nil)
        #expect(rates.recent[.fiveHour] == UsageRate(value: 12, interval: 300))
        #expect(rates.forecast[.weekly] == UsageRate(value: 8, interval: 10800))
    }

    @Test func missingWindowCannotBridgeGapOrReset() {
        for (minute, reset) in [(10.0, 18000.0), (5.0, 18200.0)] {
            var history = UsageHistory()
            _ = history.record(snapshot(0, 90), pool: nil)
            var partial = snapshot(2, 90)
            partial.windows.removeAll { $0.kind == .fiveHour }
            _ = history.record(partial, pool: nil)
            #expect(history.record(snapshot(minute, 89, reset: reset), pool: nil).recent[.fiveHour] == nil)
        }
    }

    @Test func forecastNeedsEnoughMeasurementsEvenWhenNeedleMoves() throws {
        for kind in [WindowKind.fiveHour, .weekly] {
            let window = UsageWindow(kind: kind, remainingPercent: 99, resetsAt: start + kind.duration)
            let early = try #require(window.averageRate(fetchedAt: start + 10))
            #expect(early.value > 0)
            #expect(early.projection(for: window, fetchedAt: start + 10) == nil)
            let minimum: Double = kind == .weekly ? 10800 : 900
            let rate = UsageRate(value: 10, interval: minimum)
            #expect(rate.projection(for: window, fetchedAt: start + minimum) != nil)
        }
    }

    @Test func budgetStatusAndProjection() throws {
        let window = UsageWindow(kind: .fiveHour, remainingPercent: 42, resetsAt: start + 8400)
        let budget = try #require(window.budget(now: start))
        #expect(budget == 18)
        #expect(window.budget(now: start + 8400) == nil)
        #expect(snapshot(0, 90).weeklyWindow?.budget(now: start) == 16)
        func rate(_ value: Double) -> UsageRate { UsageRate(value: value, interval: 1800) }
        #expect(rate(0).status(budget: budget) == .idle)
        #expect(rate(18).status(budget: budget) == .withinBudget)
        #expect(rate(22.5).status(budget: budget) == .warning)
        #expect(rate(28).status(budget: budget) == .critical)
        #expect(rate(18).projection(for: window, fetchedAt: start) == .lastsUntilReset)
        #expect(rate(28).projection(for: window, fetchedAt: start) == .runsOut(at: start + 5400))
    }

    private struct Fixture: Provider {
        let id = ProviderID.codex
        let data: UsageSnapshot
        func fetch(_ trigger: FetchTrigger) async throws -> UsageSnapshot { data }
    }

    @MainActor @Test func launchPrunesDisabledProvidersWithoutFetching() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "usageHistory.v1.codex"
        var history = UsageHistory()
        _ = history.record(snapshot(0, 90), pool: nil)
        _ = history.record(snapshot(180, 70, weekly: 78), pool: nil)
        defaults.set(try PropertyListEncoder().encode(history), forKey: key)
        _ = UsageStore(providers: [], historyDefaults: defaults, historyNow: start + 25 * 3600)
        let bytes = try #require(defaults.data(forKey: key))
        var trimmed = try PropertyListDecoder().decode(UsageHistory.self, from: bytes)
        #expect(trimmed.record(snapshot(1500, 50, weekly: 56), pool: nil).forecast[.weekly]?.value == 24)
        _ = UsageStore(providers: [], historyDefaults: defaults, historyNow: start + 28 * 3600)
        #expect(defaults.object(forKey: key) == nil)
    }

    @MainActor @Test func pollingAlsoPrunesDisabledHistory() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var history = UsageHistory()
        _ = history.record(snapshot(0, 90), pool: nil)
        let key = "usageHistory.v1.codex"
        defaults.set(try PropertyListEncoder().encode(history), forKey: key)
        let store = UsageStore(providers: [], historyDefaults: defaults, historyNow: start)
        store.pruneHistories(at: start + 86400)
        #expect(defaults.data(forKey: key) != nil)
        store.pruneHistories(at: start + 86401)
        #expect(defaults.object(forKey: key) == nil)
    }

    @MainActor @Test func unidentifiedReadingsAreSessionOnly() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var data = snapshot(0, 80)
        data.historyAccount = nil
        let store = UsageStore(providers: [Fixture(data: data)], historyDefaults: defaults)
        await store.refreshAll()
        #expect(defaults.object(forKey: "usageHistory.v1.codex") == nil)
    }

    @MainActor @Test func persistsAcrossLaunchesWithoutDemoWrites() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = UsageStore(providers: [Fixture(data: snapshot(0, 80))], historyDefaults: defaults)
        await first.refreshAll()
        first.setProviders([MockProvider(id: .codex, latency: .zero)])
        await first.refreshAll()
        #expect(first.state(for: .codex).rates[.fiveHour]?.value == 30)
        let next = UsageStore(providers: [Fixture(data: snapshot(180, 70, weekly: 78))], historyDefaults: defaults, historyNow: start + 10800)
        await next.refreshAll()
        #expect(next.state(for: .codex).forecastRates[.weekly]?.value == 16)
    }
}
