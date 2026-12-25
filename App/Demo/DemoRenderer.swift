#if DEBUG
import AppKit
import LeftokenCore
import SwiftUI

/// Renders the README demo offscreen: `Leftoken --render-demo <dir>` writes `frames/NNN.png`
/// (a time-lapse of a working day in the menu bar, with Claude's popover open) and `styles.png`,
/// then quits. `scripts/make-demo-gif.sh` turns the frames into `docs/demo.gif`.
/// Debug builds only; uses the app's own renderer and popover, with made-up usage.
@MainActor
enum DemoRenderer {
    static let flag = "--render-demo"

    static func outputDirectory(from arguments: [String]) -> URL? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
    }

    static func run(to directory: URL) async {
        do {
            let frames = directory.appendingPathComponent("frames", isDirectory: true)
            try FileManager.default.createDirectory(at: frames, withIntermediateDirectories: true)
            try renderSpeedometer(to: directory)
            let scene = DemoScene()
            for index in 0..<DemoScene.frameCount {
                let rep = await scene.frame(index)
                try png(rep).write(to: frames.appendingPathComponent(String(format: "%03d.png", index)))
            }
            for light in [false, true] {
                let preview = DemoScene(light: light)
                for index in [0, 63, 64] { _ = await preview.frame(index) }
                let frame = await preview.frame(65)
                try png(frame).write(to: directory.appendingPathComponent(light ? "speed-light.png" : "speed-dark.png"))
            }
            try png(StyleSheet.render()).write(to: directory.appendingPathComponent("styles.png"))
            let grok = StyleSheet.render(providers: [.claude, .codex, .grok])
            try png(grok).write(to: directory.appendingPathComponent("grok.png"))
            // Not in the README: the number switched to the weekly limit (small W), with and without the time.
            try png(StyleSheet.render(StyleSheet.weeklyRows)).write(to: directory.appendingPathComponent("number-weekly.png"))
            // Not in the README: for checking how an expired sign-in reads.
            let expired = await scene.frame(40, failure: .tokenExpired(hint: ClaudeProvider.expiredHint))
            try png(expired).write(to: directory.appendingPathComponent("error-expired.png"))
            // Not in the README: for checking that Settings fits a 14" screen.
            for tab in SettingsView.Tab.allCases {
                try png(settingsWindow(tab)).write(to: directory.appendingPathComponent("settings-\(tab.rawValue.lowercased()).png"))
            }
            print("Rendered \(DemoScene.frameCount) frames and styles.png to \(directory.path)")
        } catch {
            FileHandle.standardError.write(Data("render-demo failed: \(error)\n".utf8))
        }
    }

    /// Exercise upgrades in a disposable domain, then render only fixture data.
    private static func renderSpeedometer(to directory: URL) throws {
        let suite = "leftoken.demo.migration"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        assert(AppSettings(defaults: defaults).displayMode == .ring)
        defaults.set(true, forKey: "showFiveHourNumber")
        let settings = AppSettings(defaults: defaults)
        assert(settings.displayMode == .number)
        settings.numberWindow = .weekly
        settings.displayMode = .speedometer
        assert(SpeedometerColors.allCases == [.status, .menuBar])
        for legacy in ["white", "monochrome"] {
            defaults.set(legacy, forKey: "speedColors")
            assert(AppSettings(defaults: defaults).speedColors == .menuBar)
            assert(defaults.string(forKey: "speedColors") == "menuBar")
        }
        settings.hourlyMaximum = 45
        let restored = AppSettings(defaults: defaults)
        assert(restored.displayMode == .speedometer && restored.speedWindow == .short && restored.hourlyMaximum == 45)
        assert(restored.speedColors == .menuBar)
        var adaptive = StyleSheet.Row.dial([0.25, 0.625, 0.875])
        adaptive.dialColors = .menuBar
        try png(StyleSheet.render([adaptive])).write(to: directory.appendingPathComponent("dial-menu-bar.png"))
        restored.displayMode = .number
        assert(restored.numberWindow == .weekly)
        for scale in SpeedometerScale.allCases {
            let image = settingsWindow(.appearance, mode: .speedometer, scale: scale)
            try png(image).write(to: directory.appendingPathComponent("dial-\(scale.rawValue).png"))
        }
        try png(settingsWindow(.appearance, mode: .number)).write(to: directory.appendingPathComponent("number.png"))
        let folder = directory.appendingPathComponent("dial")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stops: [[Double]] = [[2, 5, 7], [6, 2, 8], [8, 4, 1], [0, 7, 4]]
        for frame in 0..<120 {
            let index = frame / 30
            let next = (index + 1) % stops.count
            let positions = zip(stops[index], stops[next]).map {
                SpeedometerLayout.interpolate(from: $0 / 8, to: $1 / 8, elapsed: Double(frame % 30 - 18) / 30)
            }
            let rep = StyleSheet.render([.dial(positions)])
            try png(rep).write(to: folder.appendingPathComponent(String(format: "%03d.png", frame)))
        }
    }

    static let scale: CGFloat = 2

    /// One Settings tab at its natural size, with default settings.
    static func settingsWindow(_ tab: SettingsView.Tab, mode: DisplayMode = .ring,
                               scale: SpeedometerScale = .automatic) -> NSBitmapImageRep {
        let defaults = UserDefaults(suiteName: "leftoken-render-demo")!
        defaults.removePersistentDomain(forName: "leftoken-render-demo")
        let settings = AppSettings(defaults: defaults)
        settings.displayMode = mode
        settings.speedScale = scale
        let view = NSHostingView(rootView: SettingsView(settings: settings, onlyTab: tab))
        view.appearance = NSAppearance(named: .aqua)
        view.frame.size = view.fittingSize
        view.layoutSubtreeIfNeeded()
        print("Settings \(tab.rawValue): \(Int(view.frame.width)) × \(Int(view.frame.height)) pt")
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    static func png(_ rep: NSBitmapImageRep) throws -> Data {
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }

    /// A bitmap at `scale`, drawn in points with a y-down context and the dark appearance.
    static func draw(size: NSSize, appearance: NSAppearance.Name = .darkAqua, _ body: (CGContext) -> Void) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = context
        let cg = context.cgContext
        cg.translateBy(x: 0, y: size.height)
        cg.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance { body(cg) }
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    static func wallpaper(_ rect: CGRect, ctx: CGContext) {
        // Flat, so the GIF stays small.
        NSColor(red: 0.20, green: 0.19, blue: 0.33, alpha: 1).setFill()
        rect.fill()
    }

    /// Draws an image (ring or glyph) centered vertically in a menu bar of `height`.
    static func drawIcon(_ image: NSImage, x: CGFloat, barHeight: CGFloat) {
        let y = (barHeight - image.size.height) / 2
        image.draw(in: NSRect(x: x, y: y, width: image.size.width, height: image.size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    static func symbol(_ name: String, pointSize: CGFloat = 13) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .regular))
    }

    static func drawTinted(_ image: NSImage, at origin: CGPoint, color: NSColor) {
        let tinted = NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: NSRect(origin: origin, size: image.size), from: .zero, operation: .sourceOver,
                    fraction: 1, respectFlipped: true, hints: nil)
    }
}

