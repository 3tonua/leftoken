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

/// Which resets to notify about.
public struct ResetReminderRules: Equatable, Sendable {
    /// The 5-hour window (or a daily one, for tools that have it instead).
    public var short: Bool
    public var weekly: Bool
    /// Only when the limit was low (`ResetReminder.lowPercent`) before the reset.
    public var onlyWhenLow: Bool

    public init(short: Bool = false, weekly: Bool = false, onlyWhenLow: Bool = false) {
        self.short = short
        self.weekly = weekly
        self.onlyWhenLow = onlyWhenLow
    }

    public var isEnabled: Bool { short || weekly }

    func allows(_ window: UsageWindow) -> Bool {
        (window.kind.isShort ? short : weekly)
            && window.remainingPercent < 100
            && (!onlyWhenLow || window.remainingPercent <= ResetReminder.lowPercent)
    }
}

/// "Claude: 5-hour limit has reset": scheduled for the window's reset time while some of it is used, or
/// posted right away when a fetch shows that the provider reset it ahead of time.
public struct ResetReminder: Equatable, Sendable {
    /// At or below this % left, a limit counts as low for `ResetReminderRules.onlyWhenLow`.
    public static let lowPercent: Double = 20

    public var provider: ProviderID
    public var kind: WindowKind
    /// When to notify; `nil` = now (an early reset).
    public var date: Date?
    public var body: String

    public var identifier: String {
        Self.identifier(provider, short: kind.isShort) + (date == nil ? ".early" : "")
    }

    public var title: String {
        "\(provider.displayName): \(kind.displayName.lowercased()) limit has reset" + (date == nil ? " early" : "")
    }

    /// The short window keeps the original identifier, so reminders scheduled by older versions are replaced.
    public static func identifier(_ provider: ProviderID, short: Bool = true) -> String {
        short ? "reset.\(provider.rawValue)" : "reset.\(provider.rawValue).weekly"
    }

    /// The reminder to schedule, or `nil` when there is nothing to wait for (turned off, window missing or
    /// unused, or no reset time).
    public static func scheduled(
        for snapshot: UsageSnapshot, short: Bool, rules: ResetReminderRules, now: Date = .now
    ) -> ResetReminder? {
        guard let window = short ? snapshot.shortWindow : snapshot.weeklyWindow, rules.allows(window),
              let resetsAt = window.resetsAt, resetsAt > now
        else { return nil }
        return ResetReminder(provider: snapshot.provider, kind: window.kind, date: resetsAt,
                             body: body(after: window.kind, in: snapshot, at: resetsAt))
    }

    /// Shared by reminders and history. Notification preferences only affect delivery.
    static func isEarlyReset(previousRemaining: Double, previousReset: Date?,
                             currentRemaining: Double, fetchedAt: Date) -> Bool {
        guard let previousReset, previousReset.timeIntervalSince(fetchedAt) > 120 else { return false }
        return currentRemaining >= 90 && currentRemaining - previousRemaining >= 10
    }

    /// Limits that are (nearly) full again although their reset was still ahead. Small corrections by the
    /// provider don't count, nor does a reset only moments away, which the scheduled reminder covers.
    public static func early(
        from previous: UsageSnapshot, to current: UsageSnapshot, rules: ResetReminderRules
    ) -> [ResetReminder] {
        guard previous.provider == current.provider, previous.planName == current.planName,
              previous.historyAccount == current.historyAccount else { return [] }
        return current.windows.compactMap { window in
            guard let old = previous.window(window.kind), rules.allows(old),
                  isEarlyReset(previousRemaining: old.remainingPercent, previousReset: old.resetsAt,
                               currentRemaining: window.remainingPercent, fetchedAt: current.fetchedAt)
            else { return nil }
            return ResetReminder(provider: current.provider, kind: window.kind, date: nil,
                                 body: body(after: window.kind, in: current, at: current.fetchedAt))
        }
    }

    /// The other limit still applies after a reset, so say how much of it is left.
    static func body(after kind: WindowKind, in snapshot: UsageSnapshot, at date: Date) -> String {
        let other = kind.isShort ? snapshot.weeklyWindow : snapshot.shortWindow
        guard let other = other?.current(now: date), other.remainingPercent < 100 else {
            return "The full limit is available again."
        }
        let name = "\(other.kind.displayName) limit"
        let left = Int(other.remainingPercent.rounded(.down))
        let state = left == 0 ? "\(name) is used up" : "\(name): \(left)% left"
        guard let resetsAt = other.resetsAt else { return state + "." }
        return "\(state), resets in \(TimeRemainingFormatter.string(until: resetsAt, now: date))."
    }
}
