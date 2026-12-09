import AppKit
import MetrotokenCore

/// Draws the two-arc status ring with the provider glyph in the center.
///
/// The image is drawn lazily, so dynamic colors (label, track) resolve against the menu bar's appearance.
enum RingRenderer {
    static let size = NSSize(width: 22, height: 22)
    static let lineWidth: CGFloat = 2
    static let paceDotDiameter: CGFloat = lineWidth + 1.2

    /// - Parameter bundle: where the glyph assets live; `.main` in the app.
    static func image(
        layout: RingLayout,
        provider: ProviderID,
        logo: ProviderLogo,
        iconStyle: IconStyle,
        ringStyle: RingStyle = .status,
        dimmed: Bool,
        bundle: Bundle = .main
    ) -> NSImage {
        let glyph = bundle.image(forResource: logo.assetName(for: iconStyle, bundle: bundle))
        let glyphStyle = logo.effectiveStyle(iconStyle, bundle: bundle)
        let image = NSImage(size: size, flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            draw(layout: layout, glyph: glyph, iconStyle: glyphStyle, ringStyle: ringStyle, dimmed: dimmed, in: rect, ctx: ctx)
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = provider.displayName
        return image
    }

    /// Number mode: just the tool logo, no ring (the number goes in the button title).
    static func glyphImage(
        provider: ProviderID, logo: ProviderLogo, iconStyle: IconStyle, dimmed: Bool, bundle: Bundle = .main
    ) -> NSImage? {
        guard let glyph = bundle.image(forResource: logo.assetName(for: iconStyle, bundle: bundle)) else { return nil }
        let iconStyle = logo.effectiveStyle(iconStyle, bundle: bundle)
        let side: CGFloat = 16
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
            drawGlyph(glyph, style: iconStyle, in: rect, alpha: dimmed ? 0.45 : 1)
            return true
        }
        image.accessibilityDescription = provider.displayName
        return image
    }

    /// `rect` is in a flipped (y-down) space, so arc angles use the SVG convention directly.
    private static func draw(
        layout: RingLayout, glyph: NSImage?, iconStyle: IconStyle, ringStyle: RingStyle,
        dimmed: Bool, in rect: NSRect, ctx: CGContext
    ) {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        // Inset by the pace dot, which is wider than the stroke, so it is not clipped.
        let radius = (min(rect.width, rect.height) - paceDotDiameter - 0.5) / 2

        ctx.saveGState()
        ctx.setAlpha(dimmed ? 0.45 : 1)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)

        // Monochrome ring: one color (the icon's, or the menu bar's for the color logo); the track is
        // the same color, faint, so the fill alone shows what is left.
        let mono: NSColor? = ringStyle == .monochrome ? (iconStyle.tint ?? .labelColor) : nil
        let track = (mono ?? .labelColor).withAlphaComponent(mono == nil ? 0.22 : 0.3)

        for segment in layout.segments {
            stroke(segment.arc, from: 0, to: 1, color: track, center: center, radius: radius, ctx: ctx)
            if let status = segment.status, segment.fillFraction > 0.005 {
                stroke(segment.arc, from: 0, to: segment.fillFraction, color: mono ?? color(for: status), center: center, radius: radius, ctx: ctx)
            }
        }
        for segment in layout.segments {
            if let pace = segment.paceFraction {
                let at = point(on: segment.arc, fraction: pace, center: center, radius: radius)
                if let mono {
                    drawKnockoutPaceDot(at: at, color: mono, ctx: ctx)
                } else {
                    drawPaceDot(at: at, ctx: ctx)
                }
            }
        }

        let glyphSide = (radius - lineWidth) * 2 * 0.72
        let glyphRect = CGRect(x: center.x - glyphSide / 2, y: center.y - glyphSide / 2, width: glyphSide, height: glyphSide)
        if let glyph {
            drawGlyph(glyph, style: iconStyle, in: glyphRect, alpha: dimmed ? 0.45 : 1)
        }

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

    /// A same-colored dot would vanish on a same-colored fill, so cut a transparent gap around it.
    private static func drawKnockoutPaceDot(at point: CGPoint, color: NSColor, ctx: CGContext) {
        let gap = paceDotDiameter + 1.6
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        ctx.fillEllipse(in: CGRect(x: point.x - gap / 2, y: point.y - gap / 2, width: gap, height: gap))
        ctx.restoreGState()
        let d = paceDotDiameter - 0.4
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: CGRect(x: point.x - d / 2, y: point.y - d / 2, width: d, height: d))
    }

    private static func drawGlyph(_ glyph: NSImage, style: IconStyle, in rect: CGRect, alpha: CGFloat) {
        let fitted = aspectFit(glyph.size, in: rect)
        guard let tint = style.tint else {
            glyph.draw(in: fitted, from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
            return
        }
        // Monochrome glyphs are template images: keep their shape, replace the color.
        let tinted = NSImage(size: fitted.size, flipped: false) { r in
            glyph.draw(in: r)
            tint.set()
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
