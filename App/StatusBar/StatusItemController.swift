import AppKit
import MetrotokenCore
import SwiftUI

/// One menu bar icon and its popover.
@MainActor
final class StatusItemController: NSObject {
    let id: ProviderID
    private let item: NSStatusItem
    private let popover = NSPopover()

    init(id: ProviderID, store: UsageStore, settings: AppSettings) {
        self.id = id
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        item.autosaveName = "metrotoken.\(id.rawValue)"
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

    func update(state: UsageStore.ProviderState, showNumber: Bool, iconStyle: IconStyle, ringStyle: RingStyle, now: Date = .now) {
        guard let button = item.button else { return }
        let layout = RingLayout(snapshot: state.snapshot, now: now)
        button.image = RingRenderer.image(
            layout: layout,
            provider: id,
            iconStyle: iconStyle,
            ringStyle: ringStyle,
            dimmed: state.isStale || state.snapshot == nil
        )

        if showNumber, let short = state.snapshot?.shortWindow {
            button.attributedTitle = NSAttributedString(
                string: "\(Int(short.remainingPercent.rounded()))",
                attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)]
            )
            button.imagePosition = .imageLeft
        } else {
            button.title = ""
            button.imagePosition = .imageOnly
        }
        button.toolTip = tooltip(for: state, now: now)
    }

    func remove() {
        popover.performClose(nil)
        NSStatusBar.system.removeStatusItem(item)
    }

    @objc private func togglePopover(_ sender: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func tooltip(for state: UsageStore.ProviderState, now: Date) -> String {
        guard let snapshot = state.snapshot else {
            return "\(id.displayName): \(state.lastError ?? "loading…")"
        }
        let parts = snapshot.windows.map { "\($0.kind.displayName) \(Int($0.remainingPercent.rounded()))% left" }
        return "\(id.displayName) — " + parts.joined(separator: ", ")
    }
}
