#!/usr/bin/env swift
// Generates the app icon: App/Resources/AppIcon.icon (Icon Composer format; Xcode also derives the
// flat .icns for macOS 14–15 from it). Run from the repo root: `swift scripts/build-app-icon.swift`.
//
// Design: two quarter arcs around a soft multicolor disc on a dark navy squircle. Layers are drawn on
// Icon Composer's 1024 canvas, which is the full squircle (the system applies the mask, glass and shadow).

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let canvas = 1024.0
let center = canvas / 2
let arcRadius = 323.0
let arcWidth = 56.0
let discRadius = 188.0

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconURL = root.appendingPathComponent("App/Resources/AppIcon.icon")
let assetsURL = iconURL.appendingPathComponent("Assets")
try? FileManager.default.removeItem(at: iconURL)
try FileManager.default.createDirectory(at: assetsURL, withIntermediateDirectories: true)

func write(_ text: String, _ name: String) throws {
    try Data(text.utf8).write(to: assetsURL.appendingPathComponent(name))
}

/// Point on the arc circle; degrees in SVG convention (y down: 90° = bottom, 270° = top).
func point(_ degrees: Double) -> (x: Double, y: Double) {
    let r = degrees * .pi / 180
    return (center + arcRadius * cos(r), center + arcRadius * sin(r))
}

func f(_ v: Double) -> String { String(format: "%.1f", v) }

// MARK: - Background

try write("""
<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
  <defs>
    <linearGradient id="bg" x1="0.2" y1="0" x2="0.8" y2="1">
      <stop offset="0" stop-color="#222D50"/>
      <stop offset="1" stop-color="#0F132A"/>
    </linearGradient>
  </defs>
  <rect width="1024" height="1024" fill="url(#bg)"/>
</svg>
""", "background.svg")

// MARK: - Arcs (upper left: blue → white → coral; lower right: green → white → amber)

func arc(id: String, from: Double, to: Double, colors: [String]) -> String {
    let a = point(from), b = point(to)
    let stops = colors.enumerated().map { i, c in
        "<stop offset=\"\(Double(i) / Double(colors.count - 1))\" stop-color=\"\(c)\"/>"
    }.joined()
    return """
      <linearGradient id="\(id)" gradientUnits="userSpaceOnUse" x1="\(f(a.x))" y1="\(f(a.y))" x2="\(f(b.x))" y2="\(f(b.y))">\(stops)</linearGradient>
      <path d="M \(f(a.x)) \(f(a.y)) A \(f(arcRadius)) \(f(arcRadius)) 0 0 1 \(f(b.x)) \(f(b.y))" fill="none" stroke="url(#\(id))" stroke-width="\(f(arcWidth))" stroke-linecap="round"/>
    """
}

try write("""
<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
\(arc(id: "a", from: 183.5, to: 270, colors: ["#74A6F7", "#DCE2F2", "#F99C8A"]))
\(arc(id: "b", from: 3.5, to: 90, colors: ["#83DDA6", "#C9D6E6", "#FBDF8E"]))
</svg>
""", "arcs.svg")

// MARK: - Disc: conic hues fading to a soft mixed center (SVG has no conic gradient, so a PNG)

struct RGB { var r, g, b: Double }
func hex(_ v: UInt32) -> RGB {
    RGB(r: Double(v >> 16 & 0xFF) / 255, g: Double(v >> 8 & 0xFF) / 255, b: Double(v & 0xFF) / 255)
}
// Soft color spots near the rim, blended like a mesh gradient (no conic "spokes"); the center mixes them all.
// Angle 0° = right, counterclockwise on screen (y up), like the mockup: teal right, blue upper right,
// purple top, red upper left, orange left, yellow lower left, green lower right.
let spots: [(degrees: Double, color: RGB)] = [
    (0, hex(0x2EC0D6)), (45, hex(0x3A8CFF)), (95, hex(0x9C78E0)), (140, hex(0xFF5A64)),
    (190, hex(0xFF8F55)), (235, hex(0xFFC640)), (290, hex(0x9BD25C)), (325, hex(0x45CC72)),
]
let spotRadius = discRadius * 0.95
let spread = discRadius * 0.42
func color(dx: Double, dy: Double) -> RGB {
    var sum = RGB(r: 0, g: 0, b: 0), total = 0.0
    for spot in spots {
        let a = spot.degrees * .pi / 180
        let ex = dx - spotRadius * cos(a), ey = dy - spotRadius * sin(a)
        let w = exp(-(ex * ex + ey * ey) / (2 * spread * spread))
        sum.r += spot.color.r * w; sum.g += spot.color.g * w; sum.b += spot.color.b * w
        total += w
    }
    return RGB(r: sum.r / total, g: sum.g / total, b: sum.b / total)
}

let side = Int(canvas)
var pixels = [UInt8](repeating: 0, count: side * side * 4)
for y in 0..<side {
    for x in 0..<side {
        let dx = Double(x) + 0.5 - center, dy = center - (Double(y) + 0.5)
        let distance = (dx * dx + dy * dy).squareRoot()
        let alpha = min(max(discRadius - distance + 0.5, 0), 1) // antialiased edge
        guard alpha > 0 else { continue }
        let c = color(dx: dx, dy: dy)
        let i = (y * side + x) * 4
        pixels[i] = UInt8(c.r * alpha * 255) // premultiplied
        pixels[i + 1] = UInt8(c.g * alpha * 255)
        pixels[i + 2] = UInt8(c.b * alpha * 255)
        pixels[i + 3] = UInt8(alpha * 255)
    }
}
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let destination = CGImageDestinationCreateWithURL(
    assetsURL.appendingPathComponent("disc.png") as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(destination, context.makeImage()!, nil)
guard CGImageDestinationFinalize(destination) else { fatalError("could not write disc.png") }

// MARK: - icon.json

try Data("""
{
  "fill" : {
    "solid" : "srgb:0.10196,0.12549,0.24314,1.00000"
  },
  "groups" : [
    {
      "layers" : [ { "image-name" : "disc.png", "name" : "disc" } ],
      "shadow" : { "kind" : "neutral", "opacity" : 0.5 },
      "translucency" : { "enabled" : false, "value" : 0.5 }
    },
    {
      "layers" : [ { "image-name" : "arcs.svg", "name" : "arcs" } ],
      "shadow" : { "kind" : "neutral", "opacity" : 0.5 },
      "translucency" : { "enabled" : false, "value" : 0.5 }
    },
    {
      "layers" : [ { "image-name" : "background.svg", "name" : "background", "glass" : false } ],
      "shadow" : { "kind" : "none", "opacity" : 0.5 },
      "translucency" : { "enabled" : false, "value" : 0.5 }
    }
  ],
  "supported-platforms" : {
    "squares" : [ "macOS" ]
  }
}

""".utf8).write(to: iconURL.appendingPathComponent("icon.json"))

print("Wrote \(iconURL.path)")
