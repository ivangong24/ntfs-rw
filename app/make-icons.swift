// Draws the two icons used by NTFS Drives and writes them as .icns files:
//   Volume.icns   — the drive shown on the desktop and in Finder
//   AppIcon.icns  — the app itself
//
//   swiftc -O -o make-icons make-icons.swift && ./make-icons <output-dir>

import AppKit

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func gradient(_ colors: [CGColor], _ stops: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: stops)!
}

/// Draws the drive inside `box` (any size; the art is designed on a 600×800 grid).
func drawDrive(_ ctx: CGContext, in box: CGRect, shadow: Bool) {
    ctx.saveGState()
    ctx.translateBy(x: box.minX, y: box.minY)
    ctx.scaleBy(x: box.width / 600, y: box.height / 800)
    let k = box.width / 600      // shadows are measured in output pixels, not in the scaled grid

    let body = CGRect(x: 0, y: 0, width: 600, height: 800)
    let shape = CGPath(roundedRect: body, cornerWidth: 96, cornerHeight: 96, transform: nil)
    let baseHeight: CGFloat = 168

    if shadow {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -18 * k), blur: 44 * k, color: color(0x0B1E44, 0.38))
        ctx.addPath(shape); ctx.setFillColor(color(0x1F5FD6)); ctx.fillPath()
        ctx.restoreGState()
    }

    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()

    // blue face
    ctx.drawLinearGradient(gradient([color(0x5AA9FF), color(0x2F7BF0), color(0x1B56C9)], [0, 0.45, 1]),
                           start: CGPoint(x: 0, y: 800), end: CGPoint(x: 0, y: baseHeight), options: [])
    // soft sheen across the upper left
    ctx.drawRadialGradient(gradient([color(0xFFFFFF, 0.30), color(0xFFFFFF, 0)], [0, 1]),
                           startCenter: CGPoint(x: 150, y: 760), startRadius: 0,
                           endCenter: CGPoint(x: 150, y: 760), endRadius: 520, options: [])

    // aluminium base
    let base = CGRect(x: 0, y: 0, width: 600, height: baseHeight)
    ctx.saveGState()
    ctx.clip(to: base)
    ctx.drawLinearGradient(gradient([color(0xF4F6F9), color(0xD9DEE6), color(0xB9C0CC)], [0, 0.55, 1]),
                           start: CGPoint(x: 0, y: baseHeight), end: CGPoint(x: 0, y: 0), options: [])
    ctx.restoreGState()
    // seam between face and base
    ctx.setFillColor(color(0x0E3A94, 0.55)); ctx.fill(CGRect(x: 0, y: baseHeight, width: 600, height: 7))
    ctx.setFillColor(color(0xFFFFFF, 0.85)); ctx.fill(CGRect(x: 0, y: baseHeight - 6, width: 600, height: 6))

    // activity light
    let led = CGRect(x: 462, y: 62, width: 46, height: 46)
    ctx.setFillColor(color(0x8A93A3, 0.55)); ctx.fillEllipse(in: led.insetBy(dx: -7, dy: -7))
    ctx.drawRadialGradient(gradient([color(0xB6FFCB), color(0x34C759), color(0x1E9E43)], [0, 0.55, 1]),
                           startCenter: CGPoint(x: led.midX - 6, y: led.midY + 7), startRadius: 0,
                           endCenter: CGPoint(x: led.midX, y: led.midY), endRadius: 25, options: [])
    // re-clip LED to a circle by painting the ring back over the overflow
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    // (LED overflow fix) redraw base around the LED
    ctx.saveGState()
    let ring = CGMutablePath()
    ring.addRect(CGRect(x: 400, y: 20, width: 180, height: 130))
    ring.addEllipse(in: led)
    ctx.addPath(ring); ctx.clip(using: .evenOdd)
    ctx.clip(to: CGRect(x: 0, y: 0, width: 600, height: baseHeight - 6))
    ctx.drawLinearGradient(gradient([color(0xF4F6F9), color(0xD9DEE6), color(0xB9C0CC)], [0, 0.55, 1]),
                           start: CGPoint(x: 0, y: baseHeight), end: CGPoint(x: 0, y: 0), options: [])
    ctx.restoreGState()
    ctx.setStrokeColor(color(0x6F7888, 0.6)); ctx.setLineWidth(5); ctx.strokeEllipse(in: led.insetBy(dx: -2.5, dy: -2.5))

    // "NTFS" label
    let font = NSFont.systemFont(ofSize: 150, weight: .heavy)
    let rounded = font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 150) } ?? font
    let text = NSAttributedString(string: "NTFS", attributes: [
        .font: rounded, .foregroundColor: NSColor(white: 1, alpha: 0.96), .kern: 4,
    ])
    let line = CTLineCreateWithAttributedString(text)
    let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
    ctx.setShadow(offset: CGSize(width: 0, height: -5 * k), blur: 12 * k, color: color(0x0A2E7A, 0.45))
    ctx.textPosition = CGPoint(x: (600 - bounds.width) / 2 - bounds.minX, y: 505)
    CTLineDraw(line, ctx)
    ctx.setShadow(offset: .zero, blur: 0, color: nil)

    // read / write arrows under the label
    func arrow(x: CGFloat, up: Bool) {
        let p = CGMutablePath()
        let top: CGFloat = 430, bottom: CGFloat = 270
        let tip = up ? top : bottom, tail = up ? bottom : top, d: CGFloat = up ? -1 : 1
        p.move(to: CGPoint(x: x, y: tail)); p.addLine(to: CGPoint(x: x, y: tip))
        p.move(to: CGPoint(x: x - 46, y: tip + d * 50)); p.addLine(to: CGPoint(x: x, y: tip))
        p.addLine(to: CGPoint(x: x + 46, y: tip + d * 50))
        ctx.addPath(p)
    }
    ctx.setStrokeColor(color(0xFFFFFF, 0.92)); ctx.setLineWidth(30)
    ctx.setLineCap(.round); ctx.setLineJoin(.round)
    arrow(x: 245, up: true); arrow(x: 355, up: false)
    ctx.strokePath()

    // rim light
    ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 4, dy: 4), cornerWidth: 92, cornerHeight: 92, transform: nil))
    ctx.setStrokeColor(color(0xFFFFFF, 0.28)); ctx.setLineWidth(8); ctx.strokePath()
    ctx.restoreGState()

    ctx.restoreGState()
}

