import AppKit
import Foundation

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let image = NSImage(size: NSSize(width: 1024, height: 1024))
image.lockFocus()
let tile = NSBezierPath(roundedRect: NSRect(x: 104, y: 104, width: 816, height: 816), xRadius: 185, yRadius: 185)
NSGradient(starting: NSColor(srgbRed: 0.06, green: 0.42, blue: 0.36, alpha: 1),
           ending: NSColor(srgbRed: 0.12, green: 0.70, blue: 0.56, alpha: 1))!.draw(in: tile, angle: 45)
NSColor.white.withAlphaComponent(0.95).setFill()
for (x, y, width) in [(290.0, 650.0, 444.0), (340.0, 540.0, 344.0)] {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width, height: 52), xRadius: 26, yRadius: 26).fill()
}
let nest = NSBezierPath()
nest.move(to: NSPoint(x: 280, y: 435))
nest.line(to: NSPoint(x: 372, y: 435))
nest.curve(to: NSPoint(x: 455, y: 366), controlPoint1: NSPoint(x: 385, y: 435), controlPoint2: NSPoint(x: 388, y: 366))
nest.line(to: NSPoint(x: 569, y: 366))
nest.curve(to: NSPoint(x: 652, y: 435), controlPoint1: NSPoint(x: 636, y: 366), controlPoint2: NSPoint(x: 639, y: 435))
nest.line(to: NSPoint(x: 744, y: 435))
nest.line(to: NSPoint(x: 744, y: 325))
nest.curve(to: NSPoint(x: 699, y: 280), controlPoint1: NSPoint(x: 744, y: 295), controlPoint2: NSPoint(x: 729, y: 280))
nest.line(to: NSPoint(x: 325, y: 280))
nest.curve(to: NSPoint(x: 280, y: 325), controlPoint1: NSPoint(x: 295, y: 280), controlPoint2: NSPoint(x: 280, y: 295))
nest.close()
nest.fill()
image.unlockFocus()
for (points, scale) in [(16,1),(16,2),(32,1),(32,2),(128,1),(128,2),(256,1),(256,2),(512,1),(512,2)] {
    let pixels = points * scale
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
}
