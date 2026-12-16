import AppKit

// Draw the same sky gradient and waveform as the controls at each Dock scale.
let directory = URL(fileURLWithPath: CommandLine.arguments[1])
let sky = NSColor(srgbRed: 0.17, green: 0.72, blue: 0.91, alpha: 1)
let blue = NSColor(srgbRed: 0.18, green: 0.30, blue: 0.83, alpha: 1)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let size = points * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let context = NSGraphicsContext.current!.cgContext
        context.scaleBy(x: CGFloat(size) / 100, y: CGFloat(size) / 100)
        let rect = CGRect(x: 9, y: 9, width: 82, height: 82)
        let path = NSBezierPath(roundedRect: rect, xRadius: 19, yRadius: 19)
        context.setShadow(offset: CGSize(width: 0, height: -1.5), blur: 3,
                          color: NSColor.black.withAlphaComponent(0.23).cgColor)
        sky.setFill()
        path.fill()
        context.setShadow(offset: .zero, blur: 0, color: nil)
        NSGradient(starting: sky, ending: blue)!.draw(in: path, angle: -58)
        NSColor.white.setFill()
        for (index, height) in [14, 32, 50, 25, 39, 17].enumerated() {
            let bar = CGRect(x: CGFloat(25 + index * 9), y: 50 - CGFloat(height) / 2,
                             width: 5, height: CGFloat(height))
            NSBezierPath(roundedRect: bar, xRadius: 2.5, yRadius: 2.5).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 2 ? "@2x" : ""
        let url = directory.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
        try bitmap.representation(using: .png, properties: [:])!.write(to: url)
    }
}
