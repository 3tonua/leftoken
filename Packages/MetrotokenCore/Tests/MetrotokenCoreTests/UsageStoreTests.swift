import Foundation
import Testing
@testable import MetrotokenCore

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
    func fetch(_ trigger: FetchTrigger) async throws -> UsageSnapshot {
        if toggle.fail { throw ProviderError.http(status: 500) }
        return MockProvider.demoSnapshot(for: id)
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
