import Foundation

/// An arc of the status ring in SVG convention: 0° points right, angles grow clockwise (y axis down).
public struct ArcSpec: Equatable, Sendable {
    public var startDegrees: Double
    /// Signed sweep: positive = clockwise.
    public var sweepDegrees: Double

    public init(startDegrees: Double, sweepDegrees: Double) {
        self.startDegrees = startDegrees
        self.sweepDegrees = sweepDegrees
    }

    /// Angle at a fraction of the arc, measured from its left end.
    public func angle(atFraction fraction: Double) -> Double {
        startDegrees + sweepDegrees * min(max(fraction, 0), 1)
    }

    public var endDegrees: Double { startDegrees + sweepDegrees }

    /// Top arc, 5-hour window: 155° → 25° clockwise over the top (~70 % of the ring).
    public static let top = ArcSpec(startDegrees: 155, sweepDegrees: 230)
    /// Bottom arc, weekly window: 133° → 47° over the bottom, filled left to right (~30 %).
    public static let bottom = ArcSpec(startDegrees: 133, sweepDegrees: -86)
    /// Single-window providers: one continuous arc from 133° over the top to 47°.
    public static let single = ArcSpec(startDegrees: 133, sweepDegrees: 274)
}

/// One arc with its fill and optional pace marker.
public struct RingSegment: Equatable, Sendable {
    public var arc: ArcSpec
    /// Remaining fraction 0…1, filled from the arc's left end.
    public var fillFraction: Double
    /// nil when there is no data (track only).
    public var status: UsageStatus?
    /// Expected remaining fraction 0…1 (the white pace dot); only for weekly windows.
    public var paceFraction: Double?

    public init(arc: ArcSpec, fillFraction: Double, status: UsageStatus?, paceFraction: Double?) {
        self.arc = arc
        self.fillFraction = fillFraction
        self.status = status
        self.paceFraction = paceFraction
    }
}

/// Geometry-free description of what the menu bar icon should draw.
public struct RingLayout: Equatable, Sendable {
    public var segments: [RingSegment]

    public init(segments: [RingSegment]) {
        self.segments = segments
    }

    /// Windows whose reset time has passed are drawn full, even if the last fetch predates the reset.
    public init(snapshot: UsageSnapshot?, now: Date = .now) {
        let snapshot = snapshot?.current(now: now)
        let short = snapshot?.shortWindow
        let weekly = snapshot?.weeklyWindow
        switch (short, weekly) {
        case let (short?, weekly?):
            segments = [Self.segment(.top, short, now: now), Self.segment(.bottom, weekly, now: now)]
        case let (short?, nil):
            segments = [Self.segment(.single, short, now: now)]
        case let (nil, weekly?):
            segments = [Self.segment(.single, weekly, now: now)]
        case (nil, nil):
            segments = [
                RingSegment(arc: .top, fillFraction: 0, status: nil, paceFraction: nil),
                RingSegment(arc: .bottom, fillFraction: 0, status: nil, paceFraction: nil),
            ]
        }
    }

    private static func segment(_ arc: ArcSpec, _ window: UsageWindow, now: Date) -> RingSegment {
        let pace = window.kind == .weekly ? window.expectedRemainingPercent(now: now).map { $0 / 100 } : nil
        return RingSegment(
            arc: arc,
            fillFraction: window.remainingPercent / 100,
            status: window.status,
            paceFraction: pace
        )
    }
}
