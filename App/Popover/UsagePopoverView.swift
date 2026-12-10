import MetrotokenCore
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
                if let snapshot = state.snapshot {
                    ForEach(snapshot.windows, id: \.kind) { window in
                        WindowRow(window: window, now: fixedNow ?? context.date)
                    }
                } else if state.lastError == nil {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                }
                if let error = state.lastError {
                    Label(state.snapshot == nil ? error : "Showing earlier data — \(error)",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Divider()
                footer(state, now: fixedNow ?? context.date)
            }
            .padding(14)
            .frame(width: 280)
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
            .help("Quit Metrotoken")
        }
        .buttonStyle(.borderless)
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
