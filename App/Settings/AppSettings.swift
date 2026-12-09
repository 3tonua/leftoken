import Foundation
import MetrotokenCore
import Observation

/// User preferences, persisted in UserDefaults.
@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()
    static let maxProviders = 3
    static let pollIntervalChoices = [2, 3, 5]

    /// Ordered left to right in the menu bar.
    var enabledProviders: [ProviderID] {
        didSet { defaults.set(enabledProviders.map(\.rawValue), forKey: Keys.enabledProviders) }
    }
    var showFiveHourNumber: Bool {
        didSet { defaults.set(showFiveHourNumber, forKey: Keys.showFiveHourNumber) }
    }
    var pollMinutes: Int {
        didSet { defaults.set(pollMinutes, forKey: Keys.pollMinutes) }
    }
    var antigravityPool: AntigravityPool {
        didSet { defaults.set(antigravityPool.rawValue, forKey: Keys.antigravityPool) }
    }
    var iconStyle: IconStyle {
        didSet { defaults.set(iconStyle.rawValue, forKey: Keys.iconStyle) }
    }
    /// Show mock data for every tool instead of calling providers (UI work, screenshots).
    var useDemoData: Bool {
        didSet { defaults.set(useDemoData, forKey: Keys.useDemoData) }
    }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.stringArray(forKey: Keys.enabledProviders)?.compactMap(ProviderID.init(rawValue:))
        enabledProviders = stored ?? ProviderID.allCases
        showFiveHourNumber = defaults.object(forKey: Keys.showFiveHourNumber) as? Bool ?? false
        let minutes = defaults.integer(forKey: Keys.pollMinutes)
        pollMinutes = Self.pollIntervalChoices.contains(minutes) ? minutes : 3
        antigravityPool = defaults.string(forKey: Keys.antigravityPool).flatMap(AntigravityPool.init(rawValue:)) ?? .claudeGPT
        iconStyle = defaults.string(forKey: Keys.iconStyle).flatMap(IconStyle.init(rawValue:)) ?? .monochrome
        useDemoData = defaults.object(forKey: Keys.useDemoData) as? Bool ?? false
    }

    func isEnabled(_ id: ProviderID) -> Bool { enabledProviders.contains(id) }

    func setEnabled(_ id: ProviderID, _ enabled: Bool) {
        if enabled {
            guard !isEnabled(id), enabledProviders.count < Self.maxProviders else { return }
            // Keep the canonical order regardless of the order they were switched on.
            enabledProviders = ProviderID.allCases.filter { $0 == id || isEnabled($0) }
        } else {
            enabledProviders.removeAll { $0 == id }
        }
    }

    private enum Keys {
        static let enabledProviders = "enabledProviders"
        static let showFiveHourNumber = "showFiveHourNumber"
        static let pollMinutes = "pollMinutes"
        static let antigravityPool = "antigravityPool"
        static let useDemoData = "useDemoData"
        static let iconStyle = "iconStyle"
    }
}

/// How the provider glyph in the center of the ring is drawn. The ring itself always uses status colors.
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
