import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let path = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
}
func generate(_ size: Int, _ name: String) {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: CGFloat(size)/1024, y: CGFloat(size)/1024)
    let plate = CGRect(x: 100, y: 108, width: 824, height: 824)
    let shape = CGPath(roundedRect: plate, cornerWidth: 183, cornerHeight: 183, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -24), blur: 38, color: color(0.04, 0.10, 0.10, 0.44))
    ctx.setFillColor(color(0.08, 0.15, 0.16)); ctx.addPath(shape); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState(); ctx.addPath(shape); ctx.clip()
    let gradient = CGGradient(colorsSpace: space, colors: [color(0.18, 0.31, 0.34), color(0.08, 0.14, 0.17)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 210, y: 941), end: CGPoint(x: 944, y: 142), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.setLineWidth(1.1); ctx.setStrokeColor(color(0.69, 1, 0.92, 0.10))
    for offset in stride(from: -256, through: 1280, by: 52) {
        ctx.move(to: CGPoint(x: offset, y: 0)); ctx.addLine(to: CGPoint(x: offset + 290, y: 1024))
    }
    ctx.strokePath()
    ctx.restoreGState()
    ctx.setStrokeColor(color(0.65, 0.91, 0.84, 0.32)); ctx.setLineWidth(3)
    ctx.addPath(shape); ctx.strokePath()
    let lo: CGFloat = 290, hi: CGFloat = 734, corner: CGFloat = 113
    ctx.setStrokeColor(color(0.32, 0.96, 0.70)); ctx.setLineWidth(37); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    for (x, y, sx, sy) in [(lo, lo, 1.0, 1.0), (hi, hi, -1.0, -1.0), (lo, hi, 1.0, -1.0), (hi, lo, -1.0, 1.0)] {
        ctx.move(to: CGPoint(x: x, y: y + sy * corner)); ctx.addLine(to: CGPoint(x: x, y: y)); ctx.addLine(to: CGPoint(x: x + sx * corner, y: y))
    }
    ctx.strokePath()
    ctx.setStrokeColor(color(0.88, 1, 0.96)); ctx.setLineWidth(27)
    ctx.move(to: CGPoint(x: 451, y: 469)); ctx.addLine(to: CGPoint(x: 496, y: 423)); ctx.addLine(to: CGPoint(x: 595, y: 523)); ctx.strokePath()
    let dest = CGImageDestinationCreateWithURL(path.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(dest))
}
for size in [16, 32, 128, 256, 512] {
    generate(size, "icon_\(size)x\(size).png")
    generate(size * 2, "icon_\(size)x\(size)@2x.png")
}
