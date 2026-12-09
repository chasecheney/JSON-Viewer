#!/usr/bin/env swift
// Draws the JSON Viewer app icon and writes every size the asset catalog needs.
//
//   swift Tools/MakeAppIcon.swift JSONViewer/Assets.xcassets/AppIcon.appiconset
//
// The design is on a 1024 × 1024 canvas, following the macOS icon grid
// (an 824 × 824 rounded square with room around it for the shadow).
// Pass --preview <file.png> to write just the 1024 px version for a look.

import AppKit

let canvas: CGFloat = 1024

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// Draws in 1024-point design coordinates with the origin at the top left.
func drawIcon(in context: CGContext, pixels: Int) {
    let scale = CGFloat(pixels) / canvas
    context.scaleBy(x: scale, y: scale)
    context.translateBy(x: 0, y: canvas)
    context.scaleBy(x: 1, y: -1)
    let small = pixels <= 64

    // Body with a soft shadow.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: 12), blur: 28, color: color(0x000000, 0.35).cgColor)
    context.addPath(shape)
    context.setFillColor(color(0x2B3190).cgColor)
    context.fillPath()
    context.restoreGState()

    // Blue-indigo gradient, lighter at the top.
    context.saveGState()
    context.addPath(shape)
    context.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: [color(0x5A78FF).cgColor, color(0x3B45D1).cgColor, color(0x262A8C).cgColor] as CFArray,
                              locations: [0, 0.55, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
    // Faint sheen across the top half.
    context.setFillColor(color(0xFFFFFF, 0.05).cgColor)
    context.fillEllipse(in: CGRect(x: -200, y: -560, width: 1424, height: 1000))
    context.restoreGState()

    // Curly braces.
    let descriptor = NSFont.systemFont(ofSize: 10, weight: .bold).fontDescriptor.withDesign(.rounded)!
    let font = NSFont(descriptor: descriptor, size: 520)!
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    for (brace, centerX) in [("{", 282.0), ("}", 742.0)] {
        let text = NSAttributedString(string: brace, attributes: attributes)
        let glyph = CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(text), .useGlyphPathBounds)
        // draw(at:) puts the baseline one ascender below the origin; centre the glyph itself on the icon.
        let origin = CGPoint(x: centerX - glyph.midX, y: 512 + glyph.midY - font.ascender)
        text.draw(at: origin)
    }
    NSGraphicsContext.restoreGraphicsState()

    // A small outline between the braces: rows of keys and coloured values, some indented.
    struct Row { let indent: CGFloat; let length: CGFloat; let value: NSColor }
    let rows = small
        ? [Row(indent: 0, length: 210, value: color(0xFFFFFF)),
           Row(indent: 40, length: 170, value: color(0xFF8A7A)),
           Row(indent: 0, length: 150, value: color(0x86DBFF))]
        : [Row(indent: 0, length: 200, value: color(0xFFFFFF, 0.95)),
           Row(indent: 44, length: 170, value: color(0xFF8A7A)),
           Row(indent: 44, length: 130, value: color(0x86DBFF)),
           Row(indent: 0, length: 160, value: color(0xD7A8FF))]
    let barHeight: CGFloat = small ? 58 : 40
    let spacing: CGFloat = small ? 100 : 76
    let top = 512 - spacing * CGFloat(rows.count - 1) / 2
    for (index, row) in rows.enumerated() {
        let y = top + spacing * CGFloat(index)
        let x = 374 + row.indent
        // Key dot, then the value bar.
        context.setFillColor(color(0xFFFFFF, 0.9).cgColor)
        context.fillEllipse(in: CGRect(x: x, y: y - barHeight / 2, width: barHeight, height: barHeight))
        let bar = CGRect(x: x + barHeight + 18, y: y - barHeight / 2, width: row.length, height: barHeight)
        context.addPath(CGPath(roundedRect: bar, cornerWidth: barHeight / 2, cornerHeight: barHeight / 2, transform: nil))
        context.setFillColor(row.value.cgColor)
        context.fillPath()
    }
}

func png(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: pixels, height: pixels)
    let graphics = NSGraphicsContext(bitmapImageRep: rep)!
    graphics.imageInterpolation = .high
    drawIcon(in: graphics.cgContext, pixels: pixels)
    graphics.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}

let arguments = CommandLine.arguments
if arguments.count == 3, arguments[1] == "--preview" {
    try png(pixels: 1024).write(to: URL(fileURLWithPath: arguments[2]))
    exit(0)
}
guard arguments.count == 2 else {
    print("usage: MakeAppIcon.swift <AppIcon.appiconset> | --preview <file.png>")
    exit(1)
}

let folder = URL(fileURLWithPath: arguments[1])
var images: [[String: String]] = []
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try png(pixels: size * scale).write(to: folder.appendingPathComponent(name))
        images.append(["filename": name, "idiom": "mac", "scale": "\(scale)x", "size": "\(size)x\(size)"])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
let json = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try json.write(to: folder.appendingPathComponent("Contents.json"))
print("Wrote \(images.count) icons to \(folder.path)")
