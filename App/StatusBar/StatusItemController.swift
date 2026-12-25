import AppKit
import LeftokenCore
import SwiftUI

/// One menu bar icon and its popover.
@MainActor
final class StatusItemController: NSObject {
    let id: ProviderID
    private let item: NSStatusItem
    var isVisible: Bool { item.isVisible }
    private let popover = NSPopover()
    private let store: UsageStore

    init(id: ProviderID, store: UsageStore, settings: AppSettings) {
        self.id = id
        self.store = store
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        item.autosaveName = "leftoken.\(id.rawValue)"
        if let button = item.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.imagePosition = .imageOnly
        }
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = NSHostingController(
            rootView: UsagePopoverView(id: id, store: store, settings: settings)
        )
    }

    private var animation: Task<Void, Never>?
    private var displayedFraction: Double?

    func update(state: UsageStore.ProviderState, settings: AppSettings, now: Date = .now) {
        guard let button = item.button else { return }
        let dimmed = state.isStale || state.snapshot == nil
        let logo = settings.logo(for: id)
        let iconStyle = settings.iconStyle
        let ringStyle = settings.ringStyle
        animation?.cancel()
        animation = nil
        let summary = tooltip(for: state, now: now)
        button.toolTip = summary
        if settings.displayMode != .speedometer { displayedFraction = nil }

        switch settings.displayMode {
        case .number:
            let numberWindow = settings.numberWindow
            let weeklySwitch = settings.numberWeeklySwitch
            let snapshot = state.snapshot?.current(now: now)
            let label = NumberLabel(
                window: snapshot?.numberWindow(numberWindow, switchToWeeklyAt: weeklySwitch),
                weeklyMark: snapshot?.numberSwitchedToWeekly(numberWindow, switchToWeeklyAt: weeklySwitch) ?? false,
                showPercentSign: settings.showPercentSign, showResetTime: settings.showResetTime,
                iconStyle: iconStyle, ringStyle: ringStyle, dimmed: dimmed, now: now
            )
            let glyph = RingRenderer.glyphImage(provider: id, logo: logo, iconStyle: iconStyle, dimmed: dimmed)
            if let stacked = label.stackedImage(glyph: glyph) {
                stacked.accessibilityDescription = "\(id.displayName) \(label.number)"
                button.image = stacked
                button.title = ""
                button.imagePosition = .imageOnly
            } else {
                button.image = glyph
                button.attributedTitle = label.title
                button.imagePosition = .imageLeft
                button.imageHugsTitle = true
            }
        case .ring:
            button.image = RingRenderer.image(
                layout: RingLayout(snapshot: state.snapshot, now: now),
                provider: id,
                logo: logo,
                iconStyle: iconStyle,
                ringStyle: ringStyle,
                dimmed: dimmed
            )
            button.title = ""
            button.imagePosition = .imageOnly
        case .speedometer:
            let old = state.snapshot.map { now.timeIntervalSince($0.fetchedAt) >= UsageStore.quietRateLimitAge } ?? false
            let layout = SpeedometerLayout(snapshot: state.snapshot, rates: state.rates, choice: settings.speedWindow,
                                           scale: settings.speedScale, hourly: settings.hourlyMaximum,
                                           daily: settings.dailyMaximum, stale: dimmed || old, now: now)
            button.title = ""
            button.imagePosition = .imageOnly
            let description = speedDescription(layout)
            button.toolTip = summary + "\n" + description
            let colors = settings.speedColors
            let draw: (Double?) -> Void = { [weak self, weak button] fraction in
                self?.displayedFraction = fraction
                let image = SpeedometerRenderer.image(layout: layout, fraction: fraction, logo: logo,
                                                      iconStyle: iconStyle, colors: colors)
                image.accessibilityDescription = "\(self?.id.displayName ?? "") \(description)"
                button?.image = image
            }
            guard let from = displayedFraction, let to = layout.fraction, from != to,
                  !layout.dimmed, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
                draw(layout.fraction)
                return
            }
            animation = Task { @MainActor in
                let start = CACurrentMediaTime()
                while !Task.isCancelled {
                    let elapsed = CACurrentMediaTime() - start
                    draw(SpeedometerLayout.interpolate(from: from, to: to, elapsed: elapsed))
                    if elapsed >= SpeedometerLayout.animationDuration { break }
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
        }
    }

    private func speedDescription(_ layout: SpeedometerLayout) -> String {
        guard let kind = layout.kind else { return "Waiting for usage data" }
        if layout.exhausted { return "\(kind.displayName) limit reached" }
        let unit = kind == .weekly ? "%/day" : "%/h"
        func format(_ value: Double) -> String {
            if value > 0 && value < 0.01 { return "<" + 0.01.formatted() + unit }
            return value.formatted(.number.precision(.fractionLength(0...2))) + unit
        }
        let label = layout.usesWindowAverage ? "Average since window start" : (layout.dimmed ? "Last speed" : "Speed")
        let period = layout.recentInterval.map { " (" + MeasurementPeriodFormatter.string($0) + ")" } ?? ""
        let speed = layout.rate.map { "\(label)\(period): \(format($0))" } ?? "Collecting usage data"
        let budget = layout.budget.map { "\nBudget: \(format($0))" } ?? ""
        let center = layout.scale == .custom ? "" : "\nScale center: " + format(layout.maximum / 3)
        return speed + budget + center + "\nScale maximum: " + format(layout.maximum)
    }

    func remove() {
        animation?.cancel()
        popover.performClose(nil)
        NSStatusBar.system.removeStatusItem(item)
    }

    /// Opens the popover (from a notification click).
    func showPopover() {
        guard let button = item.button, !popover.isShown else { return }
        NSApp.activate(ignoringOtherApps: true)
        togglePopover(button)
    }

    @objc private func togglePopover(_ sender: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            refreshIfOld()
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            let window = popover.contentViewController?.view.window
            window?.makeKey()
            // Don't open with a button focused.
            window?.makeFirstResponder(nil)
        }
    }

    /// Opening the popover fetches fresh numbers unless they are under 2 minutes old (or the last attempt
    /// was moments ago): opening it often must not hit the provider's rate limit. Automatic, so a
    /// provider's rate-limit backoff still holds (the Refresh button bypasses it).
    private func refreshIfOld() {
        let state = store.state(for: id)
        guard !state.isRefreshing else { return }
        let now = Date.now
        if let fetched = state.snapshot?.fetchedAt, now.timeIntervalSince(fetched) < 120 { return }
        if let last = state.lastAttempt, now.timeIntervalSince(last) < 30 { return }
        Task { await store.refresh(id, .automatic) }
    }

    private func tooltip(for state: UsageStore.ProviderState, now: Date) -> String {
        guard let snapshot = state.snapshot else {
            return "\(id.displayName): \(state.lastError ?? "loading…")" + (state.lastError == nil ? "" : ". Click for details.")
        }
        let parts = snapshot.current(now: now).windows.map { window in
            let reset = window.resetsAt.map { ", resets \(ResetTimeFormatter.string($0, now: now))" } ?? ""
            return "\(window.kind.displayName) \(Int(window.remainingPercent.rounded()))% left\(reset)"
        }
        let summary = "\(id.displayName) — " + parts.joined(separator: "; ")
        // Old numbers look current at a glance; say why they stopped updating.
        guard let error = state.lastError else { return summary }
        return "\(id.displayName): \(error). Showing data from "
            + RelativeDateTimeFormatter().localizedString(for: snapshot.fetchedAt, relativeTo: now)
            + ". Click for details.\n" + summary
    }
}
