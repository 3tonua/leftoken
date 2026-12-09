import Foundation
import Testing
@testable import MetrotokenCore

@Suite struct RingLayoutTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func arcsMatchApprovedDesign() {
        // Top: 155° → 25° clockwise over the top.
        #expect(ArcSpec.top.angle(atFraction: 0) == 155)
        #expect(ArcSpec.top.angle(atFraction: 1).truncatingRemainder(dividingBy: 360) == 25)
        // Bottom: 133° → 47° through 90° (straight down in SVG coordinates).
        #expect(ArcSpec.bottom.angle(atFraction: 0) == 133)
        #expect(ArcSpec.bottom.angle(atFraction: 0.5) == 90)
        #expect(ArcSpec.bottom.endDegrees == 47)
        // Gaps between the arcs are equal on both sides.
        #expect(ArcSpec.top.startDegrees - ArcSpec.bottom.startDegrees == 22)
        #expect(ArcSpec.bottom.endDegrees - (ArcSpec.top.endDegrees - 360) == 22)
        // Top arc takes ~70 % of the drawn ring.
        let share = abs(ArcSpec.top.sweepDegrees) / (abs(ArcSpec.top.sweepDegrees) + abs(ArcSpec.bottom.sweepDegrees))
        #expect(share > 0.7 && share < 0.75)
    }

    @Test func angleClampsFraction() {
        #expect(ArcSpec.top.angle(atFraction: -1) == 155)
        #expect(ArcSpec.top.angle(atFraction: 2) == 385)
    }

    @Test func twoWindowsProduceTwoArcsWithPaceOnWeekly() throws {
        let snapshot = UsageSnapshot(provider: .claude, windows: [
            UsageWindow(kind: .fiveHour, remainingPercent: 72, resetsAt: now + 3600),
            UsageWindow(kind: .weekly, remainingPercent: 38, resetsAt: now + 3.5 * 86_400),
        ])
        let layout = RingLayout(snapshot: snapshot, now: now)
        #expect(layout.segments.count == 2)

        let top = layout.segments[0]
        #expect(top.arc == .top)
        #expect(top.fillFraction == 0.72)
        #expect(top.status == .good)
        #expect(top.paceFraction == nil)

        let bottom = layout.segments[1]
        #expect(bottom.arc == .bottom)
        #expect(bottom.status == .warning)
        #expect(try #require(bottom.paceFraction) == 0.5)
    }

    @Test func singleWindowProducesOneArc() {
        let weeklyOnly = UsageSnapshot(provider: .antigravity, windows: [
            UsageWindow(kind: .weekly, remainingPercent: 10, resetsAt: now + 86_400),
        ])
        let layout = RingLayout(snapshot: weeklyOnly, now: now)
        #expect(layout.segments.count == 1)
        #expect(layout.segments[0].arc == .single)
        #expect(layout.segments[0].status == .critical)
        #expect(layout.segments[0].paceFraction != nil)

        let dailyOnly = UsageSnapshot(provider: .antigravity, windows: [
            UsageWindow(kind: .daily, remainingPercent: 60, resetsAt: now + 3600),
        ])
        let daily = RingLayout(snapshot: dailyOnly, now: now)
        #expect(daily.segments.map(\.arc) == [.single])
        #expect(daily.segments[0].paceFraction == nil)
    }

    @Test func noDataShowsEmptyTracks() {
        let layout = RingLayout(snapshot: nil, now: now)
        #expect(layout.segments.map(\.arc) == [.top, .bottom])
        #expect(layout.segments.allSatisfy { $0.status == nil && $0.fillFraction == 0 })
    }
}