// MARK: - Time-lapse

/// One working day, 09:00 → 19:00, with three tools spending their limits.
@MainActor
private final class DemoScene {
    static let frameCount = 96
    static let startHour = 9.0
    static let endHour = 18.75

    struct Tool {
        var id: ProviderID
        var plan: String
        /// 5-hour windows as (start, end) hours of the day.
        var windows: [(Double, Double)]
        /// 5-hour % spent per hour of steady work.
        var rate: Double
        var weeklyStart: Double
        /// Weekly % spent per 5-hour %.
        var weeklyRatio: Double
        /// Hours from 09:00 (the start) until the weekly reset.
        var weeklyResetIn: Double
        /// Phase of the "how busy" wobble, so tools don't move in lockstep.
        var phase: Double

        func activity(at hour: Double) -> Double {
            if hour >= 12.5 && hour < 13.25 { return 0 } // lunch
            let evening = hour >= 17.5 ? 0.3 : 1
            return evening * (1 + 0.6 * sin(hour * 2.7 + phase))
        }

        /// Spent 5-hour % between two hours (minute steps).
        func spent(from a: Double, to b: Double) -> Double {
            guard b > a else { return 0 }
            var total = 0.0
            var hour = a
            let step = 1.0 / 60
            while hour < b {
                total += rate * activity(at: hour) * min(step, b - hour)
                hour += step
            }
            return total
        }

