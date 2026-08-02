import AppKit
import Foundation

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: render_icons.swift OUTPUT_DIRECTORY\n", stderr)
    exit(2)
}

let outputDirectory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

func render(_ emoji: String, name: String) throws {
    let size = NSSize(width: 56, height: 56)
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(size.width),
        pixelsHigh: Int(size.height),
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { throw NSError(domain: "MTMRIcons", code: 1) }

    bitmap.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSColor.clear.setFill()
    NSRect(origin: .zero, size: size).fill()

    let font = NSFont(name: "Apple Color Emoji", size: 38) ?? NSFont.systemFont(ofSize: 38)
    let attributes: [NSAttributedString.Key: Any] = [.font: font]
    let text = NSAttributedString(string: emoji, attributes: attributes)
    let textSize = text.size()
    text.draw(at: NSPoint(x: (size.width - textSize.width) / 2, y: (size.height - textSize.height) / 2 - 1))
    NSGraphicsContext.restoreGraphicsState()

    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "MTMRIcons", code: 2)
    }
    try png.write(to: outputDirectory.appendingPathComponent(name), options: .atomic)
}

try render("☀️", name: "brightness-emoji.png")
try render("🔉", name: "volume-emoji.png")
try render("⌨️", name: "keyboard-emoji.png")
