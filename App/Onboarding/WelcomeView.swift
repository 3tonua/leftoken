import LeftokenCore
import SwiftUI

/// First-launch window: which tools were found, which to show, the Keychain prompt explained, Open at login.
struct WelcomeView: View {
    let settings: AppSettings
    /// Called with the tools to show when the user clicks Start.
    let onStart: ([ProviderID]) -> Void

    @State private var detections: [ProviderDetection.Result] = []
    @State private var selection: Set<ProviderID> = []
    @State private var isDetecting = false
    @State private var launchAtLogin = LaunchAtLogin()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            tools
            if selection.contains(.claude), settings.claudeKeychainAccess == .keychainAPI {
                Label {
                    Text("Next, macOS asks to let Leftoken read the “Claude Code-credentials” Keychain item. Choose **Always Allow**.")
                } icon: {
                    Image(systemName: "key")
                }
                .font(.callout)
            }
            Toggle("Open at login", isOn: Binding(
                get: { launchAtLogin.isOn },
                set: { launchAtLogin.set($0) }
            ))
            Text("Leftoken reads your existing sign-ins on this Mac and sends them only to each tool's own usage endpoint. It never stores, changes or renews them.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Check Again") { detect() }
                    .disabled(isDetecting)
                Spacer()
                Button("Start") { onStart(ProviderID.allCases.filter(selection.contains)) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            launchAtLogin.refresh()
            if settings.hasCompletedOnboarding { selection = Set(settings.enabledProviders) }
            detect()
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            // A sample ring (made-up usage) shows what to look for in the menu bar.
            Image(nsImage: RingRenderer.image(
                layout: RingLayout(snapshot: MockProvider.demoSnapshot(for: .claude), now: .now),
                provider: .claude, logo: settings.logo(for: .claude), iconStyle: .monochrome, dimmed: false
            ))
            .resizable()
            .frame(width: 56, height: 56)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Welcome to Leftoken")
                    .font(.title2.bold())
                Text("Your AI coding limits live in the menu bar, near the clock. There is no Dock icon: click a ring for details, Settings and Quit.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var tools: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Show in the menu bar (up to \(AppSettings.maxProviders))")
                .font(.headline)
            ForEach(ProviderID.allCases) { id in
                let detection = detections.first { $0.id == id }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Toggle(isOn: Binding(
                        get: { selection.contains(id) },
                        set: { isOn in
                            if isOn { selection.insert(id) } else { selection.remove(id) }
                        }
                    )) {
                        Text(id.displayName)
                    }
                    .disabled(!selection.contains(id) && selection.count >= AppSettings.maxProviders)
                    .frame(width: 130, alignment: .leading)
                    status(detection)
                }
            }
        }
    }

    @ViewBuilder
    private func status(_ detection: ProviderDetection.Result?) -> some View {
        if let detection {
            Label {
                Text(LocalizedStringKey(detection.note ?? "Found"))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: detection.isFound ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .foregroundStyle(detection.isFound ? .green : .orange)
            }
            .font(.callout)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func detect() {
        isDetecting = true
        let isFirstRun = detections.isEmpty && !settings.hasCompletedOnboarding
        Task {
            let results = await Task.detached { ProviderDetection().detectAll() }.value
            detections = results
            isDetecting = false
            if isFirstRun {
                // Preselect what was found; nothing found → all, so the rings show how to fix each one.
                let found = results.filter(\.isFound).map(\.id)
                selection = Set((found.isEmpty ? ProviderID.allCases : found).prefix(AppSettings.maxProviders))
            }
        }
    }
}
