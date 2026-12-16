import AppKit

// Two folded ledger leaves form an S. Render each size directly from the paths.
func draw(size: Int) throws -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = context
    let cg = context.cgContext
    let scale = CGFloat(size) / 1024
    cg.scaleBy(x: scale, y: scale)

    func color(_ rgb: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
    let plate = NSBezierPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), xRadius: 188, yRadius: 188)
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: NSColor.black.withAlphaComponent(0.27).cgColor)
    color(0x0A2345).setFill()
    plate.fill()
    cg.restoreGState()
    NSGradient(colors: [color(0x12616F), color(0x103451), color(0x071A33)])!.draw(in: plate, angle: -65)
    NSColor.white.withAlphaComponent(0.22).setStroke()
    plate.lineWidth = 3
    plate.stroke()

    let leaf = NSBezierPath()
    leaf.move(to: CGPoint(x: 765, y: 780))
    leaf.line(to: CGPoint(x: 464, y: 780))
    leaf.curve(to: CGPoint(x: 270, y: 606), controlPoint1: CGPoint(x: 340, y: 780), controlPoint2: CGPoint(x: 270, y: 708))
    leaf.curve(to: CGPoint(x: 394, y: 449), controlPoint1: CGPoint(x: 270, y: 528), controlPoint2: CGPoint(x: 312, y: 478))
    leaf.line(to: CGPoint(x: 522, y: 402))
    leaf.line(to: CGPoint(x: 643, y: 493))
    leaf.line(to: CGPoint(x: 453, y: 558))
    leaf.curve(to: CGPoint(x: 465, y: 646), controlPoint1: CGPoint(x: 397, y: 578), controlPoint2: CGPoint(x: 403, y: 646))
    leaf.line(to: CGPoint(x: 631, y: 646))
    leaf.close()
    cg.translateBy(x: 1024, y: 1024)
    cg.rotate(by: .pi)
    NSGradient(starting: color(0x24CCC0), ending: color(0x087B9A))!.draw(in: leaf, angle: -80)
    cg.rotate(by: -.pi)
    cg.translateBy(x: -1024, y: -1024)
    NSGradient(starting: color(0xFFFFFF), ending: color(0xB0FAF0))!.draw(in: leaf, angle: -95)
    return bitmap.representation(using: .png, properties: [:])!
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        let url = folder.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        try draw(size: size * scale).write(to: url, options: .withoutOverwriting)
    }
}