func drawVolume(_ ctx: CGContext, size s: CGFloat) {
    // 600×800 art centred on a square canvas with room for the shadow
    let h = s * 0.80, w = h * 0.75
    drawDrive(ctx, in: CGRect(x: (s - w) / 2, y: s * 0.115, width: w, height: h), shadow: true)
}

func drawApp(_ ctx: CGContext, size s: CGFloat) {
    let tile = CGRect(x: s * 0.098, y: s * 0.098, width: s * 0.804, height: s * 0.804)
    let path = CGPath(roundedRect: tile, cornerWidth: s * 0.185, cornerHeight: s * 0.185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: color(0x000000, 0.28))
    ctx.addPath(path); ctx.setFillColor(color(0xFFFFFF)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    ctx.drawLinearGradient(gradient([color(0xFFFFFF), color(0xE6ECF5)], [0, 1]),
                           start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])
    ctx.restoreGState()
    let h = s * 0.56, w = h * 0.75
    drawDrive(ctx, in: CGRect(x: (s - w) / 2, y: (s - h) / 2 + s * 0.005, width: w, height: h), shadow: true)
}

func png(_ pixels: Int, _ draw: (CGContext, CGFloat) -> Void) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let g = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = g
    g.cgContext.clear(CGRect(x: 0, y: 0, width: pixels, height: pixels))   // start fully transparent
    g.cgContext.interpolationQuality = .high
    draw(g.cgContext, CGFloat(pixels))
    g.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}

func makeIcns(_ name: String, in dir: URL, _ draw: (CGContext, CGFloat) -> Void) throws {
    let set = dir.appendingPathComponent("\(name).iconset")
    try? FileManager.default.removeItem(at: set)
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
        let file = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try png(points * scale, draw).write(to: set.appendingPathComponent(file))
    }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    p.arguments = ["-c", "icns", "-o", dir.appendingPathComponent("\(name).icns").path, set.path]
    try p.run(); p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw NSError(domain: "iconutil", code: Int(p.terminationStatus)) }
    try? FileManager.default.removeItem(at: set)
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
try makeIcns("Volume", in: out, drawVolume)
try makeIcns("AppIcon", in: out, drawApp)
// previews for eyeballing
try png(512, drawVolume).write(to: out.appendingPathComponent("Volume-preview.png"))
try png(512, drawApp).write(to: out.appendingPathComponent("AppIcon-preview.png"))
try png(32, drawVolume).write(to: out.appendingPathComponent("Volume-32.png"))
print("Wrote Volume.icns and AppIcon.icns to \(out.path)")
