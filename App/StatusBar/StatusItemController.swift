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

    /// Ring mode: the two-arc ring around the logo. Number mode (`showNumber`): the logo and the remaining
    /// number, no ring; with `showResetTime`, the time until the reset under the number.
    func update(
        state: UsageStore.ProviderState,
        showNumber: Bool,
        showPercentSign: Bool,
        numberWindow: NumberWindowChoice,
        weeklySwitch: Int?,
        showResetTime: Bool,
        logo: ProviderLogo,
        iconStyle: IconStyle,
        ringStyle: RingStyle,
        now: Date = .now
    ) {
        guard let button = item.button else { return }
        let dimmed = state.isStale || state.snapshot == nil

        if showNumber {
            let snapshot = state.snapshot?.current(now: now)
            let label = NumberLabel(
                window: snapshot?.numberWindow(numberWindow, switchToWeeklyAt: weeklySwitch),
                weeklyMark: snapshot?.numberSwitchedToWeekly(numberWindow, switchToWeeklyAt: weeklySwitch) ?? false,
                showPercentSign: showPercentSign, showResetTime: showResetTime,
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
        } else {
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
        }
        button.toolTip = tooltip(for: state, now: now)
    }

    func remove() {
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