        func snapshot(at hour: Double, realNow: Date) -> UsageSnapshot {
            let date = { (h: Double) in realNow.addingTimeInterval((h - hour) * 3600) }
            var windowsOut: [UsageWindow] = []
            if let window = windows.first(where: { hour >= $0.0 && hour < $0.1 }) {
                windowsOut.append(UsageWindow(kind: .fiveHour, remainingPercent: 100 - spent(from: window.0, to: hour),
                                              resetsAt: date(window.1)))
            } else {
                windowsOut.append(UsageWindow(kind: .fiveHour, remainingPercent: 100, resetsAt: nil))
            }
            let weeklySpent = weeklyRatio * windows.reduce(0) { $0 + spent(from: $1.0, to: min(hour, $1.1)) }
            windowsOut.append(UsageWindow(kind: .weekly, remainingPercent: weeklyStart - weeklySpent,
                                          resetsAt: date(9 + weeklyResetIn)))
            return UsageSnapshot(provider: id, windows: windowsOut, fetchedAt: realNow, planName: plan)
        }
    }

    let tools: [Tool] = [
        // Burns through the 5-hour window before the reset and drifts behind weekly pace.
        Tool(id: .claude, plan: "Pro", windows: [(9, 14), (14, 19)], rate: 21,
             weeklyStart: 47, weeklyRatio: 0.11, weeklyResetIn: 72, phase: 0),
        Tool(id: .codex, plan: "Plus", windows: [(10.5, 15.5), (15.5, 20.5)], rate: 13,
             weeklyStart: 78, weeklyRatio: 0.1, weeklyResetIn: 120, phase: 2),
        Tool(id: .antigravity, plan: "Pro", windows: [(11, 16), (16, 21)], rate: 9,
             weeklyStart: 93, weeklyRatio: 0.08, weeklyResetIn: 140, phase: 4),
    ]

    let settings: AppSettings
    private let provider = DemoTimelineProvider()
    let store: UsageStore
    let popover: NSHostingView<UsagePopoverView>
    let popoverWindow: NSWindow

    // Layout, in points.
    let size = NSSize(width: 330, height: 250)
    let barHeight: CGFloat = 24
    let itemWidth: CGFloat = 22
    let itemGap: CGFloat = 12

    let light: Bool

