// Puts the DEV badge on every picture of an iconset, for scripts/build-app.sh debug.
// Usage: swift scripts/dev-icon.swift <folder.iconset>
import AppKit

let folder = URL(filePath: CommandLine.arguments[1])
let orange = NSColor(srgbRed: 1, green: 0.54, blue: 0, alpha: 1)

for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
    // "icon_32x32@2x.png" is the 32 point picture.
    let points = Int(file.lastPathComponent.dropFirst("icon_".count).prefix { $0.isNumber })!
    let old = NSBitmapImageRep(data: try Data(contentsOf: file))!
    let pixels = old.pixelsWide
    let new = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!

    // Measured on a 1024 canvas, from the lower left. The icon's own shape is 100...924 with rounded corners.
    let hasText = points > 32
    let badge = hasText ? NSRect(x: 536, y: 134, width: 338, height: 142) : NSRect(x: 685, y: 127, width: 210, height: 210)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: new)
    old.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    let scale = NSAffineTransform()
    scale.scale(by: CGFloat(pixels) / 1024)
    scale.concat()
    orange.setFill()
    let capsule = NSBezierPath(roundedRect: badge, xRadius: badge.height / 2, yRadius: badge.height / 2)
    capsule.fill()
    if hasText {
        let text = NSAttributedString(string: "DEV", attributes: [
            .font: NSFont.systemFont(ofSize: 108, weight: .heavy), .foregroundColor: NSColor.white, .kern: 2,
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2))
    }
    NSGraphicsContext.restoreGraphicsState()

    // The badge must not stick out of the icon's shape: the picture was opaque wherever it went.
    for x in 0..<pixels {
        for y in 0..<pixels {
            let point = NSPoint(x: (CGFloat(x) + 0.5) * 1024 / CGFloat(pixels), y: (CGFloat(pixels - y) - 0.5) * 1024 / CGFloat(pixels))
            if capsule.contains(point), old.colorAt(x: x, y: y)!.alphaComponent < 0.5 {
                fatalError("the badge sticks out of \(file.lastPathComponent)")
            }
        }
    }
    try new.representation(using: .png, properties: [:])!.write(to: file)
}
