import AppKit
import LeftokenCore
import Observation

enum DisplayMode: String, CaseIterable {
    case ring, number, speedometer
}

/// User preferences, persisted in UserDefaults.
@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()
    static let maxProviders = ProviderSelection.maximum
    static let pollIntervalChoices = [1, 2, 3, 5]
    /// Percent left at which to notify; 0 = off.
    static let alertThresholdChoices = [5, 10, 15, 20]

    /// Ordered left to right in the menu bar.
    private(set) var enabledProviders: [ProviderID] {
        didSet { defaults.set(enabledProviders.map(\.rawValue), forKey: Keys.enabledProviders) }
    }
    var displayMode: DisplayMode {
        didSet { defaults.set(displayMode.rawValue, forKey: Keys.displayMode) }
    }
    var speedWindow: NumberWindowChoice {
        didSet { defaults.set(speedWindow.rawValue, forKey: Keys.speedWindow) }
    }
    var speedScale: SpeedometerScale {
        didSet { defaults.set(speedScale.rawValue, forKey: Keys.speedScale) }
    }
    var speedColors: SpeedometerColors {
        didSet { defaults.set(speedColors.rawValue, forKey: Keys.speedColors) }
    }
    var hourlyMaximum: Int {
        didSet { defaults.set(hourlyMaximum, forKey: Keys.hourlyMaximum) }
    }
    var dailyMaximum: Int {
        didSet { defaults.set(dailyMaximum, forKey: Keys.dailyMaximum) }
    }
    /// Which limit the number shows.
    var numberWindow: NumberWindowChoice {
        didSet { defaults.set(numberWindow.rawValue, forKey: Keys.numberWindow) }
    }
    /// With the 5-hour number: show the weekly one instead at this % left or below; nil = never.
    var numberWeeklySwitch: Int? {
        didSet { defaults.set(numberWeeklySwitch ?? 0, forKey: Keys.numberWeeklySwitch) }
    }
    /// "74%" vs "74" in number mode.
    var showPercentSign: Bool {
        didSet { defaults.set(showPercentSign, forKey: Keys.showPercentSign) }
    }
    /// Number mode: the time until the shown limit resets, in small type under the number.
    var showResetTime: Bool {
        didSet { defaults.set(showResetTime, forKey: Keys.showResetTime) }
    }
    var pollMinutes: Int {
        didSet { defaults.set(pollMinutes, forKey: Keys.pollMinutes) }
    }
    var antigravityPool: AntigravityPool {
        didSet { defaults.set(antigravityPool.rawValue, forKey: Keys.antigravityPool) }
    }
    /// How Claude Code's Keychain item is read: through `/usr/bin/security` (no prompts) or with macOS asking.
    var claudeKeychainAccess: ClaudeKeychainAccess {
        didSet { defaults.set(claudeKeychainAccess.rawValue, forKey: Keys.claudeKeychainAccess) }
    }
    var iconStyle: IconStyle {
        didSet { defaults.set(iconStyle.rawValue, forKey: Keys.iconStyle) }
    }
    /// Chosen logo per tool; tools not in the map use their default logo.
    var logos: [ProviderID: ProviderLogo] {
        didSet { defaults.set(Dictionary(uniqueKeysWithValues: logos.map { ($0.rawValue, $1.rawValue) }), forKey: Keys.logos) }
    }
    var ringStyle: RingStyle {
        didSet { defaults.set(ringStyle.rawValue, forKey: Keys.ringStyle) }
    }
    /// Show mock data for every tool instead of calling providers (UI work). Debug builds only.
    var useDemoData: Bool {
        didSet { defaults.set(useDemoData, forKey: Keys.useDemoData) }
    }

    /// Notify when the 5-hour (or daily) limit has this many percent left; `nil` = off.
    var shortAlertThreshold: Int? {
        didSet { defaults.set(shortAlertThreshold ?? 0, forKey: Keys.shortAlertThreshold) }
    }
    /// Notify when the weekly limit has this many percent left; `nil` = off.
    var weeklyAlertThreshold: Int? {
        didSet { defaults.set(weeklyAlertThreshold ?? 0, forKey: Keys.weeklyAlertThreshold) }
    }
    /// Notify when a used 5-hour (or daily) window resets.
    var notifyOnShortReset: Bool {
        didSet { defaults.set(notifyOnShortReset, forKey: Keys.notifyOnShortReset) }
    }
    var notifyOnWeeklyReset: Bool {
        didSet { defaults.set(notifyOnWeeklyReset, forKey: Keys.notifyOnWeeklyReset) }
    }
    /// Notify about resets only when the limit was low before.
    var notifyOnResetOnlyWhenLow: Bool {
        didSet { defaults.set(notifyOnResetOnlyWhenLow, forKey: Keys.notifyOnResetOnlyWhenLow) }
    }
    /// Any notification is on (permission is needed).
    var wantsNotifications: Bool { alertRules.isEnabled || resetRules.isEnabled }

    var resetRules: ResetReminderRules {
        ResetReminderRules(short: notifyOnShortReset, weekly: notifyOnWeeklyReset, onlyWhenLow: notifyOnResetOnlyWhenLow)
    }

    var alertRules: LimitAlertRules {
        LimitAlertRules(shortThreshold: shortAlertThreshold, weeklyThreshold: weeklyAlertThreshold)
    }

    /// The welcome window was finished once; afterwards the app starts straight in the menu bar.
    var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: Keys.hasCompletedOnboarding) }
    }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // People who used Leftoken before the welcome window existed already have provider settings.
        hasCompletedOnboarding = defaults.object(forKey: Keys.hasCompletedOnboarding) as? Bool
            ?? (defaults.object(forKey: Keys.enabledProviders) != nil)
        let selection = ProviderSelection(stored: defaults.stringArray(forKey: Keys.enabledProviders))
        enabledProviders = selection.ids
        if selection.needsRecovery {
            hasCompletedOnboarding = false
            defaults.set(selection.ids.map(\.rawValue), forKey: Keys.enabledProviders)
            defaults.set(false, forKey: Keys.hasCompletedOnboarding)
        }
        func maximum(_ key: String, fallback: Int) -> Int {
            let value = defaults.integer(forKey: key)
            return SpeedometerScale.customRange.contains(value) ? value : fallback
        }
        displayMode = defaults.string(forKey: Keys.displayMode).flatMap(DisplayMode.init(rawValue:))
            ?? (defaults.bool(forKey: Keys.showFiveHourNumber) ? .number : .ring)
        speedWindow = defaults.string(forKey: Keys.speedWindow).flatMap(NumberWindowChoice.init(rawValue:))
            ?? .short
        speedScale = defaults.string(forKey: Keys.speedScale).flatMap(SpeedometerScale.init(rawValue:))
            ?? .automatic
        let storedColors = defaults.string(forKey: Keys.speedColors)
        if storedColors == "white" || storedColors == "monochrome" {
            speedColors = .menuBar
            defaults.set(SpeedometerColors.menuBar.rawValue, forKey: Keys.speedColors)
        } else {
            speedColors = storedColors.flatMap(SpeedometerColors.init(rawValue:)) ?? .status
        }
        hourlyMaximum = maximum(Keys.hourlyMaximum, fallback: 30)
        dailyMaximum = maximum(Keys.dailyMaximum, fallback: 21)
        showPercentSign = defaults.object(forKey: Keys.showPercentSign) as? Bool ?? true
        showResetTime = defaults.bool(forKey: Keys.showResetTime)
        numberWindow = defaults.string(forKey: Keys.numberWindow).flatMap(NumberWindowChoice.init) ?? .short
        numberWeeklySwitch = Self.alertThreshold(defaults.integer(forKey: Keys.numberWeeklySwitch))
        let minutes = defaults.integer(forKey: Keys.pollMinutes)
        pollMinutes = Self.pollIntervalChoices.contains(minutes) ? minutes : 3
        antigravityPool = defaults.string(forKey: Keys.antigravityPool).flatMap(AntigravityPool.init(rawValue:)) ?? .gemini
        claudeKeychainAccess = defaults.string(forKey: Keys.claudeKeychainAccess)
            .flatMap(ClaudeKeychainAccess.init(rawValue:)) ?? .securityTool
        iconStyle = defaults.string(forKey: Keys.iconStyle).flatMap(IconStyle.init(rawValue:)) ?? .monochrome
        let storedLogos = defaults.dictionary(forKey: Keys.logos) as? [String: String] ?? [:]
        logos = Dictionary(uniqueKeysWithValues: storedLogos.compactMap { key, value in
            guard let id = ProviderID(rawValue: key), let logo = ProviderLogo(rawValue: value),
                  id.logoChoices.contains(logo) else { return nil }
            return (id, logo)
        })
        ringStyle = defaults.string(forKey: Keys.ringStyle).flatMap(RingStyle.init(rawValue:)) ?? .status
        #if DEBUG
        useDemoData = defaults.object(forKey: Keys.useDemoData) as? Bool ?? false
        #else
        useDemoData = false // the toggle is Debug-only; never leave a release stuck on made-up numbers
        #endif
        shortAlertThreshold = Self.alertThreshold(defaults.integer(forKey: Keys.shortAlertThreshold))
        weeklyAlertThreshold = Self.alertThreshold(defaults.integer(forKey: Keys.weeklyAlertThreshold))
        notifyOnShortReset = defaults.bool(forKey: Keys.notifyOnShortReset)
        notifyOnWeeklyReset = defaults.bool(forKey: Keys.notifyOnWeeklyReset)
        notifyOnResetOnlyWhenLow = defaults.bool(forKey: Keys.notifyOnResetOnlyWhenLow)
    }

    private static func alertThreshold(_ stored: Int) -> Int? {
        alertThresholdChoices.contains(stored) ? stored : nil
    }

    func logo(for id: ProviderID) -> ProviderLogo { logos[id] ?? id.defaultLogo }

    func setLogo(_ logo: ProviderLogo, for id: ProviderID) { logos[id] = logo }

    func isEnabled(_ id: ProviderID) -> Bool { enabledProviders.contains(id) }

    func selectProviders(_ ids: [ProviderID]) {
        guard !ids.isEmpty else { return }
        enabledProviders = ProviderSelection(stored: ids.map(\.rawValue)).ids
    }

    func setEnabled(_ id: ProviderID, _ enabled: Bool) {
        if enabled {
            guard !isEnabled(id), enabledProviders.count < Self.maxProviders else { return }
            // Keep the canonical order regardless of the order they were switched on.
            enabledProviders = ProviderID.allCases.filter { $0 == id || isEnabled($0) }
        } else {
            guard ProviderSelection.canDisable(id, in: enabledProviders) else { return }
            enabledProviders.removeAll { $0 == id }
        }
    }

    private enum Keys {
        static let enabledProviders = "enabledProviders"
        static let displayMode = "displayMode"
        static let speedWindow = "speedWindow"
        static let speedScale = "speedScale"
        static let speedColors = "speedColors"
        static let hourlyMaximum = "hourlyMaximum"
        static let dailyMaximum = "dailyMaximum"
        static let showFiveHourNumber = "showFiveHourNumber"
        static let showPercentSign = "showPercentSign"
        static let numberWindow = "numberWindow"
        static let numberWeeklySwitch = "numberWeeklySwitch"
        static let showResetTime = "showResetTime"
        static let pollMinutes = "pollMinutes"
        static let antigravityPool = "antigravityPool"
        static let claudeKeychainAccess = "claudeKeychainAccess"
        static let useDemoData = "useDemoData"
        static let iconStyle = "iconStyle"
        static let ringStyle = "ringStyle"
        static let logos = "logos"
        static let hasCompletedOnboarding = "hasCompletedOnboarding"
        static let shortAlertThreshold = "shortAlertThreshold"
        static let weeklyAlertThreshold = "weeklyAlertThreshold"
        static let notifyOnShortReset = "notifyOnShortReset"
        static let notifyOnWeeklyReset = "notifyOnWeeklyReset"
        static let notifyOnResetOnlyWhenLow = "notifyOnResetOnlyWhenLow"
    }
}

