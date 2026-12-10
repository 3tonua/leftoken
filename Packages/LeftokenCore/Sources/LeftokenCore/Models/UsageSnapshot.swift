import Foundation

/// Everything a provider reported in one fetch.
public struct UsageSnapshot: Equatable, Sendable {
    public var provider: ProviderID
    public var windows: [UsageWindow]
    public var fetchedAt: Date
    /// Optional plan label (e.g. "Pro", "Max"), shown in the popover.
    public var planName: String?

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

    /// The snapshot with windows whose reset time has passed shown as full (see `UsageWindow.current`).
    public func current(now: Date = .now) -> UsageSnapshot {
        var copy = self
        copy.windows = windows.map { $0.current(now: now) }
        return copy
    }
}
