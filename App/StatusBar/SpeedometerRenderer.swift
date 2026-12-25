import AppKit
import LeftokenCore

enum SpeedometerRenderer {
    static func image(layout: SpeedometerLayout, fraction: Double?, logo: ProviderLogo,
                      iconStyle: IconStyle, colors: SpeedometerColors) -> NSImage {
        let glyph = Bundle.main.image(forResource: logo.assetName(for: iconStyle))
        let style = logo.effectiveStyle(iconStyle)
        return NSImage(size: RingRenderer.size, flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.setAlpha(layout.dimmed ? 0.45 : 1)
            ctx.setLineCap(.round)
            ctx.setLineWidth(2)
            let center = CGPoint(x: 11, y: 10.5)
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let palette = dark ? [0x49df85, 0xffce38, 0xff514c] : [0x008746, 0xd78b00, 0xd52432]
            let needle = NSColor.labelColor
            func angle(_ value: Double) -> CGFloat {
                SpeedometerLayout.dial.angle(atFraction: value) * .pi / 180
            }
            for (index, sector) in SpeedometerLayout.sectors.enumerated() {
                let rgb = palette[layout.exhausted ? 2 : index]
                let color = NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                                    blue: CGFloat(rgb & 255) / 255, alpha: 1)
                ctx.setStrokeColor((colors == .status ? color : needle).cgColor)
                ctx.addArc(center: center, radius: 9.5, startAngle: angle(sector.lowerBound),
                           endAngle: angle(sector.upperBound), clockwise: false)
                ctx.strokePath()
            }
            if let fraction {
                ctx.setStrokeColor(needle.cgColor)
                ctx.setFillColor(needle.cgColor)
                ctx.setLineWidth(1.65)
                ctx.move(to: center)
                ctx.addLine(to: CGPoint(x: center.x + 6.65 * cos(angle(fraction)),
                                        y: center.y + 6.65 * sin(angle(fraction))))
                ctx.strokePath()
                ctx.fillEllipse(in: CGRect(x: 9.25, y: 8.75, width: 3.5, height: 3.5))
            }
            if let glyph {
                RingRenderer.drawGlyph(glyph, style: style, in: CGRect(x: 6.5, y: 13.35, width: 9, height: 9), alpha: 1)
            }
            return true
        }
    }
}
