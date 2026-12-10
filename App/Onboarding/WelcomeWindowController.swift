import AppKit
import LeftokenCore
import SwiftUI

/// Shows the welcome window: on first launch, and again from Settings.
@MainActor
final class WelcomeWindowController: NSObject, NSWindowDelegate {
    static let shared = WelcomeWindowController()

    /// Called after the window closes (Start or the close button); the app starts its menu bar items here.
    var onFinish: (() -> Void)?

    private var window: NSWindow?

    func show(settings: AppSettings = .shared) {
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let view = WelcomeView(settings: settings) { [weak self] providers in
            settings.enabledProviders = providers
            self?.window?.close()
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "Welcome to Leftoken"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // Closing without Start keeps the current (default) tool selection.
        AppSettings.shared.hasCompletedOnboarding = true
        window = nil
        onFinish?()
    }
}