    init(light: Bool = false) {
        self.light = light
        let defaults = UserDefaults(suiteName: "leftoken.render-demo")!
        defaults.removePersistentDomain(forName: "leftoken.render-demo")
        settings = AppSettings(defaults: defaults)
        store = UsageStore(providers: [provider])
        popover = NSHostingView(rootView: UsagePopoverView(id: .claude, store: store, settings: settings))
        popover.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        popoverWindow = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 280, height: 200),
                                 styleMask: .borderless, backing: .buffered, defer: false)
        popoverWindow.appearance = popover.appearance
        popoverWindow.contentView = popover
    }

    /// Midnight of the next Wednesday, in the current calendar.
    static let wednesday: Date = {
        let calendar = Calendar.current
        return calendar.nextDate(after: .now, matching: DateComponents(weekday: 4), matchingPolicy: .nextTime)
            ?? calendar.startOfDay(for: .now)
    }()

    func hour(of frame: Int) -> Double {
        Self.startHour + (Self.endHour - Self.startHour) * Double(frame) / Double(Self.frameCount - 1)
    }

    /// `failure`: Claude's next update fails with it, so the popover shows the error over earlier data.
    func frame(_ index: Int, failure: ProviderError? = nil) async -> NSBitmapImageRep {
        let hour = hour(of: index)
        // A real Wednesday, so reset times ("14:00", "Sat 09:00") match the menu bar clock.
        let realNow = Self.wednesday.addingTimeInterval(hour * 3600)
        let snapshots = tools.map { $0.snapshot(at: hour, realNow: realNow) }
        popover.rootView = UsagePopoverView(id: .claude, store: store, settings: settings, fixedNow: realNow)

        // Keep one adapter across frames so they belong to the same in-memory session.
        provider.snapshot = snapshots[0]
        provider.failure = failure
        await store.refresh(.claude, .automatic)
        if failure != nil {
            await store.refresh(.claude)
        }
        try? await Task.sleep(for: .milliseconds(40)) // let SwiftUI apply the change
        let popoverSize = popover.fittingSize
        popoverWindow.setContentSize(popoverSize)
        popover.layoutSubtreeIfNeeded()
        guard let popoverRep = popover.bitmapImageRepForCachingDisplay(in: popover.bounds) else {
            fatalError("no popover bitmap")
        }
        popover.cacheDisplay(in: popover.bounds, to: popoverRep)
        let popoverImage = NSImage(size: popoverSize)
        popoverImage.addRepresentation(popoverRep)

        let size = NSSize(width: self.size.width, height: max(self.size.height, barHeight + popoverSize.height + 40))
        return DemoRenderer.draw(size: size) { ctx in
            DemoRenderer.wallpaper(CGRect(origin: .zero, size: size), ctx: ctx)
            // Menu bar.
            NSColor.black.withAlphaComponent(0.35).setFill()
            NSRect(x: 0, y: 0, width: size.width, height: barHeight).fill()

            // Right to left: clock, system icons, then our three items.
            var x = size.width - 12
            let clock = NSAttributedString(string: clockText(hour), attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white,
            ])
            // Fixed slot, right-aligned, so the icons don't shift as the time changes width.
            x -= 72
            clock.draw(at: NSPoint(x: x + 72 - clock.size().width, y: (barHeight - clock.size().height) / 2))
            for name in ["wifi", "battery.75percent"] {
                guard let symbol = DemoRenderer.symbol(name) else { continue }
                x -= symbol.size.width + 14
                DemoRenderer.drawTinted(symbol, at: CGPoint(x: x, y: (barHeight - symbol.size.height) / 2), color: .white)
            }
            x -= 8
            var claudeCenter: CGFloat = 0
            for (tool, snapshot) in zip(tools, snapshots).reversed() {
                x -= itemWidth + itemGap
                let ring = RingRenderer.image(layout: RingLayout(snapshot: snapshot, now: realNow), provider: tool.id,
                                              logo: tool.id.defaultLogo, iconStyle: .monochrome,
                                              dimmed: failure != nil && tool.id == .claude)
                DemoRenderer.drawIcon(ring, x: x, barHeight: barHeight)
                if tool.id == .claude { claudeCenter = x + itemWidth / 2 }
            }
            // Highlight under the open item, like a pressed status item.
            NSColor.white.withAlphaComponent(0.18).setFill()
            NSBezierPath(roundedRect: NSRect(x: claudeCenter - 15, y: 2, width: 30, height: barHeight - 4),
                         xRadius: 5, yRadius: 5).fill()

            drawPopover(popoverImage, under: claudeCenter, ctx: ctx)
        }
    }

    private func drawPopover(_ content: NSImage, under centerX: CGFloat, ctx: CGContext) {
        let arrow: CGFloat = 8
        let top = barHeight + 4 + arrow
        let origin = CGPoint(x: min(max(centerX - content.size.width / 2, 10), size.width - content.size.width - 10), y: top)
        let body = NSRect(origin: origin, size: content.size)
        let path = NSBezierPath(roundedRect: body, xRadius: 10, yRadius: 10)
        let tip = NSBezierPath()
        tip.move(to: NSPoint(x: centerX - arrow, y: top + 0.5))
        tip.line(to: NSPoint(x: centerX, y: top - arrow))
        tip.line(to: NSPoint(x: centerX + arrow, y: top + 0.5))
        tip.close()
        path.append(tip)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 6), blur: 18, color: NSColor.black.withAlphaComponent(0.45).cgColor)
        NSColor(white: light ? 0.97 : 0.16, alpha: 1).setFill()
        path.fill()
        ctx.restoreGState()
        NSColor.white.withAlphaComponent(0.12).setStroke()
        path.lineWidth = 1
        path.stroke()
        content.draw(in: body, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func clockText(_ hour: Double) -> String {
        let minutes = Int((hour * 60).rounded())
        return String(format: "Wed %d:%02d", minutes / 60, minutes % 60)
    }
}

