import AppKit
import SwiftUI

func sparkle(x: CGFloat, y: CGFloat, radius: CGFloat) -> NSBezierPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: x, y: y + radius))
    for quarter in 0..<4 {
        let transform = CGAffineTransform(translationX: x, y: y)
            .rotated(by: -.pi / 2 * CGFloat(quarter))
            .scaledBy(x: radius, y: radius)
        path.addCurve(to: CGPoint(x: 1, y: 0),
                      control1: CGPoint(x: 0.2, y: 0.31),
                      control2: CGPoint(x: 0.31, y: 0.2), transform: transform)
    }
    path.closeSubpath()
    return NSBezierPath(cgPath: path)
}

func icon(_ pixels: Int) throws -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    let k = CGFloat(pixels) / 1024.0
    context.cgContext.scaleBy(x: k, y: k)
    func drawShadow(for path: NSBezierPath, color: NSColor) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let shadow = NSShadow()
        shadow.shadowColor = color
        shadow.shadowBlurRadius = 22 * k
        shadow.shadowOffset = NSSize(width: 0, height: -10 * k)
        shadow.set()
        NSColor.white.setFill()
        path.fill()
    }

    let bounds = NSRect(x: 100, y: 100, width: 824, height: 824)
    let tile = NSBezierPath(cgPath: RoundedRectangle(cornerRadius: 185, style: .continuous).path(in: bounds).cgPath)
    drawShadow(for: tile, color: NSColor.black.withAlphaComponent(0.21))
    let base = NSColor(srgbRed: 0.95, green: 0.96, blue: 0.99, alpha: 1)
    NSGradient(colors: [base, .white, .white])!.draw(in: tile, angle: 90)

    let moon = NSBezierPath()
    moon.move(to: NSPoint(x: 535, y: 804))
    moon.curve(to: NSPoint(x: 776, y: 424), controlPoint1: NSPoint(x: 416, y: 600), controlPoint2: NSPoint(x: 571, y: 397))
    moon.curve(to: NSPoint(x: 255, y: 466), controlPoint1: NSPoint(x: 680, y: 154), controlPoint2: NSPoint(x: 300, y: 200))
    moon.curve(to: NSPoint(x: 535, y: 804), controlPoint1: NSPoint(x: 218, y: 655), controlPoint2: NSPoint(x: 365, y: 807))
    moon.close()
    let midnight = NSColor(srgbRed: 0.14, green: 0.14, blue: 0.53, alpha: 1)
    drawShadow(for: moon, color: midnight.withAlphaComponent(0.17))
    let indigo = NSGradient(colors: [midnight,
                                     NSColor(srgbRed: 0.27, green: 0.30, blue: 0.86, alpha: 1),
                                     NSColor(srgbRed: 0.48, green: 0.60, blue: 1, alpha: 1)])!
    indigo.draw(in: moon, angle: 120)

    let gold = NSGradient(starting: NSColor(srgbRed: 0.99, green: 0.49, blue: 0.04, alpha: 1),
                          ending: NSColor(srgbRed: 1, green: 0.81, blue: 0.19, alpha: 1))!
    gold.draw(in: sparkle(x: 672, y: 659, radius: 123), angle: 105)
    // The two smaller stars would look like stray pixels at 16 and 32 px.
    if pixels >= 64 {
        gold.draw(in: sparkle(x: 789, y: 778, radius: 43), angle: 105)
        gold.draw(in: sparkle(x: 764, y: 542, radius: 32), angle: 105)
    }
    return rep.representation(using: .png, properties: [:])!
}
let output = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let file = "icon_\(size)x\(size)" + (factor == 1 ? "" : "@2x") + ".png"
        try icon(size * factor).write(to: output.appendingPathComponent(file))
    }
}

