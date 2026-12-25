import Foundation

public enum SpeedometerScale: String, CaseIterable, Sendable {
    case automatic, adaptive, custom

    private static let multiples: [Double] = [0, 0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3]
    public static let customRange = 5...100

    public static func normalRate(for kind: WindowKind) -> Double {
        100 * kind.rateUnit / kind.duration
    }

    func fraction(rate: Double, maximum: Double) -> Double {
        guard rate > 0 else { return 0 }
        if self == .custom { return (min(1, rate / maximum) * 8).rounded() / 8 }
        let ratio = rate / (maximum / 3)
        // Reserve the first tick for any measurable use. Ties round up.
        for step in 1..<8 {
            if ratio < (Self.multiples[step] + Self.multiples[step + 1]) / 2 {
                return Double(step) / 8
            }
        }
        return 1
    }

    public func maximum(for kind: WindowKind, budget: Double?, custom: Int) -> Double {
        switch self {
        case .custom:
            return Double(min(100, max(5, custom)))
        case .adaptive:
            if let budget, budget > 0 { return budget * 3 }
            fallthrough
        case .automatic:
            return Self.normalRate(for: kind) * 3
        }
    }
}

/// The Classic dial in SVG coordinates. Only the needle moves.
public struct SpeedometerLayout: Equatable, Sendable {
    public static let dial = ArcSpec(startDegrees: 146, sweepDegrees: 248)
    public static let sectors = [0.0...0.47, 0.535...0.6975, 0.7625...1.0]
    public static let animationDuration = 0.35

    public let kind: WindowKind?
    public let rate: Double?
    public let usesWindowAverage: Bool
    public let budget: Double?
    public let maximum: Double
    public let scale: SpeedometerScale
    public let recentInterval: TimeInterval?
    public let exhausted: Bool
    public let dimmed: Bool

    public init(snapshot: UsageSnapshot?, rates: [WindowKind: UsageRate], choice: NumberWindowChoice,
                scale: SpeedometerScale, hourly: Int, daily: Int, stale: Bool, now: Date) {
        self.scale = scale
        let window = snapshot?.numberWindow(choice)
        let selected = window?.kind ?? (choice == .weekly ? .weekly : .fiveHour)
        kind = window?.kind
        exhausted = window?.current(now: now).remainingPercent == 0
        // Budget, needle and forecast must describe the same sample between polls.
        budget = snapshot.flatMap { sample in
            window?.hasReset(now: now) == false ? window?.budget(now: sample.fetchedAt) : nil
        }
        maximum = scale.maximum(for: selected, budget: budget, custom: selected == .weekly ? daily : hourly)
        let recent = rates[selected]
        recentInterval = recent?.interval
        if let window, let snapshot, !exhausted, !window.hasReset(now: now) {
            rate = (recent ?? window.averageRate(fetchedAt: snapshot.fetchedAt))?.value
        } else {
            rate = nil
        }
        usesWindowAverage = rate != nil && recent == nil
        dimmed = stale || (!exhausted && rate == nil)
    }

    public var fraction: Double? {
        rate.map { scale.fraction(rate: $0, maximum: maximum) }
    }

    public static func interpolate(from: Double, to: Double, elapsed: TimeInterval) -> Double {
        let remaining = 1 - min(1, max(0, elapsed / animationDuration))
        return to + (from - to) * remaining * remaining * remaining
    }
}
