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

    @ObservationIgnored private var generations: [ProviderID: UUID] = [:]
    @ObservationIgnored private var cooldowns: [ProviderID: Date] = [:]
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    public init(providers: [any Provider], pollInterval: Duration = .seconds(180)) {
        self.providers = providers
        self.pollInterval = pollInterval
        for provider in providers { generations[provider.id] = UUID() }
    }

    public func state(for id: ProviderID) -> ProviderState {
        states[id] ?? ProviderState()
    }

    /// Only explicitly retained adapters may keep snapshots and finish outstanding requests.
    public func setProviders(_ replacements: [any Provider], retaining ids: Set<ProviderID> = []) {
        let replacing = Set(replacements.map(\.id))
        let retained = providers.filter { ids.contains($0.id) && !replacing.contains($0.id) }
        let active = Set(retained.map(\.id))
        states = states.filter { active.contains($0.key) }
        generations = generations.filter { active.contains($0.key) }
        for provider in replacements { generations[provider.id] = UUID() }
        providers = retained + replacements
    }

    /// Refreshes every provider; polling uses `.automatic`, a "refresh all" button would use `.user`.
    public func refreshAll(_ trigger: FetchTrigger = .automatic) async {
        await withTaskGroup(of: Void.self) { group in
            for provider in providers {
                let generation = generations[provider.id]
                group.addTask { await self.refresh(provider, trigger, generation: generation) }
            }
        }
    }

    /// Manual refresh of one provider (popover button): bypasses backoffs.
    public func refresh(_ id: ProviderID, _ trigger: FetchTrigger = .user) async {
        guard let provider = providers.first(where: { $0.id == id }) else { return }
        await refresh(provider, trigger, generation: generations[id])
    }

    private func refresh(_ provider: any Provider, _ trigger: FetchTrigger, generation: UUID?) async {
        let id = provider.id
        var state = self.state(for: id)
        guard let generation, generations[id] == generation, !state.isRefreshing else { return }
        state.isRefreshing = true
        states[id] = state

        func credentialRevision() -> UUID? {
            (provider as? ClaudeProvider)?.credentialRevision ?? (provider as? GrokProvider)?.credentialRevision
        }
        let revision = credentialRevision()
        let result: Result<UsageSnapshot, any Error>
        do {
            // Keep a server deadline across adapter replacement, including disable and re-enable.
            if trigger == .automatic, !(provider is MockProvider), let until = cooldowns[id], until > .now,
               state.snapshot == nil {
                throw ProviderError.rateLimited(until: until)
            }
            result = .success(try await provider.fetch(trigger))
        } catch {
            result = .failure(error)
        }

        // The provider may have been removed while fetching.
        guard generations[id] == generation else { return }
        if case .failure(ProviderError.rateLimited(let until)) = result { cooldowns[id] = until }
        state = self.state(for: id)
        if revision != credentialRevision() {
            state.snapshot = nil
        }
        state.isRefreshing = false
        state.lastAttempt = .now
        switch result {
        case .success(let snapshot):
            if !(provider is MockProvider) { cooldowns[id] = nil }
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

    public func startPolling(immediately: Bool = true) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var fetchNow = immediately
            while !Task.isCancelled {
                if fetchNow {
                    // Rescheduling the timer must not cancel an in-flight provider request.
                    await Task { [weak self] in await self?.refreshAll() }.value
                }
                fetchNow = true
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