@MainActor
private final class DemoTimelineProvider: Provider {
    nonisolated let id = ProviderID.claude
    var snapshot = MockProvider.demoSnapshot(for: .claude)
    var failure: ProviderError?
    func fetch(_ trigger: FetchTrigger) async throws -> UsageSnapshot {
        if trigger == .user, let failure { throw failure }
        return snapshot
    }
}

// MARK: - Styles

/// A static sheet of the display options, on a dark and a light menu bar.
@MainActor
private enum StyleSheet {
    struct Row {
        var title: String
        var number: Bool
        var iconStyle: IconStyle
        var ringStyle: RingStyle
        var resetTime = false
        var weeklySwitch: Int?
        var positions: [Double]?
        var dialColors: SpeedometerColors = .status

        static func dial(_ positions: [Double]) -> Row {
            Row(title: "Speedometer", number: false, iconStyle: .monochrome, ringStyle: .status, positions: positions)
        }
    }

    static let rows = [
        Row(title: "Ring", number: false, iconStyle: .monochrome, ringStyle: .status),
        Row(title: "Ring, color logos", number: false, iconStyle: .color, ringStyle: .status),
        Row(title: "Monochrome ring", number: false, iconStyle: .monochrome, ringStyle: .monochrome),
        Row(title: "Number, color logos", number: true, iconStyle: .color, ringStyle: .status),
        Row(title: "Monochrome number", number: true, iconStyle: .monochrome, ringStyle: .monochrome),
        Row(title: "Number, time to reset", number: true, iconStyle: .monochrome, ringStyle: .status, resetTime: true),
        .dial([0.25, 0.625, 0.875]),
    ]

    static let weeklyRows = [RingStyle.status, .monochrome].flatMap { style in
        [false, true].map { time in
            Row(title: time ? "Weekly, time" : "Weekly", number: true, iconStyle: .monochrome, ringStyle: style,
                resetTime: time, weeklySwitch: 100)
        }
    }

