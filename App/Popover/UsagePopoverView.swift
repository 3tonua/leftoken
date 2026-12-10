import LeftokenCore
import SwiftUI

struct UsagePopoverView: View {
    let id: ProviderID
    let store: UsageStore
    let settings: AppSettings
    /// Pins the clock (README demo); `nil` means the real time.
    var fixedNow: Date?

    var body: some View {
        let state = store.state(for: id)
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(alignment: .leading, spacing: 12) {
                header(state)
                if let error = state.lastError {
                    ErrorNote(title: error, help: state.lastErrorHelp, showingEarlierData: state.snapshot != nil)
                }
                if let snapshot = state.snapshot {
                    ForEach(snapshot.windows, id: \.kind) { window in
                        WindowRow(window: window, now: fixedNow ?? context.date)
                    }
                    .opacity(state.isStale ? 0.5 : 1)
                } else if state.lastError == nil {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                }
                if fixedNow == nil, let version = Updater.shared.availableVersion {
                    updateBanner(version)
                }
                Divider()
                footer(state, now: fixedNow ?? context.date)
            }
            .padding(14)
            .frame(width: 280)
        }
    }

    private func updateBanner(_ version: String) -> some View {
        HStack {
            Label("Leftoken \(version) is available", systemImage: "arrow.down.circle")
                .font(.callout)
            Spacer()
            Button("Update") { Updater.shared.update() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
    }

    private func header(_ state: UsageStore.ProviderState) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Image(settings.logo(for: id).assetName(for: settings.iconStyle == .color ? .color : .monochrome))
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
                .foregroundStyle(.primary)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            Text(id.displayName).font(.headline)
            if let plan = state.snapshot?.planName {
                Text(plan).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if settings.useDemoData {
                Text("Demo").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        return formatter
    }()

    private func footer(_ state: UsageStore.ProviderState, now: Date) -> some View {
        HStack {
            if let updated = state.snapshot?.fetchedAt {
                Text("Updated \(Self.relative.localizedString(for: updated, relativeTo: now))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task { await store.refresh(id) }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .disabled(state.isRefreshing)
            .help("Refresh")
            SettingsLink {
                Image(systemName: "gearshape")
            }
            .simultaneousGesture(TapGesture().onEnded { NSApp.activate() })
            .help("Settings")
            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
            }
            .help("Quit Leftoken")
        }
        .buttonStyle(.borderless)
    }
}

/// Why the data is missing or old, and what to do about it.
private struct ErrorNote: View {
    let title: String
    let help: String?
    let showingEarlierData: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold))
                if let help {
                    // Markdown, so `claude` renders as code.
                    Text(LocalizedStringKey(help))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if showingEarlierData {
                    Text("The numbers below are from the last update. Fresh ones appear on their own once this is fixed.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct WindowRow: View {
    let window: UsageWindow
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.kind.displayName).font(.subheadline)
                Spacer()
                Text("\(Int(window.remainingPercent.rounded()))% left")
                    .font(.subheadline.monospacedDigit().weight(.semibold))
            }
            UsageBar(fraction: window.remainingPercent / 100,
                     color: Color(nsColor: RingRenderer.color(for: window.status)))
            HStack {
                if let resetsAt = window.resetsAt {
                    Text("Resets in \(TimeRemainingFormatter.string(until: resetsAt, now: now)) · \(ResetTimeFormatter.string(resetsAt, now: now))")
                }
                Spacer()
                if let expected = window.expectedRemainingPercent(now: now), window.kind == .weekly {
                    Text(paceText(expected: expected))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    /// Positive delta = more left than schedule.
    private func paceText(expected: Double) -> String {
        let delta = Int((window.remainingPercent - expected).rounded())
        if delta == 0 { return "On pace" }
        return delta > 0 ? "\(delta)% under pace" : "\(-delta)% over pace"
    }
}

/// Remaining quota as a status-colored capsule. Drawn with shapes rather than `ProgressView`, so the
/// color does not fade when the popover is not the key window and the bar renders offscreen (README demo).
private struct UsageBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(color)
                    .frame(width: max(proxy.size.width * min(max(fraction, 0), 1), fraction > 0.005 ? 6 : 0))
            }
        }
        .frame(height: 6)
    }
}
