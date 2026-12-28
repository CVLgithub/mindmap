#!/usr/bin/env swift
import AppKit
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output-iconset-dir>\n", stderr)
    exit(1)
}

let iconsetURL = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

let specs: [(name: String, px: Int)] = [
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

for spec in specs {
    let s = CGFloat(spec.px)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: spec.px,
        pixelsHigh: spec.px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        continue
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    // Rounded tile matching assets/icon.svg emerald tone (#059669 -> #047857)
    let inset = s * 0.08
    let tile = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: s * 0.22, yRadius: s * 0.22)

    if let grad = NSGradient(
        starting: NSColor(srgbRed: 0.02, green: 0.59, blue: 0.41, alpha: 1.0),
        ending: NSColor(srgbRed: 0.02, green: 0.45, blue: 0.32, alpha: 1.0)
    ) {
        grad.draw(in: tilePath, angle: -90)
    }

    // Minimalist mindmap node & 3 branch nodes in crisp white
    NSColor.white.setStroke()
    NSColor.white.setFill()

    let cx = s * 0.36
    let cy = s * 0.50
    let targets: [NSPoint] = [
        NSPoint(x: s * 0.72, y: s * 0.72),
        NSPoint(x: s * 0.75, y: s * 0.50),
        NSPoint(x: s * 0.72, y: s * 0.28)
    ]

    let branchPath = NSBezierPath()
    for target in targets {
        branchPath.move(to: NSPoint(x: cx, y: cy))
        let midX = (cx + target.x) * 0.5
        branchPath.curve(
            to: target,
            controlPoint1: NSPoint(x: midX, y: cy),
            controlPoint2: NSPoint(x: midX, y: target.y)
        )
    }
    branchPath.lineWidth = max(1.4, s * 0.048)
    branchPath.lineCapStyle = .round
    branchPath.stroke()

    let rootR = s * 0.115
    NSBezierPath(ovalIn: NSRect(x: cx - rootR, y: cy - rootR, width: rootR * 2, height: rootR * 2)).fill()

    let leafR = s * 0.068
    for target in targets {
        NSBezierPath(ovalIn: NSRect(x: target.x - leafR, y: target.y - leafR, width: leafR * 2, height: leafR * 2)).fill()
    }

    NSGraphicsContext.restoreGraphicsState()

    if let png = rep.representation(using: .png, properties: [:]) {
        try png.write(to: iconsetURL.appendingPathComponent(spec.name), options: .atomic)
    }
}