    static func render(_ rows: [Row] = rows, providers: [ProviderID] = [.claude, .codex, .antigravity]) -> NSBitmapImageRep {
        let labelWidth: CGFloat = 150, barWidth: CGFloat = 205, barHeight: CGFloat = 24, gap: CGFloat = 14, pad: CGFloat = 16
        let size = NSSize(width: pad * 2 + labelWidth + (barWidth + gap) * 2 - gap,
                          height: pad * 2 + CGFloat(rows.count) * (barHeight + gap) - gap)
        let now = Date.now
        let snapshots = providers.prefix(AppSettings.maxProviders).map { id -> UsageSnapshot in
            var snapshot = MockProvider.demoSnapshot(for: id, now: now)
            if id == .antigravity { // show the two-window form the real adapter returns
                snapshot.windows = [UsageWindow(kind: .fiveHour, remainingPercent: 100, resetsAt: nil)] + snapshot.windows
            }
            return snapshot
        }

        return DemoRenderer.draw(size: size) { ctx in
            NSColor(white: 0.11, alpha: 1).setFill()
            NSRect(origin: .zero, size: size).fill()
            for (r, row) in rows.enumerated() {
                let y = pad + CGFloat(r) * (barHeight + gap)
                let label = NSAttributedString(string: row.title, attributes: [
                    .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor(white: 0.85, alpha: 1),
                ])
                label.draw(at: NSPoint(x: pad, y: y + (barHeight - label.size().height) / 2))
                for (c, appearance) in [NSAppearance.Name.darkAqua, .aqua].enumerated() {
                    let x = pad + labelWidth + CGFloat(c) * (barWidth + gap)
                    NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
                        drawBar(row: row, snapshots: snapshots, appearance: appearance, now: now,
                                in: NSRect(x: x, y: y, width: barWidth, height: barHeight), ctx: ctx)
                    }
                }
            }
        }
    }

    private static func drawBar(row: Row, snapshots: [UsageSnapshot], appearance: NSAppearance.Name, now: Date,
                                in rect: NSRect, ctx: CGContext) {
        let dark = appearance == .darkAqua
        NSColor(white: dark ? 0.2 : 0.93, alpha: 1).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.minY)
        var x: CGFloat = 12
        for (index, snapshot) in snapshots.enumerated() {
            let id = snapshot.provider
            if let positions = row.positions {
                let kind = snapshot.numberWindow(.short)?.kind ?? .fiveHour
                let layout = SpeedometerLayout(snapshot: snapshot, rates: [kind: UsageRate(value: 0, interval: 300)],
                                               choice: .short, scale: .automatic, hourly: 30, daily: 21, stale: false, now: now)
                let dial = SpeedometerRenderer.image(layout: layout, fraction: positions[index], logo: id.defaultLogo,
                                                     iconStyle: row.iconStyle, colors: row.dialColors)
                DemoRenderer.drawIcon(dial, x: x, barHeight: rect.height)
                x += dial.size.width + 14
            } else if row.number {
                guard let glyph = RingRenderer.glyphImage(provider: id, logo: id.defaultLogo, iconStyle: row.iconStyle, dimmed: false)
                else { continue }
                // Built under the light appearance whatever the bar's, as in the app, where the menu bar can be
                // dark while the system is light: the colors must resolve when drawn, not here.
                var label: NumberLabel!
                NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
                    label = NumberLabel(
                        window: snapshot.numberWindow(.short, switchToWeeklyAt: row.weeklySwitch),
                        weeklyMark: snapshot.numberSwitchedToWeekly(.short, switchToWeeklyAt: row.weeklySwitch),
                        showPercentSign: true, showResetTime: row.resetTime,
                        iconStyle: row.iconStyle, ringStyle: row.ringStyle, dimmed: false, now: now
                    )
                }
                if let stacked = label.stackedImage(glyph: glyph) {
                    DemoRenderer.drawIcon(stacked, x: x, barHeight: rect.height)
                    x += stacked.size.width + 12
                    continue
                }
                DemoRenderer.drawIcon(glyph, x: x, barHeight: rect.height)
                x += glyph.size.width + 3
                let title = label.title
                title.draw(at: NSPoint(x: x, y: (rect.height - title.size().height) / 2))
                x += title.size().width + 12
            } else {
                let ring = RingRenderer.image(layout: RingLayout(snapshot: snapshot, now: now), provider: id, logo: id.defaultLogo,
                                              iconStyle: row.iconStyle, ringStyle: row.ringStyle, dimmed: false)
                DemoRenderer.drawIcon(ring, x: x, barHeight: rect.height)
                x += ring.size.width + 14
            }
        }
        if row.positions != nil {
            let color: NSColor = dark ? .white : .black
            if let wifi = DemoRenderer.symbol("wifi") {
                DemoRenderer.drawTinted(wifi, at: CGPoint(x: 124, y: (rect.height - wifi.size.height) / 2), color: color)
            }
            let clock = NSAttributedString(string: "15:40", attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: color,
            ])
            clock.draw(at: CGPoint(x: rect.width - clock.size().width - 12, y: (rect.height - clock.size().height) / 2))
        }
        ctx.restoreGState()
    }
}
#endif
