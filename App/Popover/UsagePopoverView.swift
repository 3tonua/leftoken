import LeftokenCore
import SwiftUI

struct UsagePopoverView: View {
    let id: ProviderID
    let store: UsageStore
    let settings: AppSettings
    /// Pins the clock (README demo); `nil` means the real time.
    var fixedNow: Date?

    /// Set while a Refresh click is being handled, kept for a moment so the spinner is seen even when
    /// the fetch is instant.
    @State private var isManuallyRefreshing = false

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
                        WindowRow(window: window, now: fixedNow ?? context.date,
                                  fetchedAt: snapshot.fetchedAt, isStale: state.isStale)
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
            // No focus ring on the last clicked button.
            .focusEffectDisabled()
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

    private func refresh() {
        isManuallyRefreshing = true
        Task {
            let started = ContinuousClock.now
            await store.refresh(id)
            try? await Task.sleep(until: started + .milliseconds(600))
            isManuallyRefreshing = false
        }
    }

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        return formatter
    }()

    /// A short rate limit while the data is recent: not an error, just a later next update.
    private static func rateLimitNote(_ state: UsageStore.ProviderState, now: Date) -> String {
        guard let until = state.quietlyRateLimitedUntil else { return "" }
        guard until > now else { return until == .distantPast ? " · next update later" : "" }
        return " · next in \(TimeRemainingFormatter.string(until: until, now: now))"
    }

    private func footer(_ state: UsageStore.ProviderState, now: Date) -> some View {
        HStack {
            if let updated = state.snapshot?.fetchedAt {
                Text("Updated \(Self.relative.localizedString(for: updated, relativeTo: now))"
                     + Self.rateLimitNote(state, now: now))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help(state.quietlyRateLimitedUntil == nil ? ""
                          : "\(id.displayName) asked to slow down; the numbers are still recent.")
            }
            Spacer()
            let busy = isManuallyRefreshing || state.isRefreshing
            Button {
                refresh()
            } label: {
                if busy {
                    ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 16, height: 16)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .disabled(busy)
            .help(busy ? "Updating…" : "Refresh")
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
    let fetchedAt: Date
    /// The last fetch failed: no projection from old numbers.
    let isStale: Bool

    var body: some View {
        // Past its reset time the window is full again, even if the last fetch predates the reset.
        let current = window.current(now: now)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.kind.displayName).font(.subheadline)
                Spacer()
                Text("\(Int(current.remainingPercent.rounded()))% left")
                    .font(.subheadline.monospacedDigit().weight(.semibold))
            }
            UsageBar(fraction: current.remainingPercent / 100,
                     color: Color(nsColor: RingRenderer.color(for: current.status)))
            VStack(alignment: .leading, spacing: 2) {
            HStack {
                if let resetsAt = window.resetsAt {
                    if window.hasReset(now: now) {
                        Text("Reset at \(ResetTimeFormatter.string(resetsAt, now: now)) · waiting for an update")
                    } else {
                        Text("Resets in \(TimeRemainingFormatter.string(until: resetsAt, now: now)) · \(ResetTimeFormatter.string(resetsAt, now: now))")
                    }
                }
                Spacer()
                if window.kind == .weekly, !window.hasReset(now: now),
                   let expected = window.expectedRemainingPercent(now: now) {
                    Text(paceText(expected: expected))
                }
            }
            if let projection = projectionText {
                Text(projection)
            }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    /// Where the average rate since the window began leads, as of the last fetch.
    private var projectionText: String? {
        guard !isStale, !window.hasReset(now: now) else { return nil }
        switch window.projection(now: fetchedAt) {
        case .lastsUntilReset:
            return "At this pace: lasts until the reset"
        case .runsOut(let date) where date > now:
            return "At this pace: runs out in \(TimeRemainingFormatter.string(until: date, now: now)) · \(ResetTimeFormatter.string(date, now: now))"
        default:
            return nil
        }
    }

    /// Positive delta = more left than schedule.
    private func paceText(expected: Double) -> String {
        let delta = Int((window.remainingPercent - expected).rounded())
        if delta == 0 { return "On pace" }
        return delta > 0 ? "\(delta)% to spare" : "\(-delta)% over pace"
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