/// How the provider glyph in the center of the ring is drawn.
enum IconStyle: String, CaseIterable, Identifiable {
    /// Follows the menu bar appearance.
    case monochrome
    case monochromeDark
    case monochromeLight
    case color

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .monochrome: "Monochrome (match menu bar)"
        case .monochromeDark: "Monochrome dark"
        case .monochromeLight: "Monochrome light"
        case .color: "Color"
        }
    }
}

extension IconStyle {
    /// Single color for the glyph (and a monochrome ring); `nil` for the color logo.
    var tint: NSColor? {
        switch self {
        case .monochrome: .labelColor // resolved against the menu bar appearance at draw time
        case .monochromeDark: .black
        case .monochromeLight: .white
        case .color: nil
        }
    }
}

enum SpeedometerColors: String, CaseIterable, Identifiable {
    case status, menuBar

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .status: RingStyle.status.displayName
        case .menuBar: "Monochrome (match menu bar)"
        }
    }
}

/// How the ring arcs are colored.
enum RingStyle: String, CaseIterable, Identifiable {
    /// Green / yellow / red by how much is left.
    case status
    /// Same single color as the tool icon (menu bar color, dark or light); fill vs. track shows what is left.
    case monochrome

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .status: "Status (green, yellow, red)"
        case .monochrome: "Monochrome (same as tool icon)"
        }
    }
}

extension ClaudeKeychainAccess {
    var displayName: String {
        switch self {
        case .securityTool: "Without prompts"
        case .keychainAPI: "Ask macOS for access"
        }
    }

    var explanation: String {
        switch self {
        case .securityTool:
            "Reads Claude Code's Keychain item with the system “security” tool, as Claude Code itself does. No password prompts, also after Claude Code renews its sign-in."
        case .keychainAPI:
            "macOS asks to allow Leftoken, and asks again each time Claude Code renews its sign-in. Until you allow it (click Refresh), Claude's limits are not updated."
        }
    }
}
