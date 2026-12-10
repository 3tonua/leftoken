import AppKit
import LeftokenCore
import Observation

/// Owns the usage store and one status item per enabled provider; keeps both in sync with settings.
@MainActor
final class StatusBarController {
    private let settings: AppSettings
    private let store: UsageStore
    private var items: [ProviderID: StatusItemController] = [:]

    init(settings: AppSettings) {
        self.settings = settings
        store = UsageStore(providers: [])
        observeSettings()
        observeStore()
        NotificationController.shared.attach(store: store, settings: settings) { [weak self] id in
            self?.items[id]?.showPopover()
        }
    }

    // MARK: - Settings → providers and items

    /// The settings that require rebuilding providers and items.
    private struct ProviderConfig: Equatable {
        var ids: [ProviderID]
        var pollMinutes: Int
        var antigravityPool: AntigravityPool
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
                useDemoData: settings.useDemoData
            )
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeSettings() }
        }
        guard config != appliedConfig else { return }
        appliedConfig = config
        apply(config)
    }

    private func apply(_ config: ProviderConfig) {
        store.pollInterval = .seconds(config.pollMinutes * 60)
        store.setProviders(config.ids.map { ProviderFactory.make($0, settings: settings) })

        // Re-create all items so the menu bar order always matches settings.
        // New status items appear to the left of existing ones, so add them right to left.
        items.values.forEach { $0.remove() }
        items = [:]
        for id in config.ids.reversed() {
            items[id] = StatusItemController(id: id, store: store, settings: settings)
        }
        render()
        store.startPolling()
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
        for (id, item) in items {
            item.update(state: store.state(for: id), showNumber: showNumber, showPercentSign: showPercentSign, logo: settings.logo(for: id),
                        iconStyle: iconStyle, ringStyle: ringStyle)
        }
    }
}
