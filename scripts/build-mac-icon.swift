// The Mac app icon, drawn in code: a dark notebook with a coral band and
// ribbon on a blue tile, on the macOS icon grid. Writes every size into
// ios/NotebookMac/Assets.xcassets/AppIcon.appiconset.
// Run from the project root with `npm run build:mac:icon`.
import AppKit

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let set = root.appendingPathComponent("ios/NotebookMac/Assets.xcassets/AppIcon.appiconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath { CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil) }
func fillVertical(_ c: CGContext, _ path: CGPath, _ top: CGColor, _ bottom: CGColor, from: CGFloat, to: CGFloat) {
    c.saveGState(); c.addPath(path); c.clip()
    let gradient = CGGradient(colorsSpace: sRGB, colors: [top, bottom] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(gradient, start: CGPoint(x: 512, y: from), end: CGPoint(x: 512, y: to), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.restoreGState()
}

func drawIcon(_ size: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let c = NSGraphicsContext(bitmapImageRep: bitmap)!.cgContext
    c.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)

    // An 824-point tile in a 1024 canvas, as macOS icons are.
    let tile = rounded(CGRect(x: 100, y: 100, width: 824, height: 824), 185)
    c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: color(0, 0.28))
    c.addPath(tile); c.setFillColor(color(0x2F6BFF)); c.fillPath(); c.restoreGState()
    fillVertical(c, tile, color(0x4C86FF), color(0x1C46C9), from: 924, to: 100)

    // Pages behind the cover, their edges showing on the right.
    let cover = CGRect(x: 270, y: 210, width: 470, height: 610)
    c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: -18), blur: 36, color: color(0, 0.35))
    c.addPath(rounded(cover.offsetBy(dx: 22, dy: -14), 44)); c.setFillColor(color(0xF4EFE4)); c.fillPath(); c.restoreGState()
    c.setStrokeColor(color(0xD9D1C1)); c.setLineWidth(3)
    for i in 0..<5 {
        let x = cover.maxX + 6 + CGFloat(i) * 3
        c.move(to: CGPoint(x: x, y: cover.minY + 30)); c.addLine(to: CGPoint(x: x, y: cover.maxY - 40)); c.strokePath()
    }

    // The cover, with a shaded spine and a paper label.
    let coverPath = rounded(cover, 44)
    fillVertical(c, coverPath, color(0x2B2F38), color(0x15171C), from: cover.maxY, to: cover.minY)
    c.saveGState(); c.addPath(coverPath); c.clip()
    c.setFillColor(color(0, 0.28)); c.fill(CGRect(x: cover.minX, y: cover.minY, width: 46, height: cover.height))
    c.setFillColor(color(0xFFFFFF, 0.06)); c.fill(CGRect(x: cover.minX + 46, y: cover.minY, width: 4, height: cover.height))
    c.restoreGState()
    c.addPath(rounded(CGRect(x: 360, y: 560, width: 260, height: 120), 18)); c.setFillColor(color(0xF4EFE4)); c.fillPath()
    c.setFillColor(color(0x2B2F38, 0.6))
    for (y, width) in [(632.0, 170.0), (600.0, 110.0)] { c.addPath(rounded(CGRect(x: 390, y: y, width: width, height: 14), 7)); c.fillPath() }

    // Elastic band and ribbon bookmark.
    let coral = color(0xFF7A50)
    c.setFillColor(coral); c.fill(CGRect(x: 680, y: cover.minY, width: 22, height: cover.height))
    c.setFillColor(color(0, 0.18)); c.fill(CGRect(x: 698, y: cover.minY, width: 4, height: cover.height))
    let ribbon = CGMutablePath()
    ribbon.addLines(between: [CGPoint(x: 560, y: 230), CGPoint(x: 600, y: 230), CGPoint(x: 600, y: 130), CGPoint(x: 580, y: 150), CGPoint(x: 560, y: 130)])
    ribbon.closeSubpath()
    c.addPath(ribbon); c.setFillColor(coral); c.fillPath()

    // A soft highlight across the top of the tile, and a hairline edge.
    c.saveGState(); c.addPath(tile); c.clip()
    let highlight = CGGradient(colorsSpace: sRGB, colors: [color(0xFFFFFF, 0.18), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(highlight, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 700), options: [])
    c.restoreGState()
    c.addPath(tile); c.setStrokeColor(color(0, 0.08)); c.setLineWidth(2); c.strokePath()
    return bitmap.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try drawIcon(points * scale).write(to: set.appendingPathComponent(name))
        images.append(["filename": name, "idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)"])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys]).write(to: set.appendingPathComponent("Contents.json"))
try JSONSerialization.data(withJSONObject: ["info": ["author": "xcode", "version": 1]], options: [.prettyPrinted, .sortedKeys])
    .write(to: set.deletingLastPathComponent().appendingPathComponent("Contents.json"))
print("Wrote \(set.path)")
