#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output_iconset_dir>\n", stderr)
    exit(1)
}

let outputDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

func renderIcon(size: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!

    NSGraphicsContext.saveGraphicsState()
    let nsContext = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = nsContext
    let ctx = nsContext.cgContext
    let s = CGFloat(size)

    // macOS Big Sur / Tahoe style icon inset (~10% padding)
    let inset = s * 0.095
    let cardRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = cardRect.width * 0.225

    // Subtle outer shadow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.015),
        blur: s * 0.04,
        color: NSColor.black.withAlphaComponent(0.28).cgColor
    )
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    ctx.addPath(cardPath)
    ctx.setFillColor(NSColor(calibratedRed: 0.05, green: 0.34, blue: 0.85, alpha: 1.0).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Gradient background fill clipped to rounded squircle
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()

    let colors = [
        NSColor(calibratedRed: 0.07, green: 0.25, blue: 0.78, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.04, green: 0.50, blue: 0.96, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.05, green: 0.72, blue: 0.88, alpha: 1.0).cgColor
    ] as CFArray
    let locations: [CGFloat] = [0.0, 0.56, 1.0]
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locations)!
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: cardRect.minX, y: cardRect.maxY),
        end: CGPoint(x: cardRect.maxX, y: cardRect.minY),
        options: []
    )

    // Soft top-left luminous glow
    let glowColors = [
        NSColor.white.withAlphaComponent(0.24).cgColor,
        NSColor.white.withAlphaComponent(0.0).cgColor
    ] as CFArray
    let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: glowColors, locations: [0, 1])!
    ctx.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: cardRect.minX + cardRect.width * 0.28, y: cardRect.maxY - cardRect.height * 0.22),
        startRadius: 0,
        endCenter: CGPoint(x: cardRect.minX + cardRect.width * 0.28, y: cardRect.maxY - cardRect.height * 0.22),
        endRadius: cardRect.width * 0.68,
        options: []
    )

    // Subtle glass inner rim
    ctx.addPath(cardPath)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.strokePath()
    ctx.restoreGState()

    // Viewfinder corner brackets representing screen selection frame
    let frameInset = cardRect.width * 0.175
    let vfRect = cardRect.insetBy(dx: frameInset, dy: frameInset)
    let arm = vfRect.width * 0.22
    let r = vfRect.width * 0.10
    let strokeW = max(1.5, s * 0.042)

    ctx.saveGState()
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.92).cgColor)
    ctx.setLineWidth(strokeW)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    func drawCorner(x: CGFloat, y: CGFloat, dx: CGFloat, dy: CGFloat) {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: x + dx * arm, y: y))
        p.addLine(to: CGPoint(x: x + dx * r, y: y))
        p.addQuadCurve(to: CGPoint(x: x, y: y + dy * r), control: CGPoint(x: x, y: y))
        p.addLine(to: CGPoint(x: x, y: y + dy * arm))
        ctx.addPath(p)
        ctx.strokePath()
    }

    drawCorner(x: vfRect.minX, y: vfRect.maxY, dx: 1, dy: -1)   // Top-left
    drawCorner(x: vfRect.maxX, y: vfRect.maxY, dx: -1, dy: -1)  // Top-right
    drawCorner(x: vfRect.minX, y: vfRect.minY, dx: 1, dy: 1)    // Bottom-left
    drawCorner(x: vfRect.maxX, y: vfRect.minY, dx: -1, dy: 1)   // Bottom-right
    ctx.restoreGState()

    // Center crisp character "译"
    let glyph = "译"
    let font = NSFont(name: "PingFangSC-Semibold", size: s * 0.36)
        ?? NSFont.systemFont(ofSize: s * 0.36, weight: .semibold)
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor.white
    ]
    let attrStr = NSAttributedString(string: glyph, attributes: attrs)
    let textSize = attrStr.size()
    let textOrigin = CGPoint(
        x: (s - textSize.width) * 0.5,
        y: (s - textSize.height) * 0.5 - s * 0.012
    )

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.012),
        blur: s * 0.03,
        color: NSColor.black.withAlphaComponent(0.24).cgColor
    )
    attrStr.draw(at: textOrigin)
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in specs {
    let rep = renderIcon(size: px)
    guard let png = rep.representation(using: .png, properties: [:]) else {
        fputs("Failed to encode \(filename)\n", stderr)
        exit(1)
    }
    try png.write(to: outputDir.appendingPathComponent(filename))
}
print("Generated iconset in \(outputDir.path)")
