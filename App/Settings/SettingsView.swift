import LeftokenCore
import SwiftUI

struct SettingsView: View {
    @Bindable var settings: AppSettings
    @State private var launchAtLogin = LaunchAtLogin()
    private let notifications = NotificationController.shared
    @Bindable private var updater = Updater.shared

    enum Tab: String, CaseIterable {
        case general = "General"
        case appearance = "Appearance"
        case notifications = "Notifications"

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .appearance: "paintbrush"
            case .notifications: "bell.badge"
            }
        }
    }

    /// Renders a single tab's form without the tab bar (`--render-demo`, to check sizes).
    var onlyTab: Tab?

    var body: some View {
        if let onlyTab {
            form(onlyTab)
        } else {
            // Tabs, like other Mac apps: one long form no longer fits a 14" screen.
            TabView {
                ForEach(Tab.allCases, id: \.self) { tab in
                    form(tab).tabItem { Label(tab.rawValue, systemImage: tab.symbol) }
                }
            }
        }
    }

    private func form(_ tab: Tab) -> some View {
        Form {
            switch tab {
            case .general:
                general
                menuBar
                claude
                privacy
            case .appearance:
                display
                logos
                antigravity
            case .notifications:
                notificationsSection
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Sections

    private var general: some View {
        Section {
            Toggle("Open at login", isOn: Binding(
                get: { launchAtLogin.isOn },
                set: { launchAtLogin.set($0) }
            ))
            LabeledContent("Welcome window") {
                Button("Show Welcome…") { WelcomeWindowController.shared.show(settings: settings) }
            }
            Toggle("Check for updates automatically", isOn: $updater.automaticallyChecksForUpdates)
            LabeledContent {
                if updater.availableVersion != nil {
                    Button("Update") { updater.update() }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Check Now") { updater.checkNow() }
                        .disabled(updater.status == .checking)
                }
            } label: {
                Text("Version \(Updater.currentVersion)")
                Text(updateStatus)
            }
        } header: {
            Text("General")
        } footer: {
            if launchAtLogin.needsApproval {
                HStack {
                    Text("Allow Leftoken in Login Items to finish.")
                    Button("Open Login Items…") { launchAtLogin.openLoginItemsSettings() }
                        .buttonStyle(.link)
                }
            } else if let error = launchAtLogin.lastError {
                Text(error)
            } else {
                Text("The welcome window checks which tools are signed in on this Mac.")
            }
        }
        .onAppear { launchAtLogin.refresh() }
    }

    private var menuBar: some View {
        Section {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 2), spacing: 10) {
                ForEach(ProviderID.allCases) { id in
                    Toggle(id.displayName, isOn: Binding(
                        get: { settings.isEnabled(id) },
                        set: { settings.setEnabled(id, $0) }
                    ))
                    .disabled(settings.isEnabled(id)
                              ? !ProviderSelection.canDisable(id, in: settings.enabledProviders)
                              : settings.enabledProviders.count >= AppSettings.maxProviders)
                }
            }
            .toggleStyle(.checkbox)
            Picker("Refresh every", selection: $settings.pollMinutes) {
                ForEach(AppSettings.pollIntervalChoices, id: \.self) { Text("\($0) min").tag($0) }
            }
        } header: {
            Text("Menu bar")
        } footer: {
            Text("Up to \(AppSettings.maxProviders) tools, one icon each.")
        }
    }

    private var logos: some View {
        Section("Logos") {
            ForEach(ProviderID.allCases.filter { $0.logoChoices.count > 1 }) { id in
                Picker(id.displayName, selection: Binding(
                    get: { settings.logo(for: id) },
                    set: { settings.setLogo($0, for: id) }
                )) {
                    ForEach(id.logoChoices) { logo in
                        Label {
                            Text(logo.displayName)
                        } icon: {
                            Image(logo.rawValue).renderingMode(.template)
                        }
                        .tag(logo)
                    }
                }
            }
        }
    }

    private var antigravity: some View {
        Section {
            Picker("Quota pool", selection: $settings.antigravityPool) {
                ForEach(AntigravityPool.allCases) { Text($0.displayName).tag($0) }
            }
        } header: {
            Text("Antigravity")
        } footer: {
            Text("Antigravity limits Gemini and Claude / GPT models separately; show the one you use.")
        }
    }

    private var display: some View {
        Section("Display") {
            Picker("Tool icon", selection: $settings.iconStyle) {
                ForEach(IconStyle.allCases) { Text($0.displayName).tag($0) }
            }
            Picker("Display mode", selection: $settings.displayMode) {
                ForEach(DisplayMode.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            .pickerStyle(.segmented)
            if settings.displayMode == .number {
                Picker("Number shows", selection: $settings.numberWindow) {
                    ForEach(NumberWindowChoice.allCases) { Text($0.displayName).tag($0) }
                }
                Picker("Switch to weekly", selection: $settings.numberWeeklySwitch) {
                    Text("Never").tag(Int?.none)
                    ForEach(AppSettings.alertThresholdChoices, id: \.self) { Text("At \($0)% left").tag(Int?.some($0)) }
                }
                .disabled(settings.numberWindow != .short)
                .help("Show the weekly limit instead of the 5-hour one once the weekly one is this low, marked with a small W.")
                Toggle("Show % sign", isOn: $settings.showPercentSign)
                Toggle("Show time until reset", isOn: $settings.showResetTime)
                    .help("In small type under the number, for the limit it shows.")
            }
            if settings.displayMode == .speedometer {
                speedControls
            } else {
                Picker(settings.displayMode == .number ? "Number colors" : "Ring colors", selection: $settings.ringStyle) {
                    ForEach(RingStyle.allCases) { Text($0.displayName).tag($0) }
                }
            }
            #if DEBUG
            Toggle("Use demo data", isOn: $settings.useDemoData)
            #endif
        }
    }

    @ViewBuilder private var speedControls: some View {
        let weekly = settings.speedWindow == .weekly
        let unit = weekly ? "%/day" : "%/h"
        Picker("Usage window", selection: $settings.speedWindow) {
            ForEach(NumberWindowChoice.allCases) { Text($0.displayName).tag($0) }
        }
        Picker("Scale", selection: $settings.speedScale) {
            ForEach(SpeedometerScale.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
        }
        .help(settings.speedScale == .custom
              ? "Linear scale up to your chosen maximum."
              : "The nonlinear dial reaches 3× the center rate. Any measured usage moves the needle off zero.")
        switch settings.speedScale {
        case .automatic:
            let normal = SpeedometerScale.normalRate(for: weekly ? .weekly : .fiveHour)
            let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1))
            let maximum = SpeedometerScale.automatic.maximum(for: weekly ? .weekly : .fiveHour, budget: nil, custom: 0)
            LabeledContent("Center (even pace)", value: normal.formatted(format) + unit)
            LabeledContent("Maximum rate", value: maximum.formatted(format) + unit)
        case .adaptive:
            Text("The center follows each tool’s budget, with a maximum of 3× the budget. Without a budget the dial uses Automatic.")
                .font(.caption).foregroundStyle(.secondary)
        case .custom:
            let maximum = weekly ? $settings.dailyMaximum : $settings.hourlyMaximum
            HStack {
                Text("Maximum rate")
                Spacer()
                Text(String(maximum.wrappedValue) + unit).monospacedDigit()
                Stepper("Maximum rate", value: maximum, in: SpeedometerScale.customRange)
                    .labelsHidden()
                    .accessibilityValue(String(maximum.wrappedValue) + unit)
            }
        }
        Picker("Scale colors", selection: $settings.speedColors) {
            ForEach(SpeedometerColors.allCases) { Text($0.displayName).tag($0) }
        }
    }

    private var notificationsSection: some View {
        Section {
            alertPicker("5-hour limit", selection: $settings.shortAlertThreshold)
            alertPicker("Weekly limit", selection: $settings.weeklyAlertThreshold)
            Toggle("When the 5-hour limit resets", isOn: $settings.notifyOnShortReset)
            Toggle("When the weekly limit resets", isOn: $settings.notifyOnWeeklyReset)
            Picker("Notify about resets", selection: $settings.notifyOnResetOnlyWhenLow) {
                Text("Always").tag(false)
                Text("Only if \(Int(ResetReminder.lowPercent))% or less was left").tag(true)
            }
            .disabled(!settings.resetRules.isEnabled)
        } header: {
            Text("Notifications")
        } footer: {
            if notifications.authorization == .denied, settings.wantsNotifications {
                HStack {
                    Text("Notifications are off for Leftoken.")
                    Button("Open Notification Settings…") { notifications.openSystemSettings() }
                        .buttonStyle(.link)
                }
            } else {
                Text("Once per window, when this much is left. Tools with a daily limit use the 5-hour setting.")
            }
        }
        .onAppear { notifications.refreshAuthorization() }
        .onChange(of: settings.alertRules) { if settings.alertRules.isEnabled { notifications.requestAuthorizationIfNeeded() } }
        .onChange(of: settings.notifyOnShortReset) { if settings.notifyOnShortReset { notifications.requestAuthorizationIfNeeded() } }
        .onChange(of: settings.notifyOnWeeklyReset) { if settings.notifyOnWeeklyReset { notifications.requestAuthorizationIfNeeded() } }
    }

    private var claude: some View {
        Section {
            Picker("Read the Keychain", selection: $settings.claudeKeychainAccess) {
                ForEach(ClaudeKeychainAccess.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
        } header: {
            Text("Claude Code sign-in")
        } footer: {
            Text(settings.claudeKeychainAccess.explanation)
        }
    }

    private var privacy: some View {
        Section {
            Text("Leftoken reads your existing sign-ins locally and only sends them to each tool's own usage endpoint. Tokens are never saved. Codex requires an official ChatGPT server.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var updateStatus: String {
        switch updater.status {
        case .idle: "Updates come from GitHub releases."
        case .checking: "Checking…"
        case .upToDate: "Leftoken is up to date."
        case .available(let version, _): "Leftoken \(version) is available."
        case .failed(let message): message
        }
    }

    private func alertPicker(_ title: String, selection: Binding<Int?>) -> some View {
        Picker(title, selection: selection) {
            Text("Off").tag(Int?.none)
            ForEach(AppSettings.alertThresholdChoices, id: \.self) { Text("\($0)% left").tag(Int?.some($0)) }
        }
    }
}
