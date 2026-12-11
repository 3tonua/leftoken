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

        store.setProviders([MockProvider(id: .claude, latency: .zero)])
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
