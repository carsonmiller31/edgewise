// Renders Resources/AppIcon.icns: a trackpad with a level on each edge.
// Usage: swift scripts/make-icon.swift <output.icns>
import AppKit

let output = CommandLine.arguments.dropFirst().first ?? "Resources/AppIcon.icns"
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Edgewise.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024
    func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
        NSRect(x: x * s, y: y * s, width: w * s, height: h * s)
    }
    // macOS icon grid: 824pt body inset 100pt, ~185pt corner radius.
    let body = NSBezierPath(roundedRect: rect(100, 100, 824, 824), xRadius: 185 * s, yRadius: 185 * s)
    NSGradient(starting: NSColor(white: 0.20, alpha: 1), ending: NSColor(white: 0.06, alpha: 1))!.draw(in: body, angle: -90)

    // The trackpad.
    let pad = NSBezierPath(roundedRect: rect(232, 300, 560, 424), xRadius: 64 * s, yRadius: 64 * s)
    NSColor(white: 1, alpha: 0.10).setFill()
    pad.fill()
    NSColor(white: 1, alpha: 0.30).setStroke()
    pad.lineWidth = 10 * s
    pad.stroke()

    // A level on each edge: brightness low on the left, volume high on the right.
    for (x, level) in [(272.0, 0.38), (704.0, 0.78)] {
        let track = rect(x, 348, 48, 328)
        NSColor(white: 1, alpha: 0.16).setFill()
        NSBezierPath(roundedRect: track, xRadius: 24 * s, yRadius: 24 * s).fill()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: rect(x, 348, 48, 328 * level), xRadius: 24 * s, yRadius: 24 * s).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try render(base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try render(1024).write(to: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("edgewise-icon.png"))
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", output]
try task.run()
task.waitUntilExit()
print(task.terminationStatus == 0 ? "Wrote \(output)" : "iconutil failed")
