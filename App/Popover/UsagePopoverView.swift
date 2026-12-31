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
                                  fetchedAt: snapshot.fetchedAt, isStale: state.isStale,
                                  recentRate: state.rates[window.kind],
                                  forecastRate: state.forecastRates[window.kind],
                                  trend: store.trend(for: id, window: window.kind))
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
    let recentRate: UsageRate?
    let forecastRate: UsageRate?
    let trend: UsageTrend?
    @State private var hoverFraction: Double?
    private var rate: UsageRate? { recentRate ?? window.averageRate(fetchedAt: fetchedAt) }
    @Environment(\.colorScheme) private var colorScheme

    private var fresh: Bool {
        !isStale && !window.hasReset(now: now) && now.timeIntervalSince(fetchedAt) < UsageStore.quietRateLimitAge
    }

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
                if fresh, window.remainingPercent > 0 {
                    speedometer
                }
                if let forecastRate, let projection = projectionText(forecastRate) {
                    Text(projection)
                        .help("Forecast based on " + formatted(forecastRate.value) + rateUnit
                              + " over " + period(forecastRate))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if fresh, let trend, let reset = window.resetsAt {
                historyChart(trend, reset: reset)
            }
        }
    }

    private func historyChart(_ trend: UsageTrend, reset: Date) -> some View {
        let divisions = window.kind == .weekly ? 7 : (window.kind == .daily ? 6 : 5)
        let interval = window.kind.duration / Double(divisions)
        let weekly = window.kind == .weekly
        let duration = TimeRemainingFormatter.string(until: fetchedAt, now: trend.start)
        var summary = "Remaining over \(duration): \(formatted(trend.initialRemaining))% → \(formatted(window.remainingPercent))%."
        if let expected = window.expectedRemainingPercent(now: fetchedAt) {
            summary += "\nDashed line: \(formatted(expected))% left at a steady pace. \(paceText(expected: expected))."
        }
        let selected = hoverFraction.flatMap { trend.nearest(to: $0) }
        return Canvas { context, size in
            let width = size.width - 18
            let height = size.height - 19
            var grid = Path()
            for tick in 0...divisions {
                let x = 9 + width * CGFloat(tick) / CGFloat(divisions)
                grid.move(to: CGPoint(x: x, y: 4))
                grid.addLine(to: CGPoint(x: x, y: height + 4))
                // Use the same elapsed-time scale as the samples, including across DST changes.
                let date = reset - Double(divisions - tick) * interval
                let title = weekly
                    ? date.formatted(.dateTime.weekday(.abbreviated))
                    : String(format: "%02d:%02d", Calendar.current.component(.hour, from: date),
                             Calendar.current.component(.minute, from: date))
                let label = Text(verbatim: title).font(.caption2.monospacedDigit()).foregroundColor(.secondary)
                let resolved = context.resolve(label)
                let half = resolved.measure(in: size).width / 2
                let center = min(max(x, half), size.width - half)
                context.draw(resolved, at: CGPoint(x: center, y: size.height - 6))
            }
            grid.move(to: CGPoint(x: 9, y: height + 4))
            grid.addLine(to: CGPoint(x: width + 9, y: height + 4))
            context.stroke(grid, with: .color(.secondary.opacity(0.22)), lineWidth: 0.7)
            // Anchor the reference to the whole window, even when history starts late.
            var pace = Path()
            pace.move(to: CGPoint(x: 9, y: 4))
            pace.addLine(to: CGPoint(x: width + 9, y: height + 4))
            var line = Path()
            for (index, point) in trend.points.enumerated() {
                let position = CGPoint(x: 9 + point.x * width, y: 4 + point.y * height)
                if index == 0 { line.move(to: position) } else { line.addLine(to: position) }
            }
            if let first = trend.points.first, let last = trend.points.last {
                // Close along the pace line only over the observed interval.
                var area = line
                area.addLine(to: CGPoint(x: 9 + last.x * width, y: 4 + last.x * height))
                area.addLine(to: CGPoint(x: 9 + first.x * width, y: 4 + first.x * height))
                area.closeSubpath()

                // Clipping both triangles to the same path handles every crossing.
                var shading = context
                shading.clip(to: area, style: FillStyle(eoFill: true))
                var above = pace
                above.addLine(to: CGPoint(x: 9 + width, y: 4))
                above.closeSubpath()
                var below = pace
                below.addLine(to: CGPoint(x: 9, y: 4 + height))
                below.closeSubpath()
                shading.fill(above, with: .color(.green.opacity(0.36)))
                shading.fill(below, with: .color(.red.opacity(0.36)))
            }
            context.stroke(pace, with: .color(.primary.opacity(0.48)),
                           style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [4, 4]))
            let ink = GraphicsContext.Shading.color(Color.blue)
            context.stroke(line, with: ink, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            if let end = line.currentPoint {
                context.fill(Path(ellipseIn: CGRect(x: end.x - 2.5, y: end.y - 2.5, width: 5, height: 5)), with: ink)
            }
            if let selected {
                let x = 9 + selected.x * width
                let y = 4 + selected.y * height
                var guide = Path()
                guide.move(to: CGPoint(x: x, y: 4))
                guide.addLine(to: CGPoint(x: x, y: height + 4))
                context.stroke(guide, with: .color(Color.blue.opacity(0.65)), lineWidth: 1)
                let marker = Path(ellipseIn: CGRect(x: x - 3, y: y - 3, width: 6, height: 6))
                context.fill(marker, with: .color(.white))
                context.stroke(marker, with: ink, lineWidth: 1.5)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 56)
        .overlay {
            GeometryReader { proxy in
                Color.clear.contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard case let .active(location) = phase, proxy.size.width > 18,
                              let first = trend.points.first, let last = trend.points.last else {
                            hoverFraction = nil
                            return
                        }
                        let width = proxy.size.width - 18
                        let x = location.x - 9
                        // Include the endpoint markers, but never inspect the future.
                        hoverFraction = x >= first.x * width - 3 && x <= last.x * width + 3
                            ? Double(x / width) : nil
                    }
                if let selected {
                    reading(selected)
                        .frame(maxWidth: .infinity, alignment: selected.x < 0.5 ? .trailing : .leading)
                        .allowsHitTesting(false)
                }
            }
        }
        .onDisappear { hoverFraction = nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(summary))
    }

    private func reading(_ point: UsageTrend.Point) -> some View {
        let delta = (point.deviation * 10).rounded() / 10
        let sign = delta > 0 ? "+" : "−"
        let comparison = delta == 0 ? "On pace" : "\(sign)\(formatted(abs(delta))) pp vs pace"
        let tint: Color = delta == 0 ? .secondary : (delta > 0
            ? (colorScheme == .dark ? .green : Color(red: 0.02, green: 0.45, blue: 0.19))
            : (colorScheme == .dark ? .red : Color(red: 0.78, green: 0.12, blue: 0.1)))
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(ResetTimeFormatter.string(point.date, now: now))
                Text("\(formatted(point.remaining))% left").bold()
            }
            Text(comparison).foregroundStyle(tint).fontWeight(.semibold)
        }
        .font(.caption.monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, 7)
        .frame(width: 116, height: 40, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(.secondary.opacity(0.25)))
        .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
    }

    private var rateUnit: String { window.kind == .weekly ? "%/day" : "%/h" }

    private var speedometer: some View {
        let budget = window.budget(now: fetchedAt)
        return HStack {
            HStack(spacing: 3) {
                Image(systemName: "bolt.fill")
                Text((recentRate == nil && rate != nil ? "Avg " : "") + (rate.map { formatted($0.value) } ?? "—") + rateUnit)
            }
            .fontWeight(.semibold)
            .foregroundStyle(rateColor(budget))
            .help(rateHelp)
            Spacer()
            if let budget {
                Text("Budget " + formatted(budget) + rateUnit)
                    .help("Average rate you can use until the reset.")
            }
        }
        .monospacedDigit()
        .padding(.top, 2)
    }

    private func formatted(_ value: Double) -> String {
        if value > 0 && value < 0.1 { return "<" + 0.1.formatted() }
        return value.formatted(.number.precision(.fractionLength(0...1)))
    }

    private var rateHelp: String {
        guard let rate else {
            return window.kind == .weekly ? "Needs at least 1 hour of data." : "Needs at least 3 minutes of data."
        }
        if recentRate == nil { return "Average since the start of this window." }
        return "Average usage over the last " + period(rate) + "."
    }

    private func period(_ rate: UsageRate) -> String {
        MeasurementPeriodFormatter.string(rate.interval, precise: true)
    }

    private func rateColor(_ budget: Double?) -> Color {
        guard let rate, let budget else { return .secondary }
        let light = colorScheme == .light
        switch rate.status(budget: budget) {
        case .idle: return .secondary
        case .withinBudget: return light ? Color(red: 0.02, green: 0.45, blue: 0.19) : .green
        case .warning: return light ? Color(red: 0.56, green: 0.38, blue: 0) : .yellow
        case .critical: return light ? Color(red: 0.78, green: 0.12, blue: 0.1) : .red
        }
    }

    private func projectionText(_ forecast: UsageRate) -> String? {
        guard fresh, window.remainingPercent > 0 else { return nil }
        let span = MeasurementPeriodFormatter.string(forecast.interval)
        if forecast.value == 0 { return "No net usage over \(span)" }
        switch forecast.projection(for: window, fetchedAt: fetchedAt) {
        case .lastsUntilReset:
            return "\(span) pace: lasts until the reset"
        case .runsOut(let date) where date > now:
            let remaining = TimeRemainingFormatter.string(until: date, now: now)
            return "\(span) pace: \(remaining) left · \(ResetTimeFormatter.string(date, now: now))"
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
