import Foundation

/// When to warn about a low limit: percent **left** per window, `nil` = off.
public struct LimitAlertRules: Equatable, Sendable {
    /// The 5-hour window (or a daily one, for tools that have it instead).
    public var shortThreshold: Int?
    public var weeklyThreshold: Int?

    public init(shortThreshold: Int? = nil, weeklyThreshold: Int? = nil) {
        self.shortThreshold = shortThreshold
        self.weeklyThreshold = weeklyThreshold
    }

    public var isEnabled: Bool { shortThreshold != nil || weeklyThreshold != nil }

    func threshold(for kind: WindowKind) -> Int? {
        kind.isShort ? shortThreshold : weeklyThreshold
    }
}

/// "Only 10% of Claude's 5-hour limit is left."
public struct LimitAlert: Equatable, Sendable {
    public var provider: ProviderID
    public var window: UsageWindow
    public var threshold: Int

    public init(provider: ProviderID, window: UsageWindow, threshold: Int) {
        self.provider = provider
        self.window = window
        self.threshold = threshold
    }

    /// Stable per provider and window, so a newer alert replaces an older one in Notification Center.
    public var identifier: String { "low.\(provider.rawValue).\(window.kind.rawValue)" }

    public var title: String {
        "\(provider.displayName): \(Int(window.remainingPercent.rounded(.down)))% of the \(window.kind.displayName.lowercased()) limit left"
    }

    public func body(now: Date = .now) -> String {
        guard let resetsAt = window.resetsAt, resetsAt > now else { return "Below your \(threshold)% alert." }
        return "Resets in \(TimeRemainingFormatter.string(until: resetsAt, now: now)) (\(ResetTimeFormatter.string(resetsAt, now: now)))."
    }
}

/// Decides which low-limit alerts to send, once per window: an alert fires when the remaining quota is at or
/// below the threshold, and fires again only after the quota has gone back above it (the window reset)
/// or the user lowered the threshold. Codable so it survives relaunches.
public struct LimitAlertTracker: Codable, Equatable, Sendable {
    /// Threshold already alerted, per "provider.windowKind".
    public private(set) var alerted: [String: Int] = [:]

    public init() {}

    public mutating func evaluate(_ snapshot: UsageSnapshot, rules: LimitAlertRules) -> [LimitAlert] {
        var alerts: [LimitAlert] = []
        for window in snapshot.windows {
            let key = "\(snapshot.provider.rawValue).\(window.kind.rawValue)"
            guard let threshold = rules.threshold(for: window.kind) else {
                alerted[key] = nil
                continue
            }
            if window.remainingPercent > Double(threshold) {
                alerted[key] = nil // re-arm: the window reset, or the threshold was lowered below the level
                continue
            }
            if let previous = alerted[key], previous <= threshold { continue }
            alerted[key] = threshold
            alerts.append(LimitAlert(provider: snapshot.provider, window: window, threshold: threshold))
        }
        return alerts
    }

    /// Forget tools that are no longer shown.
    public mutating func keep(only providers: Set<ProviderID>) {
        alerted = alerted.filter { key, _ in
            providers.contains { key.hasPrefix("\($0.rawValue).") }
        }
    }
}

/// "Claude's 5-hour limit has reset": scheduled for the short window's reset time while some of it is used.
public enum ResetReminder {
    /// The short window keeps the original identifier, so reminders scheduled by older versions are replaced.
    public static func identifier(_ provider: ProviderID, short: Bool = true) -> String {
        short ? "reset.\(provider.rawValue)" : "reset.\(provider.rawValue).weekly"
    }

    /// The 5-hour (or daily) window, or the weekly one.
    public static func window(in snapshot: UsageSnapshot, short: Bool = true) -> UsageWindow? {
        short ? snapshot.shortWindow : snapshot.weeklyWindow
    }

    /// When to notify, or `nil` when there is nothing to wait for (window missing or unused, or no reset time).
    public static func date(for snapshot: UsageSnapshot, short: Bool = true, now: Date = .now) -> Date? {
        guard let window = window(in: snapshot, short: short), window.remainingPercent < 100,
              let resetsAt = window.resetsAt, resetsAt > now
        else { return nil }
        return resetsAt
    }

    public static func title(_ snapshot: UsageSnapshot, short: Bool = true) -> String {
        let kind = window(in: snapshot, short: short)?.kind ?? (short ? .fiveHour : .weekly)
        return "\(snapshot.provider.displayName): \(kind.displayName.lowercased()) limit has reset"
    }

    public static let body = "The full limit is available again."
}
