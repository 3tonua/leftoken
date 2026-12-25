import Foundation

/// Returns plausible demo data, for UI development and screenshots.
public struct MockProvider: Provider {
    public let id: ProviderID
    public let latency: Duration

    public init(id: ProviderID, latency: Duration = .milliseconds(300)) {
        self.id = id
        self.latency = latency
    }

    public func fetch(_ trigger: FetchTrigger) async throws -> UsageSnapshot {
        try await Task.sleep(for: latency)
        return Self.demoSnapshot(for: id)
    }

    public static func demoSnapshot(for id: ProviderID, now: Date = .now) -> UsageSnapshot {
        let hour: TimeInterval = 3600
        let day: TimeInterval = 24 * hour
        switch id {
        case .claude:
            // Slightly ahead of weekly pace: 38 % left, 43 % expected.
            return UsageSnapshot(provider: id, windows: [
                UsageWindow(kind: .fiveHour, remainingPercent: 72, resetsAt: now + 2 * hour + 14 * 60),
                UsageWindow(kind: .weekly, remainingPercent: 38, resetsAt: now + 3 * day),
            ], fetchedAt: now, planName: "Pro")
        case .codex:
            return UsageSnapshot(provider: id, windows: [
                UsageWindow(kind: .fiveHour, remainingPercent: 15, resetsAt: now + 40 * 60),
                UsageWindow(kind: .weekly, remainingPercent: 64, resetsAt: now + 5 * day),
            ], fetchedAt: now, planName: "Plus")
        case .grok:
            return UsageSnapshot(provider: id, windows: [
                UsageWindow(kind: .weekly, remainingPercent: 57, resetsAt: now + 4 * day),
            ], fetchedAt: now, planName: "Premium")
        case .antigravity:
            // Single-window provider → one continuous arc.
            return UsageSnapshot(provider: id, windows: [
                UsageWindow(kind: .weekly, remainingPercent: 81, resetsAt: now + 4 * day),
            ], fetchedAt: now)
        }
    }
}
