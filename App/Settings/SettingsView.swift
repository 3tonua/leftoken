import LeftokenCore
import SwiftUI

struct SettingsView: View {
    @Bindable var settings: AppSettings
    @State private var launchAtLogin = LaunchAtLogin()

    var body: some View {
        Form {
            Section {
                Toggle("Open at login", isOn: Binding(
                    get: { launchAtLogin.isOn },
                    set: { launchAtLogin.set($0) }
                ))
            } footer: {
                if launchAtLogin.needsApproval {
                    HStack {
                        Text("Allow Leftoken in Login Items to finish.")
                        Button("Open Login Items…") { launchAtLogin.openLoginItemsSettings() }
                            .buttonStyle(.link)
                    }
                } else if let error = launchAtLogin.lastError {
                    Text(error)
                }
            }
            .onAppear { launchAtLogin.refresh() }

            Section {
                LabeledContent("Welcome window") {
                    Button("Show Welcome…") { WelcomeWindowController.shared.show(settings: settings) }
                }
            } footer: {
                Text("Checks which tools are signed in on this Mac.")
            }

            Section {
                ForEach(ProviderID.allCases) { id in
                    Toggle(id.displayName, isOn: Binding(
                        get: { settings.isEnabled(id) },
                        set: { settings.setEnabled(id, $0) }
                    ))
                    .disabled(!settings.isEnabled(id) && settings.enabledProviders.count >= AppSettings.maxProviders)
                }
            } header: {
                Text("Menu bar")
            } footer: {
                Text("Up to \(AppSettings.maxProviders) tools, one icon each.")
            }

            Section("Logos") {
                ForEach(ProviderID.allCases) { id in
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

            Section("Display") {
                Picker("Tool icon", selection: $settings.iconStyle) {
                    ForEach(IconStyle.allCases) { Text($0.displayName).tag($0) }
                }
                Toggle("Show 5-hour remaining as a number instead of the ring", isOn: $settings.showFiveHourNumber)
                Toggle("Show % sign", isOn: $settings.showPercentSign)
                    .disabled(!settings.showFiveHourNumber)
                Picker(settings.showFiveHourNumber ? "Number colors" : "Ring colors", selection: $settings.ringStyle) {
                    ForEach(RingStyle.allCases) { Text($0.displayName).tag($0) }
                }
                Picker("Refresh every", selection: $settings.pollMinutes) {
                    ForEach(AppSettings.pollIntervalChoices, id: \.self) { Text("\($0) min").tag($0) }
                }
                Toggle("Use demo data", isOn: $settings.useDemoData)
            }

            Section("Antigravity") {
                Picker("Quota pool", selection: $settings.antigravityPool) {
                    ForEach(AntigravityPool.allCases) { Text($0.displayName).tag($0) }
                }
            }

            Section {
                Text("Leftoken reads your existing sign-ins locally and only sends them to each tool's own usage endpoint. Nothing is stored or sent anywhere else.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }
}
