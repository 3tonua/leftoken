import Foundation
import Testing
@testable import LeftokenCore

/// Succeeds or fails depending on a shared switch.
private final class Switch: @unchecked Sendable {
    private let lock = NSLock()
    private var _fail = false
    var fail: Bool {
        get { lock.withLock { _fail } }
        set { lock.withLock { _fail = newValue } }
    }
}

private struct FlakyProvider: Provider {
    let id = ProviderID.codex
    let toggle: Switch
    var error = ProviderError.http(status: 500)
    var fetchedAt: Date = .now
    func fetch(_ trigger: FetchTrigger) async throws -> UsageSnapshot {
        if toggle.fail { throw error }
        var snapshot = MockProvider.demoSnapshot(for: id)
        snapshot.fetchedAt = fetchedAt
        return snapshot
    }
}

@MainActor
@Suite struct UsageStoreTests {
    @Test func keepsLastSnapshotAfterError() async {
        let toggle = Switch()
        let store = UsageStore(providers: [FlakyProvider(toggle: toggle)])

        await store.refreshAll()
        #expect(store.state(for: .codex).snapshot != nil)
        #expect(store.state(for: .codex).isStale == false)

        toggle.fail = true
        await store.refreshAll()
        let state = store.state(for: .codex)
        #expect(state.snapshot != nil)
        #expect(state.isStale)
        #expect(state.lastError == "HTTP 500")
        #expect(state.lastErrorHelp == nil)
        #expect(state.isRefreshing == false)

        toggle.fail = false
        await store.refresh(.codex)
        #expect(store.state(for: .codex).isStale == false)
    }

    @Test func rateLimitWithRecentDataIsNotAnError() async {
        let toggle = Switch()
        let until = Date.now.addingTimeInterval(40)
        let store = UsageStore(providers: [FlakyProvider(toggle: toggle, error: .rateLimited(until: until))])
        await store.refreshAll()
        toggle.fail = true
        await store.refreshAll()
        var state = store.state(for: .codex)
        #expect(state.isStale == false)
        #expect(state.quietlyRateLimitedUntil == until)

        toggle.fail = false
        await store.refreshAll()
        state = store.state(for: .codex)
        #expect(state.quietlyRateLimitedUntil == nil)
    }

    @Test func rateLimitWithOldDataIsAnError() async {
        let toggle = Switch()
        let old = Date.now.addingTimeInterval(-UsageStore.quietRateLimitAge - 60)
        let store = UsageStore(providers: [
            FlakyProvider(toggle: toggle, error: .rateLimited(until: nil), fetchedAt: old),
        ])
        await store.refreshAll()
        toggle.fail = true
        await store.refreshAll()
        let state = store.state(for: .codex)
        #expect(state.isStale)
        #expect(state.quietlyRateLimitedUntil == nil)
    }

    @Test func removingProviderDropsItsState() async {
        let store = UsageStore(providers: [
            MockProvider(id: .claude, latency: .zero),
            MockProvider(id: .antigravity, latency: .zero),
        ])
        await store.refreshAll()
        #expect(store.states.count == 2)

        store.setProviders([], retaining: [.claude])
        #expect(store.states.keys.sorted { $0.rawValue < $1.rawValue } == [.claude])
    }
}

private struct ExpiredProvider: Provider {
    let id = ProviderID.claude
    func fetch(_ trigger: FetchTrigger) async throws -> UsageSnapshot {
        throw ProviderError.tokenExpired(hint: "Run `claude`.")
    }
}

@Suite struct UsageStoreErrorHelpTests {
    @Test @MainActor func keepsRecoverySuggestion() async {
        let store = UsageStore(providers: [ExpiredProvider()])
        await store.refreshAll()
        let state = store.state(for: .claude)
        #expect(state.lastError == "Sign-in expired")
        #expect(state.lastErrorHelp == "Run `claude`.")
    }
}

