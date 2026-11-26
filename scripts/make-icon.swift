// Draws the AgentDeck icon and writes a 1024px PNG. Usage: swift scripts/make-icon.swift out.png
import AppKit

let size: CGFloat = 1024
let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

// Rounded-square plate on the standard macOS icon grid.
let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
let platePath = CGPath(roundedRect: plate, cornerWidth: 186, cornerHeight: 186, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
ctx.addPath(platePath)
ctx.setFillColor(NSColor.black.cgColor)
ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(platePath)
ctx.clip()
let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
    NSColor(srgbRed: 0.16, green: 0.13, blue: 0.36, alpha: 1).cgColor,
    NSColor(srgbRed: 0.07, green: 0.07, blue: 0.16, alpha: 1).cgColor,
] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
ctx.restoreGState()

// Three stacked agent cards, each with a status light and an activity line.
let lights: [NSColor] = [
    NSColor(srgbRed: 0.20, green: 0.55, blue: 0.93, alpha: 1),   // working
    NSColor(srgbRed: 0.95, green: 0.65, blue: 0.00, alpha: 1),   // needs you
    NSColor(srgbRed: 0.04, green: 0.67, blue: 0.14, alpha: 1),   // idle
]
let cardWidths: [CGFloat] = [560, 560, 560]
for i in 0..<3 {
    let y = 628 - CGFloat(i) * 168
    let rect = CGRect(x: (size - cardWidths[i]) / 2, y: y, width: cardWidths[i], height: 128)
    let path = CGPath(roundedRect: rect, cornerWidth: 34, cornerHeight: 34, transform: nil)
    ctx.addPath(path)
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.10).cgColor)
    ctx.fillPath()
    ctx.addPath(path)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
    ctx.setLineWidth(4)
    ctx.strokePath()

    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 26, color: lights[i].withAlphaComponent(0.9).cgColor)
    ctx.setFillColor(lights[i].cgColor)
    ctx.fillEllipse(in: CGRect(x: rect.minX + 38, y: rect.midY - 24, width: 48, height: 48))
    ctx.restoreGState()

    let bars: [CGFloat] = i == 0 ? [300, 190] : i == 1 ? [240, 300] : [330, 150]
    for (b, w) in bars.enumerated() {
        let bar = CGRect(x: rect.minX + 124, y: rect.midY + 10 - CGFloat(b) * 40, width: w, height: 20)
        ctx.addPath(CGPath(roundedRect: bar, cornerWidth: 10, cornerHeight: 10, transform: nil))
        ctx.setFillColor(NSColor.white.withAlphaComponent(b == 0 ? 0.85 : 0.38).cgColor)
        ctx.fillPath()
    }
}
image.unlockFocus()

let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
let scaled = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4,
                              hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: scaled)
rep.draw(in: NSRect(x: 0, y: 0, width: 1024, height: 1024))
NSGraphicsContext.restoreGraphicsState()
try! scaled.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
