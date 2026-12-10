import AppKit
import SwiftUI

@main
struct MetrotokenApp: App {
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
        statusBar = StatusBarController(settings: .shared)
    }
}
