import Foundation
import Observation

/// Polls providers and keeps the latest result for each, including the last good snapshot after an error.
@MainActor
@Observable
public final class UsageStore {
    public struct ProviderState: Equatable, Sendable {
        public fileprivate(set) var rates: [WindowKind: UsageRate] = [:]
        public fileprivate(set) var forecastRates: [WindowKind: UsageRate] = [:]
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

    @ObservationIgnored private var histories: [ProviderID: UsageHistory] = [:]
    private let historyDefaults: UserDefaults?

    public init(providers: [any Provider], pollInterval: Duration = .seconds(180), historyDefaults: UserDefaults? = nil,
                historyNow: Date = .now) {
        self.historyDefaults = historyDefaults
        for id in ProviderID.allCases {
            let key = Self.historyKey(id)
            guard let data = historyDefaults?.data(forKey: key) else { continue }
            // Also purge disabled providers and pre-account caches on launch.
            guard var history = try? PropertyListDecoder().decode(UsageHistory.self, from: data) else {
                historyDefaults?.removeObject(forKey: key)
                continue
            }
            let changed = history.prune(at: historyNow)
            if history.canPersist { histories[id] = history }
            if changed || !history.canPersist {
                Self.persist(histories[id], key: key, defaults: historyDefaults)
            }
        }
        self.providers = providers
        self.pollInterval = pollInterval
        for provider in providers { generations[provider.id] = UUID() }
    }

    private static func historyKey(_ id: ProviderID) -> String { "usageHistory.v1." + id.rawValue }

    private static func persist(_ history: UsageHistory?, key: String, defaults: UserDefaults?) {
        guard let defaults else { return }
        guard let history, history.canPersist, let data = try? PropertyListEncoder().encode(history) else {
            defaults.removeObject(forKey: key)
            return
        }
        defaults.set(data, forKey: key)
    }

    private func record(_ snapshot: UsageSnapshot, provider: any Provider) -> UsageRates {
        if provider is MockProvider {
            return UsageRates(
                recent: [.fiveHour: UsageRate(value: 30, interval: 300), .weekly: UsageRate(value: 10, interval: 7200)],
                forecast: [.fiveHour: UsageRate(value: 25, interval: 1800), .weekly: UsageRate(value: 12, interval: 86400)]
            )
        }
        let id = provider.id
        let rates = histories[id, default: UsageHistory()].record(snapshot, pool: (provider as? AntigravityProvider)?.pool)
        Self.persist(histories[id], key: Self.historyKey(id), defaults: historyDefaults)
        return rates
    }

    public func state(for id: ProviderID) -> ProviderState {
        states[id] ?? ProviderState()
    }

    public func trend(for id: ProviderID, window: WindowKind) -> UsageTrend? {
        guard let snapshot = states[id]?.snapshot else { return nil }
        return histories[id]?.trend(for: window, snapshot: snapshot)
    }

    /// Only explicitly retained adapters may keep snapshots and finish outstanding requests.
    public func setProviders(_ replacements: [any Provider], retaining ids: Set<ProviderID> = []) {
        let replacing = Set(replacements.map(\.id))
        let retained = providers.filter { ids.contains($0.id) && !replacing.contains($0.id) }
        let active = Set(retained.map(\.id))
        states = states.filter { active.contains($0.key) }
        histories = histories.filter { active.contains($0.key) || $0.value.canPersist }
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
            (provider as? ClaudeProvider)?.credentialRevision ?? (provider as? CodexProvider)?.credentialRevision
                ?? (provider as? GrokProvider)?.credentialRevision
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
            // Claude renewals also change the revision. Hide old UI immediately, but let
            // the next successful, identified snapshot prove continuity before reusing history.
            if !(provider is ClaudeProvider) || histories[id]?.canPersist != true {
                histories[id] = nil
                historyDefaults?.removeObject(forKey: Self.historyKey(id))
            }
            state.rates = [:]
            state.forecastRates = [:]
            state.snapshot = nil
        }
        state.isRefreshing = false
        state.lastAttempt = .now
        switch result {
        case .success(let snapshot):
            if !(provider is MockProvider) { cooldowns[id] = nil }
            let rates = record(snapshot, provider: provider)
            state.rates = rates.recent
            state.forecastRates = rates.forecast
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

    /// Inactive tools and failed requests may go days without a successful measurement.
    func pruneHistories(at date: Date) {
        for id in Array(histories.keys) where histories[id]?.prune(at: date) == true {
            if histories[id]?.isEmpty == true { histories[id] = nil }
            Self.persist(histories[id], key: Self.historyKey(id), defaults: historyDefaults)
        }
    }

    public func startPolling(immediately: Bool = true) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var fetchNow = immediately
            while !Task.isCancelled {
                if fetchNow {
                    self?.pruneHistories(at: .now)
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
