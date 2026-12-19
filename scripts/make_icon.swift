// Generates the app icon PNGs (blue squircle with a waveform and a selection bracket).
// Usage: swift scripts/make_icon.swift <AppIcon.appiconset directory>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    let ctx = NSGraphicsContext.current!.cgContext
    let inset = s * 0.1
    let rect = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let shape = CGPath(roundedRect: rect, cornerWidth: rect.width * 0.225, cornerHeight: rect.width * 0.225, transform: nil)
    ctx.addPath(shape); ctx.clip()
    let colors = [NSColor(srgbRed: 0.16, green: 0.55, blue: 1, alpha: 1).cgColor, NSColor(srgbRed: 0.0, green: 0.30, blue: 0.85, alpha: 1).cgColor] as CFArray
    ctx.drawLinearGradient(CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!,
                           start: CGPoint(x: 0, y: s), end: CGPoint(x: 0, y: 0), options: [])
    // Selection band.
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.18).cgColor)
    ctx.fill(CGRect(x: rect.minX + rect.width * 0.38, y: rect.minY, width: rect.width * 0.34, height: rect.height))
    // Waveform bars.
    let bars = 15
    let barW = rect.width / CGFloat(bars * 2 + 1)
    let heights: [CGFloat] = [0.12, 0.22, 0.35, 0.28, 0.45, 0.6, 0.78, 0.66, 0.84, 0.55, 0.4, 0.5, 0.3, 0.2, 0.12]
    ctx.setFillColor(NSColor.white.cgColor)
    for i in 0..<bars {
        let h = rect.height * 0.7 * heights[i]
        let x = rect.minX + barW * CGFloat(2 * i + 1)
        ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: rect.midY - h / 2, width: barW, height: h), cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil))
    }
    ctx.fillPath()
    // Handles.
    ctx.setFillColor(NSColor(srgbRed: 1, green: 0.78, blue: 0.2, alpha: 1).cgColor)
    for x in [rect.minX + rect.width * 0.38, rect.minX + rect.width * 0.72] {
        ctx.fill(CGRect(x: x - s * 0.006, y: rect.minY + rect.height * 0.1, width: s * 0.012, height: rect.height * 0.8))
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
var images: [[String: String]] = []
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try! render(size * scale).write(to: out.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x", "filename": name])
    }
}
let json = try! JSONSerialization.data(withJSONObject: ["images": images, "info": ["author": "xcode", "version": 1]], options: [.prettyPrinted, .sortedKeys])
try! json.write(to: out.appendingPathComponent("Contents.json"))
print("icons written")
