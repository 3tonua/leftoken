import AppKit
import MetrotokenCore

/// Draws the two-arc status ring with the provider glyph in the center.
///
/// The image is drawn lazily, so dynamic colors (label, track) resolve against the menu bar's appearance.
enum RingRenderer {
    static let size = NSSize(width: 22, height: 22)
    static let lineWidth: CGFloat = 2
    static let paceDotDiameter: CGFloat = lineWidth + 1.2

    static func image(layout: RingLayout, provider: ProviderID, dimmed: Bool) -> NSImage {
        let image = NSImage(size: size, flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            draw(layout: layout, provider: provider, dimmed: dimmed, in: rect, ctx: ctx)
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = provider.displayName
        return image
    }

    /// `rect` is in a flipped (y-down) space, so arc angles use the SVG convention directly.
    private static func draw(layout: RingLayout, provider: ProviderID, dimmed: Bool, in rect: NSRect, ctx: CGContext) {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        // Inset by the pace dot, which is wider than the stroke, so it is not clipped.
        let radius = (min(rect.width, rect.height) - paceDotDiameter - 0.5) / 2

        ctx.saveGState()
        ctx.setAlpha(dimmed ? 0.45 : 1)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)

        for segment in layout.segments {
            stroke(segment.arc, from: 0, to: 1, color: NSColor.labelColor.withAlphaComponent(0.22), center: center, radius: radius, ctx: ctx)
            if let status = segment.status, segment.fillFraction > 0.005 {
                stroke(segment.arc, from: 0, to: segment.fillFraction, color: color(for: status), center: center, radius: radius, ctx: ctx)
            }
        }
        for segment in layout.segments {
            if let pace = segment.paceFraction {
                drawPaceDot(at: point(on: segment.arc, fraction: pace, center: center, radius: radius), ctx: ctx)
            }
        }

        let glyphSide = (radius - lineWidth) * 2 * 0.72
        let glyphRect = CGRect(x: center.x - glyphSide / 2, y: center.y - glyphSide / 2, width: glyphSide, height: glyphSide)
        drawGlyph(provider, in: glyphRect, alpha: dimmed ? 0.45 : 1)

        ctx.restoreGState()
    }

    static func color(for status: UsageStatus) -> NSColor {
        switch status {
        case .good: .systemGreen
        case .warning: .systemYellow
        case .critical: .systemRed
        }
    }

    private static func stroke(_ arc: ArcSpec, from f0: Double, to f1: Double, color: NSColor, center: CGPoint, radius: CGFloat, ctx: CGContext) {
        let path = CGMutablePath()
        path.addArc(
            center: center,
            radius: radius,
            startAngle: radians(arc.angle(atFraction: f0)),
            endAngle: radians(arc.angle(atFraction: f1)),
            // CG's `clockwise` means "decreasing angle", whatever the axis orientation.
            clockwise: arc.sweepDegrees < 0
        )
        ctx.addPath(path)
        ctx.setStrokeColor(color.cgColor)
        ctx.strokePath()
    }

    private static func point(on arc: ArcSpec, fraction: Double, center: CGPoint, radius: CGFloat) -> CGPoint {
        let angle = radians(arc.angle(atFraction: fraction))
        return CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
    }

    private static func drawPaceDot(at point: CGPoint, ctx: CGContext) {
        let d = paceDotDiameter
        let dot = CGRect(x: point.x - d / 2, y: point.y - d / 2, width: d, height: d)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillEllipse(in: dot)
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.35).cgColor)
        ctx.setLineWidth(0.5)
        ctx.strokeEllipse(in: dot)
        ctx.setLineWidth(lineWidth)
    }

    private static func drawGlyph(_ provider: ProviderID, in rect: CGRect, alpha: CGFloat) {
        guard let symbol = NSImage(systemSymbolName: provider.symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: rect.height, weight: .semibold)) else { return }
        let fitted = aspectFit(symbol.size, in: rect)
        // Tint the template symbol with the label color for the current appearance.
        let tinted = NSImage(size: fitted.size, flipped: false) { r in
            symbol.draw(in: r)
            NSColor.labelColor.set()
            r.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: fitted, from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
    }

    private static func aspectFit(_ size: NSSize, in rect: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let scale = min(rect.width / size.width, rect.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }

    private static func radians(_ degrees: Double) -> CGFloat { CGFloat(degrees * .pi / 180) }
}
