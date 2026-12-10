import Observation
import ServiceManagement

/// "Open at login", backed by the system's login items (not UserDefaults), so it stays in sync with
/// System Settings → General → Login Items.
@MainActor
@Observable
final class LaunchAtLogin {
    private(set) var status: SMAppService.Status
    private(set) var lastError: String?

    init() {
        status = SMAppService.mainApp.status
    }

    /// On, or on and waiting for the user to allow it in System Settings.
    var isOn: Bool { status == .enabled || status == .requiresApproval }

    var needsApproval: Bool { status == .requiresApproval }

    func set(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        refresh()
    }

    /// The user may change it in System Settings while our window is closed.
    func refresh() {
        status = SMAppService.mainApp.status
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
