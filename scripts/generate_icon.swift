import AppKit
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output_iconset_dir>\n", stderr)
    exit(1)
}

let iconsetPath = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: iconsetPath, withIntermediateDirectories: true)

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
    ("icon_512x512@2x.png", 1024),
]

func renderIcon(size: Int) -> Data? {
    let s = CGFloat(size)
    guard let rep = NSBitmapImageRep(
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
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext

    // Background macOS squircle with subtle blue-teal gradient.
    let inset = s * 0.09
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = rect.width * 0.225
    let bgPath = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)

    cg.saveGState()
    bgPath.addClip()
    let colors = [
        NSColor(calibratedRed: 0.11, green: 0.56, blue: 0.96, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.08, green: 0.34, blue: 0.78, alpha: 1.0).cgColor
    ] as CFArray
    if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 1.0]) {
        cg.drawLinearGradient(
            grad,
            start: CGPoint(x: rect.midX, y: rect.maxY),
            end: CGPoint(x: rect.midX, y: rect.minY),
            options: []
        )
    }
    cg.restoreGState()

    // Crisp inner rim highlight.
    NSColor.white.withAlphaComponent(0.22).setStroke()
    bgPath.lineWidth = max(1, s * 0.012)
    bgPath.stroke()

    // Draw SF Symbol lock.shield.fill centered in white.
    let symConfig = NSImage.SymbolConfiguration(pointSize: s * 0.44, weight: .semibold)
    if let symbol = NSImage(systemSymbolName: "lock.open.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(symConfig) {
        let tinted = NSImage(size: symbol.size, flipped: false) { drawRect in
            symbol.draw(in: drawRect)
            NSColor.white.set()
            drawRect.fill(using: .sourceAtop)
            return true
        }
        let targetW = tinted.size.width
        let targetH = tinted.size.height
        let origin = CGPoint(x: (s - targetW) / 2, y: (s - targetH) / 2)
        tinted.draw(in: CGRect(origin: origin, size: tinted.size))
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

for (filename, size) in specs {
    if let data = renderIcon(size: size) {
        let out = (iconsetPath as NSString).appendingPathComponent(filename)
        try data.write(to: URL(fileURLWithPath: out))
    }
}