private actor PausedProvider: Provider {
    nonisolated let id = ProviderID.antigravity
    private var pending: CheckedContinuation<UsageSnapshot, any Error>?
    private(set) var attempts = 0

    func fetch(_ trigger: FetchTrigger) async throws -> UsageSnapshot {
        attempts += 1
        return try await withCheckedThrowingContinuation { pending = $0 }
    }

    func finish(failing: Bool) {
        if failing {
            pending?.resume(throwing: ProviderError.http(status: 500))
        } else {
            var snapshot = MockProvider.demoSnapshot(for: id)
            snapshot.planName = "obsolete"
            pending?.resume(returning: snapshot)
        }
        pending = nil
    }
}

@MainActor
@Suite struct ProviderReplacementTests {
    @Test(arguments: [true, false])
    func obsoleteResultIsIgnored(failing: Bool) async {
        let old = PausedProvider()
        let store = UsageStore(providers: [old])
        let fetch = Task { await store.refreshAll() }
        while await old.attempts == 0 { await Task.yield() }
        store.setProviders([MockProvider(id: .antigravity, latency: .zero)])
        await store.refreshAll()
        let current = store.state(for: .antigravity)
        await old.finish(failing: failing)
        await fetch.value
        #expect(store.state(for: .antigravity) == current)
    }

    @Test func noDuplicateRequest() async {
        let provider = PausedProvider()
        let store = UsageStore(providers: [provider])
        let fetch = Task { await store.refreshAll() }
        while await provider.attempts == 0 { await Task.yield() }
        await store.refresh(.antigravity)
        #expect(await provider.attempts == 1)
        await provider.finish(failing: false)
        await fetch.value
    }

    @Test func onlyRetainedSnapshotsSurvive() async {
        let store = UsageStore(providers: [MockProvider(id: .claude, latency: .zero),
                                           MockProvider(id: .antigravity, latency: .zero)])
        await store.refreshAll()
        let claude = store.state(for: .claude)
        store.setProviders([MockProvider(id: .antigravity)], retaining: [.claude])
        #expect(store.state(for: .claude) == claude)
        #expect(store.state(for: .antigravity).snapshot == nil)
    }

    @Test func automaticCooldownSurvivesReplacement() async {
        let toggle = Switch()
        toggle.fail = true
        let store = UsageStore(providers: [FlakyProvider(toggle: toggle, error: .rateLimited(until: .now + 300))])
        await store.refreshAll()
        store.setProviders([])
        store.setProviders([MockProvider(id: .codex, latency: .zero)])
        await store.refreshAll()
        #expect(store.state(for: .codex).snapshot != nil)
        toggle.fail = false
        store.setProviders([FlakyProvider(toggle: toggle)])
        await store.refreshAll()
        #expect(store.state(for: .codex).isStale)
        await store.refresh(.codex)
        #expect(store.state(for: .codex).snapshot != nil)
    }
}

extension ProviderReplacementTests {
    @Test func retainedAdapterCanFinishDuringPoolReplacement() async {
        let provider = PausedProvider()
        let store = UsageStore(providers: [provider])
        let fetch = Task { await store.refreshAll() }
        while await provider.attempts == 0 { await Task.yield() }
        store.setProviders([MockProvider(id: .claude)], retaining: [.antigravity])
        await provider.finish(failing: false)
        await fetch.value
        #expect(store.state(for: .antigravity).snapshot != nil)
        #expect(!store.state(for: .antigravity).isRefreshing)
    }

    @Test func replacedAdapterCannotRestoreRemovedSnapshot() async {
        let provider = PausedProvider()
        let store = UsageStore(providers: [provider])
        let fetch = Task { await store.refreshAll() }
        while await provider.attempts == 0 { await Task.yield() }
        store.setProviders([])
        await provider.finish(failing: false)
        await fetch.value
        #expect(store.states.isEmpty)
    }
}
