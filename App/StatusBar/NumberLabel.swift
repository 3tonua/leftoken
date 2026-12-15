import AppKit
import LeftokenCore

/// Number mode text: the remaining % of one window, a small "W" when the weekly limit took the 5-hour
/// one's place, and optionally the time until the reset on a second line.
struct NumberLabel {
    /// "74%", "74", or "–" without data.
    let number: String
    /// "2h14"; `nil` when turned off or the reset time is unknown.
    let resetTime: String?
    let weeklyMark: Bool
    private let numberColor: NSColor
    private let smallColor: NSColor

    init(
        window: UsageWindow?, weeklyMark: Bool, showPercentSign: Bool, showResetTime: Bool,
        iconStyle: IconStyle, ringStyle: RingStyle, dimmed: Bool, now: Date = .now
    ) {
        number = window.map { "\(Int($0.remainingPercent.rounded()))" + (showPercentSign ? "%" : "") } ?? "–"
        resetTime = showResetTime ? window?.resetsAt.map { TimeRemainingFormatter.compact(until: $0, now: now) } : nil
        self.weeklyMark = weeklyMark
        // Without the ring, the number carries the status color (unless the ring style is monochrome).
        let base = iconStyle.tint ?? .labelColor
        let status = ringStyle == .status ? window.map { RingRenderer.color(for: $0.status) } : nil
        numberColor = Self.color(status ?? base, alpha: dimmed ? 0.45 : 1)
        smallColor = Self.color(base, alpha: dimmed ? 0.4 : 0.8)
    }

    /// `withAlphaComponent` freezes a dynamic color (`labelColor`) to the appearance at the time of the call, and
    /// the menu bar's can differ from the app's (dark wallpaper, full screen); apply the alpha at draw time.
    private static func color(_ color: NSColor, alpha: CGFloat) -> NSColor {
        guard alpha < 1 else { return color }
        return NSColor(name: nil) { appearance in
            var resolved = color
            appearance.performAsCurrentDrawingAppearance { resolved = color.withAlphaComponent(alpha) }
            return resolved
        }
    }

    /// One line, for the button title: "74%" or "W 8%".
    var title: NSAttributedString {
        let title = NSMutableAttributedString()
        if weeklyMark { title.append(text("W\u{2009}", size: 9, weight: .semibold, color: smallColor)) }
        title.append(text(number, size: 12, weight: .medium, color: numberColor))
        return title
    }

    /// The logo with the number above the reset time; `nil` when there is no time to show.
    /// A status bar button can't lay out a two-line title at this size, so it is drawn.
    func stackedImage(glyph: NSImage?) -> NSImage? {
        guard let resetTime else { return nil }
        let top = text(number, size: 11, weight: .semibold, color: numberColor)
        let bottom = text((weeklyMark ? "W " : "") + resetTime, size: 8.5, weight: .medium, color: smallColor)
        let topWidth = top.size().width, bottomWidth = bottom.size().width
        let glyphSize = glyph?.size ?? .zero
        let textX = glyph == nil ? 0 : glyphSize.width + 3
        let column = ceil(max(topWidth, bottomWidth))
        let size = NSSize(width: textX + column, height: 22)

        // Drawn lazily, so dynamic colors follow the menu bar's appearance.
        let image = NSImage(size: size, flipped: true) { _ in
            glyph?.draw(in: NSRect(x: 0, y: (size.height - glyphSize.height) / 2, width: glyphSize.width, height: glyphSize.height),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            draw(top, x: textX + (column - topWidth) / 2, baseline: 11)
            draw(bottom, x: textX + (column - bottomWidth) / 2, baseline: 20)
            return true
        }
        image.isTemplate = false
        return image
    }

    private func draw(_ string: NSAttributedString, x: CGFloat, baseline: CGFloat) {
        guard let font = string.attribute(.font, at: 0, effectiveRange: nil) as? NSFont else { return }
        string.draw(at: NSPoint(x: x, y: baseline - font.ascender))
    }

    private func text(_ string: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight), .foregroundColor: color,
        ])
    }
}
