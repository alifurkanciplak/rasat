// Draws the Rasat icon: isotherms around a hot spot. Usage: swift make-icon.swift <output.iconset>
import AppKit

let folder = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func draw(_ pixels: Int) -> Data {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(pixels) / 1024
    context.scaleBy(x: s, y: s)
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    context.addPath(tile)
    context.clip()
    let ground = CGGradient(colorsSpace: nil, colors: [color(0x1D3330), color(0x0D1716)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(ground, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // Closed contours, outermost first. The wobble shrinks toward the peak, as on a real survey map.
    let ramp: [UInt32] = [0x36544F, 0x3F6F7E, 0x4C86A0, 0x55A392, 0xA9B064, 0xE0AE48, 0xE8793A]
    let count = pixels <= 32 ? 4 : ramp.count
    for i in 0..<count {
        let t = CGFloat(i) / CGFloat(count - 1)
        let radius = 470 * (1 - t) + 62 * t
        let center = CGPoint(x: 512 + 74 * t, y: 512 + 58 * t)
        let path = CGMutablePath()
        for step in 0...180 {
            let a = CGFloat(step) / 180 * 2 * .pi
            let wobble = 1 + (1 - t) * (0.10 * sin(2 * a + 0.7) + 0.06 * sin(3 * a + 2.1)) + 0.03 * sin(2 * a)
            let p = CGPoint(x: center.x + cos(a) * radius * wobble, y: center.y + sin(a) * radius * wobble * 0.88)
            if step == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        path.closeSubpath()
        let hue = ramp[Int((t * CGFloat(ramp.count - 1)).rounded())]
        context.addPath(path)
        context.setFillColor(color(hue, i == count - 1 ? 1 : 0.13))
        context.fillPath()
        context.addPath(path)
        context.setStrokeColor(color(hue))
        context.setLineWidth(pixels <= 32 ? 44 : 17)
        context.strokePath()
    }
    let image = NSBitmapImageRep(cgImage: context.makeImage()!)
    return image.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: URL(fileURLWithPath: "\(folder)/icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: URL(fileURLWithPath: "\(folder)/icon_\(size)x\(size)@2x.png"))
}
