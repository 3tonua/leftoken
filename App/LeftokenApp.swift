import AppKit
import SwiftUI

@main
struct LeftokenApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            SettingsView(settings: AppSettings.shared)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusBar: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if let directory = DemoRenderer.outputDirectory(from: CommandLine.arguments) {
            Task {
                await DemoRenderer.run(to: directory)
                NSApp.terminate(nil)
            }
            return
        }
        #endif
        _ = Updater.shared // starts Sparkle's scheduled checks
        let settings = AppSettings.shared
        #if DEBUG
        if CommandLine.arguments.contains("--show-welcome") { settings.hasCompletedOnboarding = false }
        #endif
        WelcomeWindowController.shared.onFinish = { [weak self] in self?.startStatusBar() }
        if settings.hasCompletedOnboarding {
            startStatusBar()
        } else {
            // Explain the Keychain prompt and pick tools before the first fetch.
            WelcomeWindowController.shared.show(settings: settings)
        }
    }

    private var recoveryWindow: NSWindow?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag, let statusBar, !statusBar.hasVisibleItems else { return true }
        sender.activate(ignoringOtherApps: true)
        if recoveryWindow == nil {
            let view = SettingsView(settings: AppSettings.shared)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "Leftoken Settings"
            window.isReleasedWhenClosed = false
            window.center()
            recoveryWindow = window
        }
        recoveryWindow?.makeKeyAndOrderFront(nil)
        return false
    }

    private func startStatusBar() {
        guard statusBar == nil else { return }
        statusBar = StatusBarController(settings: .shared)
    }
}
