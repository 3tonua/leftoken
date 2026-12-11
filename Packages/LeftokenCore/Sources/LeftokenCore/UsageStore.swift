import Foundation
import Observation

/// Polls providers and keeps the latest result for each, including the last good snapshot after an error.
@MainActor
@Observable
public final class UsageStore {
    public struct ProviderState: Equatable, Sendable {
        public var snapshot: UsageSnapshot?
        /// Short title of the last error (`nil` after a success).
        public var lastError: String?
        /// What the user can do about it, if anything.
        public var lastErrorHelp: String?
        public var lastAttempt: Date?
        public var isRefreshing = false
        /// Set when the provider is rate limiting us but the shown data is still recent, so this is not
        /// treated as an error: the next update just waits. `.distantPast` means "no time given".
        public var quietlyRateLimitedUntil: Date?

        public init() {}

        /// The shown data is from an earlier fetch because the latest one failed.
        public var isStale: Bool { lastError != nil }
    }

    public private(set) var providers: [any Provider]
    public private(set) var states: [ProviderID: ProviderState] = [:]
    public var pollInterval: Duration
    /// A rate limit is not shown as an error while the last good data is younger than this.
    public static let quietRateLimitAge: TimeInterval = 10 * 60

    @ObservationIgnored private var pollTask: Task<Void, Never>?

    public init(providers: [any Provider], pollInterval: Duration = .seconds(180)) {
        self.providers = providers
        self.pollInterval = pollInterval
    }

    public func state(for id: ProviderID) -> ProviderState {
        states[id] ?? ProviderState()
    }

    /// Replaces the provider list; drops state of providers no longer present.
    public func setProviders(_ newProviders: [any Provider]) {
        providers = newProviders
        let ids = Set(newProviders.map(\.id))
        states = states.filter { ids.contains($0.key) }
    }

    /// Refreshes every provider; polling uses `.automatic`, a "refresh all" button would use `.user`.
    public func refreshAll(_ trigger: FetchTrigger = .automatic) async {
        await withTaskGroup(of: Void.self) { group in
            for provider in providers {
                group.addTask { await self.refresh(provider, trigger) }
            }
        }
    }

    /// Manual refresh of one provider (popover button): bypasses backoffs.
    public func refresh(_ id: ProviderID, _ trigger: FetchTrigger = .user) async {
        guard let provider = providers.first(where: { $0.id == id }) else { return }
        await refresh(provider, trigger)
    }

    private func refresh(_ provider: any Provider, _ trigger: FetchTrigger) async {
        let id = provider.id
        var state = self.state(for: id)
        state.isRefreshing = true
        states[id] = state

        let result: Result<UsageSnapshot, any Error>
        do {
            result = .success(try await provider.fetch(trigger))
        } catch {
            result = .failure(error)
        }

        // The provider may have been removed while fetching.
        guard providers.contains(where: { $0.id == id }) else { return }
        state = self.state(for: id)
        state.isRefreshing = false
        state.lastAttempt = .now
        switch result {
        case .success(let snapshot):
            state.snapshot = snapshot
            state.lastError = nil
            state.lastErrorHelp = nil
            state.quietlyRateLimitedUntil = nil
        case .failure(ProviderError.rateLimited(let until))
            where state.snapshot.map { Date.now.timeIntervalSince($0.fetchedAt) < Self.quietRateLimitAge } == true:
            state.lastError = nil
            state.lastErrorHelp = nil
            state.quietlyRateLimitedUntil = until ?? .distantPast
        case .failure(let error):
            state.quietlyRateLimitedUntil = nil
            state.lastError = error.localizedDescription
            state.lastErrorHelp = (error as? LocalizedError)?.recoverySuggestion
        }
        states[id] = state
    }

    public func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshAll()
                guard let interval = self?.pollInterval else { return }
                try? await Task.sleep(for: interval)
            }
        }
    }

    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }
}
