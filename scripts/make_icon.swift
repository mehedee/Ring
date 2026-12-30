// Renders scripts/icons/*.svg into the asset catalog. Run from the repository root: swift scripts/make_icon.swift
import AppKit

let assets = URL(fileURLWithPath: "RingtoneStudio/Resources/Assets.xcassets")

func render(_ name: String, _ size: Int) -> Data {
    let image = NSImage(contentsOfFile: "scripts/icons/\(name).svg")!
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
    return bitmap.representation(using: .png, properties: [:])!
}

func write(_ folder: String, _ files: [(name: String, data: Data, info: [String: String])]) throws {
    let directory = assets.appendingPathComponent(folder)
    try? FileManager.default.removeItem(at: directory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for file in files { try file.data.write(to: directory.appendingPathComponent(file.name)) }
    let contents: [String: Any] = ["images": files.map { $0.info.merging(["filename": $0.name]) { $1 } }, "info": ["author": "xcode", "version": 1]]
    try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("Contents.json"))
}

try write("AppIcon.appiconset", [16, 32, 128, 256, 512].flatMap { size in [1, 2].map { scale in
    ("icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png", render("midnight", size * scale),
     ["idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x"])
} })
for (folder, name) in [("IconMidnight", "midnight"), ("IconPearl", "pearl")] {
    try write("\(folder).imageset", [("\(name).png", render(name, 1024), ["idiom": "universal"])])
}
