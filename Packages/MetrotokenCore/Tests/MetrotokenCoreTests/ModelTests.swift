import Foundation
import Testing
@testable import MetrotokenCore

@Suite struct UsageStatusTests {
    @Test(arguments: [
        (100.0, UsageStatus.good), (50.1, .good),
        (50.0, .warning), (20.0, .warning),
        (19.9, .critical), (0.0, .critical),
    ])
    func thresholds(remaining: Double, expected: UsageStatus) {
        #expect(UsageStatus(remainingPercent: remaining) == expected)
    }
}

@Suite struct UsageWindowTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func usedIsConvertedToRemainingAndClamped() {
        #expect(UsageWindow.used(30, kind: .fiveHour, resetsAt: nil).remainingPercent == 70)
        #expect(UsageWindow.used(130, kind: .fiveHour, resetsAt: nil).remainingPercent == 0)
        #expect(UsageWindow.used(-5, kind: .fiveHour, resetsAt: nil).remainingPercent == 100)
    }

    @Test func expectedRemainingFollowsTimeLeftInWindow() throws {
        let day: TimeInterval = 86_400
        let weekly = UsageWindow(kind: .weekly, remainingPercent: 50, resetsAt: now + 3.5 * day)
        #expect(try #require(weekly.expectedRemainingPercent(now: now)) == 50)

        let justStarted = UsageWindow(kind: .weekly, remainingPercent: 50, resetsAt: now + 7 * day)
        #expect(justStarted.expectedRemainingPercent(now: now) == 100)

        let overdue = UsageWindow(kind: .weekly, remainingPercent: 50, resetsAt: now - 60)
        #expect(overdue.expectedRemainingPercent(now: now) == 0)

        let unknown = UsageWindow(kind: .weekly, remainingPercent: 50, resetsAt: nil)
        #expect(unknown.expectedRemainingPercent(now: now) == nil)
    }

    @Test func snapshotPicksShortAndWeeklyWindows() {
        let snapshot = UsageSnapshot(provider: .claude, windows: [
            UsageWindow(kind: .weekly, remainingPercent: 40, resetsAt: nil),
            UsageWindow(kind: .fiveHour, remainingPercent: 90, resetsAt: nil),
        ])
        #expect(snapshot.shortWindow?.kind == .fiveHour)
        #expect(snapshot.weeklyWindow?.remainingPercent == 40)
    }
}

@Suite struct TimeRemainingFormatterTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    static let cases: [(TimeInterval, String)] = [
        (30, "<1m"),
        (2_700, "45m"),            // 45m
        (8_040, "2h 14m"),         // 2h 14m
        (277_140, "3d 4h"),        // 3d 4h 59m
        (-100, "<1m"),
    ]

    @Test(arguments: cases)
    func formats(interval: TimeInterval, expected: String) {
        #expect(TimeRemainingFormatter.string(until: now + interval, now: now) == expected)
    }
}

@Suite struct ResetTimeFormatterTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }
    let locale = Locale(identifier: "en_GB")
    // Wednesday 2027-01-13 09:00 UTC.
    let now = Date(timeIntervalSince1970: 1_799_830_800)

    @Test func todayShowsTimeOnly() {
        #expect(ResetTimeFormatter.string(now + 5 * 3600, now: now, calendar: calendar, locale: locale) == "14:00")
    }

    @Test func laterDayShowsWeekday() {
        #expect(ResetTimeFormatter.string(now + 3 * 86_400, now: now, calendar: calendar, locale: locale) == "Sat 09:00")
    }
}
