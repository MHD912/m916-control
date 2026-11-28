import AppKit
import Foundation

let base = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

func render(_ pixels: Int) throws -> Data {
    let image = NSImage(size: NSSize(width: 1024, height: 1024), flipped: false) { _ in
        let bounds = NSRect(x: 104, y: 104, width: 816, height: 816)
        let tile = NSBezierPath(roundedRect: bounds, xRadius: 176, yRadius: 176)
        NSGradient(starting: NSColor(srgbRed: 0.09, green: 0.22, blue: 0.29, alpha: 1),
                   ending: NSColor(srgbRed: 0.03, green: 0.09, blue: 0.14, alpha: 1))?.draw(in: tile, angle: -45)
        NSColor(srgbRed: 0.65, green: 0.91, blue: 0.94, alpha: 0.18).setStroke()
        tile.lineWidth = 5
        tile.stroke()

        let accent = NSColor(srgbRed: 0.46, green: 0.91, blue: 0.87, alpha: 1)
        let mouse = NSBezierPath(roundedRect: NSRect(x: 344, y: 245, width: 336, height: 535),
                                 xRadius: 163, yRadius: 163)
        accent.setStroke()
        mouse.lineWidth = 34
        mouse.stroke()

        let seam = NSBezierPath()
        seam.move(to: NSPoint(x: 512, y: 771))
        seam.line(to: NSPoint(x: 512, y: 640))
        seam.move(to: NSPoint(x: 361, y: 566))
        seam.line(to: NSPoint(x: 663, y: 566))
        seam.lineWidth = 23
        seam.lineCapStyle = .round
        seam.stroke()

        accent.setFill()
        NSBezierPath(roundedRect: NSRect(x: 484, y: 587, width: 56, height: 120),
                     xRadius: 28, yRadius: 28).fill()
        return true
    }
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

func bigEndian(_ length: Int) -> Data {
    var size = UInt32(length).bigEndian
    return Data(bytes: &size, count: MemoryLayout<UInt32>.size)
}

let representations = [("icp4", 16), ("icp5", 32), ("icp6", 64), ("ic07", 128),
                       ("ic08", 256), ("ic09", 512), ("ic10", 1024)]
var records = Data()
for (type, pixels) in representations {
    let image = try render(pixels)
    records.append(Data(type.utf8))
    records.append(bigEndian(image.count + 8))
    records.append(image)
}
let header = Data("icns".utf8) + bigEndian(records.count + 8)
try (header + records).write(to: base.appending(path: "AppIcon.icns"), options: .atomic)
