#!/usr/bin/env swift
// Draws the symbol of the program, and writes it with all sizes: swift make-icon.swift Icon.icns
// It is a small tree of nodes, because that is what a document is. Small sizes have fewer and thicker parts.
import AppKit

let target = URL(filePath: CommandLine.arguments.dropFirst().first ?? "Icon.icns")

func draw(_ pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!.retagging(with: .sRGB)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let context = NSGraphicsContext.current!.cgContext
    // All numbers below are for 1024 points, with y from the top
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    context.translateBy(x: 0, y: 1024)
    context.scaleBy(x: 1, y: -1)
    let isSmall = pixels <= 32

    // The usual shape for programs on a Mac, with its margin
    let margin: CGFloat = isSmall ? 64 : 100
    let plate = CGRect(x: margin, y: margin, width: 1024 - 2 * margin, height: 1024 - 2 * margin)
    let shape = NSBezierPath(roundedRect: plate, xRadius: plate.width * 0.225, yRadius: plate.width * 0.225)
    if !isSmall {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.3)
        shadow.shadowBlurRadius = 20 * CGFloat(pixels) / 1024
        shadow.shadowOffset = NSSize(width: 0, height: -10 * CGFloat(pixels) / 1024)
        shadow.set()
        NSColor.black.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
    // The y axis points down here, so the light end comes first at 90 degrees
    NSGradient(starting: NSColor(srgbRed: 0.24, green: 0.56, blue: 0.96, alpha: 1), ending: NSColor(srgbRed: 0.13, green: 0.25, blue: 0.68, alpha: 1))!.draw(in: shape, angle: 90)

    // A node with children below it, as in the list of the window
    // At 16 points, a pixel is 64 wide, so the small one keeps to multiples of that
    let bar: CGFloat = isSmall ? 128 : 104
    let line: CGFloat = isSmall ? 64 : 34
    let rows: [(y: CGFloat, width: CGFloat)] = isSmall ? [(512, 384), (704, 384)] : [(470, 400), (620, 300), (770, 400)]
    let root = CGRect(x: isSmall ? 192 : 236, y: isSmall ? 256 : 250, width: isSmall ? 512 : 420, height: bar)
    let trunk = root.minX + (isSmall ? 96 : 62)
    let children = isSmall ? CGFloat(448) : 420
    let branches = NSBezierPath()
    branches.lineWidth = line
    branches.lineJoinStyle = .round
    let middle: CGFloat = isSmall ? 32 : 0
    branches.move(to: NSPoint(x: trunk, y: root.maxY - 4))
    branches.line(to: NSPoint(x: trunk, y: rows.last!.y + middle))
    branches.line(to: NSPoint(x: children + 10, y: rows.last!.y + middle))
    for row in rows.dropLast() {
        branches.move(to: NSPoint(x: trunk, y: row.y + middle))
        branches.line(to: NSPoint(x: children + 10, y: row.y + middle))
    }
    NSColor(srgbRed: 0.72, green: 0.84, blue: 1, alpha: 1).setStroke()
    branches.stroke()
    func fill(_ frame: CGRect, _ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: frame, xRadius: bar * 0.32, yRadius: bar * 0.32).fill()
    }
    fill(root, .white)
    for (index, row) in rows.enumerated() {
        // One of them is selected
        fill(CGRect(x: children, y: row.y - bar / 2, width: row.width, height: bar), index == (isSmall ? 0 : 1) ? NSColor(srgbRed: 1, green: 0.78, blue: 0.25, alpha: 1) : .white)
    }
    return bitmap.representation(using: .png, properties: [:])!
}

let folder = FileManager.default.temporaryDirectory.appending(path: "binc-explorer-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: folder) }
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        try draw(size * scale).write(to: folder.appending(path: "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"))
    }
}
let tool = try Process.run(URL(filePath: "/usr/bin/iconutil"), arguments: ["-c", "icns", "-o", target.path, folder.path])
tool.waitUntilExit()
exit(tool.terminationStatus)
