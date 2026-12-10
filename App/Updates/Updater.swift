import AppKit
import Observation
import Sparkle

/// In-app updates via Sparkle, without Sparkle's windows: checks run quietly in the background, a found update
/// is downloaded silently, the popover and Settings show "Leftoken X is available", and **Update** installs it
/// and relaunches. The feed (`SUFeedURL`) and public key (`SUPublicEDKey`) are in Info.plist;
/// scripts/release.sh signs each release zip and attaches `appcast.xml` to the GitHub release.
@MainActor
@Observable
final class Updater: NSObject {
    static let shared = Updater()

    enum Status: Equatable {
        case idle
        case checking
        case upToDate
        /// `ready`: downloaded, so Update installs right away.
        case available(version: String, ready: Bool)
        case failed(String)
    }

    private(set) var status: Status = .idle

    @ObservationIgnored private var controller: SPUStandardUpdaterController!
    @ObservationIgnored private var installNow: (() -> Void)?

    private var updater: SPUUpdater { controller.updater }

    override private init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        #if DEBUG
        // Debug builds are not in any appcast; check only on request.
        updater.automaticallyChecksForUpdates = false
        #endif
        controller.startUpdater()
        // Sparkle's schedule is "once a day since the last check"; also check at every launch.
        if updater.automaticallyChecksForUpdates {
            DispatchQueue.main.async { [self] in
                if updater.canCheckForUpdates { updater.checkForUpdatesInBackground() }
            }
        }
    }

    var availableVersion: String? {
        if case .available(let version, _) = status { version } else { nil }
    }

    /// Background checks (at launch and daily) and silent downloads go together.
    var automaticallyChecksForUpdates: Bool {
        get {
            access(keyPath: \.automaticallyChecksForUpdates)
            return updater.automaticallyChecksForUpdates
        }
        set {
            withMutation(keyPath: \.automaticallyChecksForUpdates) {
                updater.automaticallyChecksForUpdates = newValue
                updater.automaticallyDownloadsUpdates = newValue
            }
        }
    }

    /// Settings → Check Now: quiet, the result shows as `status`.
    func checkNow() {
        guard updater.canCheckForUpdates else { return }
        status = .checking
        updater.checkForUpdatesInBackground()
    }

    /// The Update button: install the downloaded update and relaunch; if it isn't downloaded yet,
    /// fall back to Sparkle's own window, which downloads and installs it.
    func update() {
        if let installNow {
            installNow()
        } else {
            NSApp.activate(ignoringOtherApps: true)
            controller.checkForUpdates(nil)
        }
    }

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }
}

extension Updater: SPUUpdaterDelegate {
    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        Task { @MainActor in
            if case .available(let known, true) = status, known == version { return }
            status = .available(version: version, ready: false)
        }
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        Task { @MainActor in status = .upToDate }
    }

    /// Downloaded and ready: keep the handler so Update installs now instead of at quit.
    nonisolated func updater(
        _ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        let version = item.displayVersionString
        nonisolated(unsafe) let install = immediateInstallHandler
        Task { @MainActor in
            installNow = install
            status = .available(version: version, ready: true)
        }
        return true
    }

    nonisolated func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        let message = error.localizedDescription
        let code = (error as NSError).code
        Task { @MainActor in
            // "No update" also arrives as an abort for some checks; keep the friendlier state.
            if code == Int(SUError.noUpdateError.rawValue) {
                status = .upToDate
            } else if status == .checking {
                status = .failed(message)
            }
        }
    }
}

/// Scheduled checks never open Sparkle's window; the app shows the update in its own UI instead.
extension Updater: SPUStandardUserDriverDelegate {
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        false
    }
}
