import Foundation
import Testing
@testable import LeftokenCore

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

@Suite struct WindowResetAndProjectionTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let hour: TimeInterval = 3600

    @Test func windowPastItsResetIsFullWithUnknownNextReset() {
        let window = UsageWindow(kind: .fiveHour, remainingPercent: 3, resetsAt: now - 60)
        #expect(window.hasReset(now: now))
        #expect(window.current(now: now) == UsageWindow(kind: .fiveHour, remainingPercent: 100, resetsAt: nil))

        let live = UsageWindow(kind: .fiveHour, remainingPercent: 3, resetsAt: now + 60)
        #expect(!live.hasReset(now: now))
        #expect(live.current(now: now) == live)
        #expect(!UsageWindow(kind: .weekly, remainingPercent: 40, resetsAt: nil).hasReset(now: now))
    }

    @Test func snapshotAndRingUseTheCurrentWindows() {
        let snapshot = UsageSnapshot(provider: .claude, windows: [
            UsageWindow(kind: .fiveHour, remainingPercent: 5, resetsAt: now - hour),
            UsageWindow(kind: .weekly, remainingPercent: 40, resetsAt: now + 48 * hour),
        ], fetchedAt: now - 2 * hour)
        let current = snapshot.current(now: now)
        #expect(current.shortWindow?.remainingPercent == 100)
        #expect(current.weeklyWindow?.remainingPercent == 40)
        #expect(current.fetchedAt == snapshot.fetchedAt)

        let ring = RingLayout(snapshot: snapshot, now: now)
        #expect(ring.segments[0].fillFraction == 1)
        #expect(ring.segments[0].status == .good)
    }

    @Test func projectionExtrapolatesTheAverageRate() {
        // 2 of 5 hours gone, 60 % used: 30 %/h, so the 40 % left lasts 80 more minutes.
        let window = UsageWindow(kind: .fiveHour, remainingPercent: 40, resetsAt: now + 3 * hour)
        #expect(window.projection(now: now) == .runsOut(at: now + 80 * 60))

        // 2 of 5 hours gone, 20 % used: 10 %/h, 80 % would last 8 h, past the reset.
        let slow = UsageWindow(kind: .fiveHour, remainingPercent: 80, resetsAt: now + 3 * hour)
        #expect(slow.projection(now: now) == .lastsUntilReset)

        let unused = UsageWindow(kind: .weekly, remainingPercent: 100, resetsAt: now + 72 * hour)
        #expect(unused.projection(now: now) == .lastsUntilReset)
    }

    @Test func noProjectionWithoutEnoughToGoOn() {
        // Window began 10 minutes ago (under 5 % of 5 hours).
        let early = UsageWindow(kind: .fiveHour, remainingPercent: 90, resetsAt: now + 5 * hour - 600)
        #expect(early.projection(now: now) == nil)
        #expect(UsageWindow(kind: .fiveHour, remainingPercent: 0, resetsAt: now + hour).projection(now: now) == nil)
        #expect(UsageWindow(kind: .fiveHour, remainingPercent: 50, resetsAt: nil).projection(now: now) == nil)
        #expect(UsageWindow(kind: .fiveHour, remainingPercent: 50, resetsAt: now - 1).projection(now: now) == nil)
    }
}

@Suite struct NumberWindowTests {
    func snapshot(short: Double?, weekly: Double?) -> UsageSnapshot {
        var windows: [UsageWindow] = []
        if let short { windows.append(UsageWindow(kind: .fiveHour, remainingPercent: short, resetsAt: nil)) }
        if let weekly { windows.append(UsageWindow(kind: .weekly, remainingPercent: weekly, resetsAt: nil)) }
        return UsageSnapshot(provider: .claude, windows: windows)
    }

    @Test func showsTheChosenWindow() {
        let both = snapshot(short: 80, weekly: 40)
        #expect(both.numberWindow(.short)?.kind == .fiveHour)
        #expect(both.numberWindow(.weekly)?.kind == .weekly)
    }

    @Test func fallsBackToTheWindowTheToolHas() {
        #expect(snapshot(short: nil, weekly: 40).numberWindow(.short)?.kind == .weekly)
        #expect(snapshot(short: 80, weekly: nil).numberWindow(.weekly)?.kind == .fiveHour)
        #expect(snapshot(short: nil, weekly: nil).numberWindow(.short) == nil)
    }

    @Test func switchesToWeeklyAtTheThreshold() {
        #expect(snapshot(short: 100, weekly: 10).numberWindow(.short, switchToWeeklyAt: 10)?.kind == .weekly)
        #expect(snapshot(short: 100, weekly: 11).numberWindow(.short, switchToWeeklyAt: 10)?.kind == .fiveHour)
        #expect(snapshot(short: 100, weekly: 3).numberWindow(.short, switchToWeeklyAt: nil)?.kind == .fiveHour)
        // The 5-hour window is even lower: it is the tighter limit, so it stays.
        #expect(snapshot(short: 2, weekly: 8).numberWindow(.short, switchToWeeklyAt: 10)?.kind == .fiveHour)
    }

    @Test func marksOnlyASwitchedNumber() {
        #expect(snapshot(short: 100, weekly: 10).numberSwitchedToWeekly(.short, switchToWeeklyAt: 10))
        #expect(!snapshot(short: 100, weekly: 11).numberSwitchedToWeekly(.short, switchToWeeklyAt: 10))
        #expect(!snapshot(short: 100, weekly: 10).numberSwitchedToWeekly(.weekly)) // chosen, not switched
        #expect(!snapshot(short: nil, weekly: 10).numberSwitchedToWeekly(.short, switchToWeeklyAt: 10)) // weekly-only tool
    }
}

@Suite struct CompactTimeRemainingTests {
    @Test(arguments: [
        (30.0, "<1m"), (45 * 60, "45m"), (3600, "1h00"), (2 * 3600 + 14 * 60, "2h14"),
        (23 * 3600 + 59 * 60, "23h59"), (24 * 3600, "1d"), (3.9 * 86400, "3d"),
    ] as [(TimeInterval, String)])
    func formats(interval: TimeInterval, expected: String) {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(TimeRemainingFormatter.compact(until: now + interval, now: now) == expected)
    }
}
