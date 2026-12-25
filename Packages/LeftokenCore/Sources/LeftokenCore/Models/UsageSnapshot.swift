import Foundation

/// Which limit number mode shows.
public enum NumberWindowChoice: String, CaseIterable, Identifiable, Sendable {
    /// The 5-hour (or daily) window.
    case short
    case weekly

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .short: "5-hour limit"
        case .weekly: "Weekly limit"
        }
    }
}

/// Everything a provider reported in one fetch.
public struct UsageSnapshot: Equatable, Sendable {
    public var provider: ProviderID
    public var windows: [UsageWindow]
    public var fetchedAt: Date
    /// Optional plan label (e.g. "Pro", "Max"), shown in the popover.
    public var planName: String?
    /// Process-local input for the history fingerprint. Never include credentials.
    var historyAccount: HistoryAccount?

    public init(provider: ProviderID, windows: [UsageWindow], fetchedAt: Date = .now, planName: String? = nil) {
        self.provider = provider
        self.windows = windows
        self.fetchedAt = fetchedAt
        self.planName = planName
    }

    public func window(_ kind: WindowKind) -> UsageWindow? {
        windows.first { $0.kind == kind }
    }

    /// The 5-hour (or daily) window for the top arc.
    public var shortWindow: UsageWindow? {
        windows.first { $0.kind.isShort }
    }

    public var weeklyWindow: UsageWindow? { window(.weekly) }

    /// The window number mode shows. `.short` (the 5-hour or daily window) switches to the weekly window once
    /// that is at or below `switchToWeeklyAt` % left, unless the short one is even lower. Tools without the
    /// chosen kind show the window they have.
    public func numberWindow(_ choice: NumberWindowChoice, switchToWeeklyAt threshold: Int? = nil) -> UsageWindow? {
        let short = shortWindow, weekly = weeklyWindow
        switch choice {
        case .weekly:
            return weekly ?? short
        case .short:
            guard let short else { return weekly }
            if let weekly, let threshold, weekly.remainingPercent <= Double(threshold),
               weekly.remainingPercent < short.remainingPercent {
                return weekly
            }
            return short
        }
    }

    /// `numberWindow` shows the weekly limit in place of the chosen 5-hour one, so the number needs a mark.
    public func numberSwitchedToWeekly(_ choice: NumberWindowChoice, switchToWeeklyAt threshold: Int? = nil) -> Bool {
        choice == .short && shortWindow != nil
            && numberWindow(choice, switchToWeeklyAt: threshold)?.kind == .weekly
    }

    /// The snapshot with windows whose reset time has passed shown as full (see `UsageWindow.current`).
    public func current(now: Date = .now) -> UsageSnapshot {
        var copy = self
        copy.windows = windows.map { $0.current(now: now) }
        return copy
    }
}
