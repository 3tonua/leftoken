import Foundation

/// The length of a rate-limit window.
public enum WindowKind: String, Codable, Sendable {
    case fiveHour
    case daily
    case weekly

    /// Nominal length of the window, used for the pace indicator.
    public var duration: TimeInterval {
        switch self {
        case .fiveHour: 5 * 3600
        case .daily: 24 * 3600
        case .weekly: 7 * 24 * 3600
        }
    }

    /// Short windows go on the top arc; weekly goes on the bottom arc.
    public var isShort: Bool { self != .weekly }

    public var displayName: String {
        switch self {
        case .fiveHour: "5-hour"
        case .daily: "Daily"
        case .weekly: "Weekly"
        }
    }
}

/// Traffic-light status derived from the remaining percentage.
public enum UsageStatus: Sendable, Equatable {
    case good      // > 50 %
    case warning   // 20 … 50 %
    case critical  // < 20 %

    public init(remainingPercent: Double) {
        if remainingPercent > 50 {
            self = .good
        } else if remainingPercent >= 20 {
            self = .warning
        } else {
            self = .critical
        }
    }
}

/// One rate-limit window as reported by a provider.
public struct UsageWindow: Equatable, Sendable {
    public var kind: WindowKind
    /// Remaining quota, 0…100.
    public var remainingPercent: Double
    public var resetsAt: Date?

    public init(kind: WindowKind, remainingPercent: Double, resetsAt: Date?) {
        self.kind = kind
        self.remainingPercent = min(max(remainingPercent, 0), 100)
        self.resetsAt = resetsAt
    }

    /// Most APIs report utilization (used %); the app works with remaining %.
    public static func used(_ usedPercent: Double, kind: WindowKind, resetsAt: Date?) -> UsageWindow {
        UsageWindow(kind: kind, remainingPercent: 100 - usedPercent, resetsAt: resetsAt)
    }

    public var status: UsageStatus { UsageStatus(remainingPercent: remainingPercent) }

    /// How much should be left if usage were spread evenly across the window, 0…100.
    /// Remaining below this value means the quota is being spent faster than schedule.
    public func expectedRemainingPercent(now: Date = .now) -> Double? {
        guard let resetsAt else { return nil }
        let left = resetsAt.timeIntervalSince(now)
        return min(max(left / kind.duration, 0), 1) * 100
    }
}
