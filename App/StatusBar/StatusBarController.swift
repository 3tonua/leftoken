import AppKit
import LeftokenCore
import Network
import Observation

/// Owns the usage store and one status item per enabled provider; keeps both in sync with settings.
@MainActor
final class StatusBarController {
    private let settings: AppSettings
    private let store: UsageStore
    private var items: [ProviderID: StatusItemController] = [:]
    var hasVisibleItems: Bool { items.values.contains { $0.isVisible } }
    private var redrawTimer: Timer?
    private let pathMonitor = NWPathMonitor()
    private var isOnline = true
    private var pendingRefresh: Task<Void, Never>?

    init(settings: AppSettings) {
        self.settings = settings
        store = UsageStore(providers: [])
        observeSettings()
        observeStore()
        NotificationController.shared.attach(store: store, settings: settings) { [weak self] id in
            self?.items[id]?.showPopover()
        }
        // Icons depend on the clock too (pace dot, windows whose reset time passes between fetches).
        redrawTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.render() }
        }
        observeWakeAndNetwork()
    }

    // MARK: - Wake and network → fresh numbers

    /// After sleep, or when the network comes back, fetch now instead of waiting for the next poll.
    private func observeWakeAndNetwork() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // The network is often not up yet right after wake; a network change below reschedules this.
            Task { @MainActor in self?.refreshSoon(after: .seconds(5)) }
        }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in self?.networkChanged(online: online) }
        }
        pathMonitor.start(queue: .main)
    }

    private func networkChanged(online: Bool) {
        defer { isOnline = online }
        if online, !isOnline { refreshSoon(after: .seconds(2)) }
    }

    /// Restarts polling (an immediate fetch, then the usual interval) after a short delay; a newer request
    /// replaces a pending one, so wake plus reconnect fetch once.
    private func refreshSoon(after delay: Duration) {
        pendingRefresh?.cancel()
        pendingRefresh = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.isOnline else { return }
            self.store.startPolling()
        }
    }

    // MARK: - Settings → providers and items

    /// The settings that require rebuilding providers and items.
    private struct ProviderConfig: Equatable {
        var ids: [ProviderID]
        var pollMinutes: Int
        var antigravityPool: AntigravityPool
        var claudeKeychainAccess: ClaudeKeychainAccess
        var useDemoData: Bool
    }

    private var appliedConfig: ProviderConfig?

    private func observeSettings() {
        // Only read settings inside the tracking scope; apply outside it.
        let config = withObservationTracking {
            ProviderConfig(
                ids: settings.enabledProviders,
                pollMinutes: settings.pollMinutes,
                antigravityPool: settings.antigravityPool,
                claudeKeychainAccess: settings.claudeKeychainAccess,
                useDemoData: settings.useDemoData
            )
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeSettings() }
        }
        guard config != appliedConfig else { return }
        apply(config)
        appliedConfig = config
    }

    private func apply(_ config: ProviderConfig) {
        let old = appliedConfig
        var retained = Set(old?.ids ?? []).intersection(config.ids)
        if old?.useDemoData != config.useDemoData { retained.removeAll() }
        if old?.antigravityPool != config.antigravityPool { retained.remove(.antigravity) }
        if old?.claudeKeychainAccess != config.claudeKeychainAccess { retained.remove(.claude) }
        let added = config.ids.filter { !retained.contains($0) }
        if !added.isEmpty || old?.ids != config.ids {
            store.setProviders(added.map { ProviderFactory.make($0, settings: settings) }, retaining: retained)
        }
        if old?.ids != config.ids {
            // Status items appear to the left of existing ones.
            items.values.forEach { $0.remove() }
            items = [:]
            for id in config.ids.reversed() {
                items[id] = StatusItemController(id: id, store: store, settings: settings)
            }
        }
        render()
        if old?.pollMinutes != config.pollMinutes {
            store.pollInterval = .seconds(config.pollMinutes * 60)
            store.startPolling(immediately: false)
        }
        for id in added {
            Task { [store] in await store.refresh(id, .automatic) }
        }
    }

    // MARK: - Store → icons

    private func observeStore() {
        withObservationTracking {
            render()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeStore() }
        }
    }

    private func render() {
        let showNumber = settings.showFiveHourNumber
        let iconStyle = settings.iconStyle
        let ringStyle = settings.ringStyle
        let showPercentSign = settings.showPercentSign
        let numberWindow = settings.numberWindow
        let weeklySwitch = settings.numberWeeklySwitch
        let showResetTime = settings.showResetTime
        for (id, item) in items {
            item.update(state: store.state(for: id), showNumber: showNumber, showPercentSign: showPercentSign,
                        numberWindow: numberWindow, weeklySwitch: weeklySwitch, showResetTime: showResetTime,
                        logo: settings.logo(for: id), iconStyle: iconStyle, ringStyle: ringStyle)
        }
    }
}
