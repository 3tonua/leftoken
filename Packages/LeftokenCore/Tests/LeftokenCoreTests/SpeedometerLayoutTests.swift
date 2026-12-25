import Foundation
import Testing
@testable import LeftokenCore

struct SpeedometerLayoutTests {
    private func layout(_ rate: Double?, kind: WindowKind = .fiveHour, remaining: Double = 50,
                        reset: Double? = 3600, scale: SpeedometerScale = .automatic,
                        choice: NumberWindowChoice = .short, stale: Bool = false) -> SpeedometerLayout {
        let now = Date.now
        let window = UsageWindow(kind: kind, remainingPercent: remaining, resetsAt: reset.map { now + $0 })
        let snapshot = UsageSnapshot(provider: .codex, windows: [window], fetchedAt: now - 60)
        let rates = rate.map { [kind: UsageRate(value: $0, interval: 300)] } ?? [:]
        return SpeedometerLayout(snapshot: snapshot, rates: rates, choice: choice,
                                 scale: scale, hourly: 40, daily: 12, stale: stale, now: now)
    }

    @Test(arguments: 0...8)
    func positions(_ step: Int) {
        let stops: [Double] = [0, 5, 10, 15, 20, 25, 30, 40, 60]
        let fraction = Double(step) / 8
        #expect(layout(stops[step]).fraction == fraction)
        #expect(layout(stops[step], reset: 8940, scale: .adaptive).fraction == fraction)
        #expect(layout(stops[step] * 5 / 7, kind: .weekly).fraction == fraction)
        #expect(layout(Double(step) * 5, scale: .custom).fraction == fraction)
        #expect(SpeedometerLayout.dial.angle(atFraction: fraction) == 146 + Double(step) * 31)
        if step > 1 {
            let mid = (stops[step] + stops[step - 1]) / 2
            #expect(layout(mid).fraction == fraction)
            #expect(layout(mid - 0.001).fraction == fraction - 0.125)
        }
    }

    @Test func tinyUsageAndLinearCustomScale() {
        #expect(layout(0.01).fraction == 0.125)
        #expect(layout(0.01, scale: .adaptive).fraction == 0.125)
        #expect(layout(0.01, scale: .custom).fraction == 0)
        #expect(layout(2.5, scale: .custom).fraction == 0.125)
        #expect(layout(25, reset: 3540, scale: .adaptive).fraction == 0.25)
        #expect(layout(20, reset: nil, scale: .adaptive).fraction == 0.5)
    }

    @Test func scalesAndWindowFallback() {
        #expect(layout(100).fraction == 1)
        #expect(layout(25, reset: 3540, scale: .adaptive).maximum == 150)
        #expect(layout(25, reset: nil, scale: .adaptive).maximum == 60)
        #expect(layout(20, scale: .custom, choice: .weekly).fraction == 0.5)
        #expect(layout(6, kind: .weekly, scale: .custom).fraction == 0.5)
        #expect(abs(layout(0, kind: .weekly).maximum - 300.0 / 7) < 0.0001)
        #expect(layout(0, kind: .daily).maximum == 12.5)
    }

    @Test func budgetAndForecastUseSameSampleBetweenPolls() throws {
        let t = Date(timeIntervalSince1970: 1800000000)
        let window = UsageWindow(kind: .fiveHour, remainingPercent: 5, resetsAt: t + 600)
        let sample = UsageSnapshot(provider: .codex, windows: [window], fetchedAt: t)
        let rate = UsageRate(value: 40, interval: 1800)
        for seconds in [0.0, 240.0] {
            let dial = SpeedometerLayout(snapshot: sample, rates: [.fiveHour: rate], choice: .short,
                                         scale: .adaptive, hourly: 30, daily: 21, stale: false, now: t + seconds)
            let budget = try #require(dial.budget)
            #expect(budget == 30 && dial.maximum == 90)
            #expect(rate.status(budget: budget) == .critical)
            #expect(rate.projection(for: window, fetchedAt: t) == .runsOut(at: t + 450))
        }
    }

    @Test func states() {
        #expect(layout(nil, reset: nil).dimmed)
        #expect(layout(nil, reset: nil).fraction == nil)
        #expect(!layout(0).dimmed)
        #expect(layout(20, reset: 0).fraction == nil)
        #expect(!layout(20, remaining: 0, reset: 0).exhausted)
        #expect(layout(20, remaining: 0).exhausted)
        #expect(layout(20, remaining: 0).fraction == nil)
        let old = layout(15, scale: .adaptive, stale: true)
        #expect(old.dimmed)
        #expect(old.fraction != nil)
        #expect(old.budget == 180000.0 / 3660)
    }

    @Test func averageUntilRecentRateArrives() {
        let short = layout(nil, remaining: 80, reset: 14340)
        #expect(short.rate == 20)
        #expect(short.usesWindowAverage && !short.dimmed)
        #expect(layout(nil, kind: .weekly, remaining: 90, reset: 518340).rate == 10)
        #expect(layout(nil, remaining: 99, reset: 17880).rate == 60)
        #expect(layout(nil, reset: 17940).rate == nil)
        #expect(layout(nil, reset: 0).rate == nil)
        #expect(layout(nil, remaining: 0).rate == nil)
        #expect(layout(0).rate == 0)
        #expect(!layout(0).usesWindowAverage)
    }

    @Test func animation() {
        #expect(SpeedometerLayout.interpolate(from: 0, to: 1, elapsed: 0) == 0)
        #expect(SpeedometerLayout.interpolate(from: 0, to: 1, elapsed: 0.175) == 0.875)
        #expect(SpeedometerLayout.interpolate(from: 1, to: 0, elapsed: 0.36) == 0)
    }
}
