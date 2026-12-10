import AppKit
import LeftokenCore
import Observation
@preconcurrency import UserNotifications

/// Low-limit and reset notifications. Decisions come from `LimitAlertTracker` / `ResetReminder` (Core);
/// this class asks for permission, posts and schedules notifications, and opens the popover on a click.
@MainActor
@Observable
final class NotificationController: NSObject {
    static let shared = NotificationController()

    /// Shown in Settings when notifications are turned off for Leftoken.
    private(set) var authorization: UNAuthorizationStatus = .notDetermined

    @ObservationIgnored private let center = UNUserNotificationCenter.current()
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var tracker: LimitAlertTracker
    @ObservationIgnored private var store: UsageStore?
    @ObservationIgnored private var settings: AppSettings = .shared
    @ObservationIgnored private var openPopover: ((ProviderID) -> Void)?
    /// Last snapshot handled per tool, so polling's other state changes don't redo the work.
    @ObservationIgnored private var handled: [ProviderID: UsageSnapshot] = [:]
    @ObservationIgnored private var handledRules: LimitAlertRules?
    /// Pending reset reminders by notification identifier.
    @ObservationIgnored private var scheduledResets: [String: Date] = [:]

    private static let trackerKey = "limitAlertTracker"
    nonisolated private static let providerKey = "provider"

    override private init() {
        tracker = UserDefaults.standard.data(forKey: Self.trackerKey)
            .flatMap { try? JSONDecoder().decode(LimitAlertTracker.self, from: $0) } ?? LimitAlertTracker()
        super.init()
        center.delegate = self
        refreshAuthorization()
    }

    /// Starts watching the store. `openPopover` shows a tool's popover when its notification is clicked.
    func attach(store: UsageStore, settings: AppSettings, openPopover: @escaping (ProviderID) -> Void) {
        self.store = store
        self.settings = settings
        self.openPopover = openPopover
        handled = [:]
        if settings.wantsNotifications { requestAuthorizationIfNeeded() }
        observe()
        #if DEBUG
        if CommandLine.arguments.contains("--test-notification") { postTestNotification() }
        #endif
    }

    #if DEBUG
    /// `--test-notification`: a sample low-limit alert through the normal path (permission, delivery, click).
    private func postTestNotification() {
        Task {
            if await center.notificationSettings().authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            refreshAuthorization()
            let window = UsageWindow(kind: .fiveHour, remainingPercent: 9, resetsAt: .now + 4800)
            post(LimitAlert(provider: settings.enabledProviders.first ?? .claude, window: window, threshold: 10))
        }
    }
    #endif

    // MARK: - Permission

    /// Called when the user turns on a notification setting; shows the system prompt once.
    func requestAuthorizationIfNeeded() {
        Task {
            let status = await center.notificationSettings().authorizationStatus
            if status == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            refreshAuthorization()
        }
    }

    func refreshAuthorization() {
        Task { authorization = await center.notificationSettings().authorizationStatus }
    }

    func openSystemSettings() {
        let id = Bundle.main.bundleIdentifier ?? "com.3tonua.leftoken"
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Store → notifications

    private func observe() {
        withObservationTracking {
            evaluate()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func evaluate() {
        guard let store else { return }
        // Read every input inside the tracking scope so settings changes re-run this too.
        let rules = settings.alertRules
        let notifyOnReset = [true: settings.notifyOnShortReset, false: settings.notifyOnWeeklyReset]
        let demo = settings.useDemoData
        let ids = Set(store.providers.map(\.id))

        var snapshots: [ProviderID: UsageSnapshot] = [:]
        // Reset times stay valid when a later fetch fails (Antigravity closed, offline), so a pending reset
        // reminder is kept; low-limit alerts use fresh numbers only.
        var lastKnown: [ProviderID: UsageSnapshot] = [:]
        for id in ids {
            let state = store.state(for: id)
            // Demo data never notifies.
            guard let snapshot = state.snapshot, !demo else { continue }
            lastKnown[id] = snapshot
            if !state.isStale { snapshots[id] = snapshot }
        }

        tracker.keep(only: ids)
        // New thresholds apply to the current numbers right away.
        if rules != handledRules { handled = [:] }
        handledRules = rules
        for (id, snapshot) in snapshots where handled[id] != snapshot {
            for alert in tracker.evaluate(snapshot, rules: rules) { post(alert) }
        }
        handled = snapshots
        saveTracker()

        // Reset reminders: one pending notification per tool and window (short, weekly), moved when the
        // reset time changes.
        for id in ProviderID.allCases {
            for short in [true, false] {
                let date = notifyOnReset[short] == true
                    ? lastKnown[id].flatMap { ResetReminder.date(for: $0, short: short) } : nil
                let identifier = ResetReminder.identifier(id, short: short)
                guard scheduledResets[identifier] != date else { continue }
                scheduledResets[identifier] = date
                center.removePendingNotificationRequests(withIdentifiers: [identifier])
                if let date, let snapshot = lastKnown[id] {
                    schedule(identifier: identifier, provider: id, title: ResetReminder.title(snapshot, short: short),
                             body: ResetReminder.body, at: date)
                }
            }
        }
    }

    private func post(_ alert: LimitAlert) {
        let content = content(provider: alert.provider, title: alert.title, body: alert.body())
        center.add(UNNotificationRequest(identifier: alert.identifier, content: content, trigger: nil))
    }

    private func schedule(identifier: String, provider: ProviderID, title: String, body: String, at date: Date) {
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(date.timeIntervalSinceNow, 1), repeats: false)
        let request = UNNotificationRequest(
            identifier: identifier, content: content(provider: provider, title: title, body: body), trigger: trigger
        )
        center.add(request)
    }

    private func content(provider: ProviderID, title: String, body: String) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = provider.rawValue
        content.userInfo = [Self.providerKey: provider.rawValue]
        return content
    }

    private func saveTracker() {
        if let data = try? JSONEncoder().encode(tracker) { defaults.set(data, forKey: Self.trackerKey) }
    }
}

extension NotificationController: UNUserNotificationCenterDelegate {
    /// A menu bar app counts as active while its popover or Settings is open; show banners anyway.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard let raw = response.notification.request.content.userInfo[Self.providerKey] as? String,
              let id = ProviderID(rawValue: raw)
        else { return }
        await MainActor.run { openPopover?(id) }
    }
}
