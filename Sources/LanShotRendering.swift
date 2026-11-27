import AppKit
import CoreText
import ImageIO
import UniformTypeIdentifiers

let accent = NSColor(srgbRed: 0.26, green: 0.92, blue: 0.65, alpha: 1)

extension CGRect {
    init(corner a: CGPoint, to b: CGPoint) {
        self.init(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}

extension CGPoint {
    func clamped(to rect: CGRect) -> CGPoint {
        CGPoint(x: min(max(x, rect.minX), rect.maxX), y: min(max(y, rect.minY), rect.maxY))
    }
}

enum Tool: String, CaseIterable {
    case select, rectangle, ellipse, arrow, pen, mosaic, text
    var label: String {
        switch self {
        case .select: "移动文字 / 调整选区"; case .rectangle: "矩形"; case .ellipse: "椭圆"
        case .arrow: "箭头"; case .pen: "画笔"; case .mosaic: "马赛克"; case .text: "输入文字"
        }
    }
    var icon: String {
        switch self {
        case .select: "cursorarrow"; case .rectangle: "rectangle"; case .ellipse: "circle"
        case .arrow: "arrow.up.right"; case .pen: "pencil"; case .mosaic: "square.grid.3x3.fill"; case .text: "textformat"
        }
    }
}

struct Mark {
    var tool: Tool
    var start: CGPoint
    var end: CGPoint
    var color: NSColor
    var width: CGFloat
    var points: [CGPoint] = []
    var text = ""
    var mosaicOptions = MosaicOptions()

    private func textLine() -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: max(14, width * 5 + 2), weight: .semibold), .foregroundColor: color
        ]))
    }

    var textBounds: CGRect? {
        guard tool == .text else { return nil }
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let advance = CTLineGetTypographicBounds(textLine(), &ascent, &descent, nil)
        return CGRect(origin: start, size: CGSize(width: ceil(advance), height: ceil(ascent + descent)))
    }

    func translated(dx: CGFloat, dy: CGFloat) -> Mark {
        func offset(_ p: CGPoint) -> CGPoint { .init(x: p.x + dx, y: p.y + dy) }
        var mark = self
        mark.start = offset(start); mark.end = offset(end); mark.points = points.map(offset)
        return mark
    }

    func paint(_ ctx: CGContext, textures: MosaicTextures?, canvas: CGSize) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setStrokeColor(color.cgColor)
        ctx.setFillColor(color.cgColor)
        ctx.setLineWidth(width)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        let rect = CGRect(corner: start, to: end)
        switch tool {
        case .select: break
        case .rectangle: ctx.stroke(rect)
        case .ellipse: ctx.strokeEllipse(in: rect)
        case .arrow:
            let a = atan2(end.y - start.y, end.x - start.x)
            let length = hypot(end.x - start.x, end.y - start.y)
            let head = min(max(width * 4, 12), length * 0.65)
            let base = CGPoint(x: end.x - cos(a) * head * 0.66, y: end.y - sin(a) * head * 0.66)
            ctx.move(to: start); ctx.addLine(to: base); ctx.strokePath()
            ctx.move(to: end)
            ctx.addLine(to: .init(x: end.x - cos(a - 0.48) * head, y: end.y - sin(a - 0.48) * head))
            ctx.addLine(to: .init(x: end.x - cos(a + 0.48) * head, y: end.y - sin(a + 0.48) * head))
            ctx.closePath(); ctx.fillPath()
        case .pen:
            if points.count < 2 {
                ctx.fillEllipse(in: CGRect(x: start.x - width / 2, y: start.y - width / 2, width: width, height: width))
            } else {
                ctx.addLines(between: points); ctx.strokePath()
            }
        case .mosaic:
            let options = mosaicOptions
            if options.area == .rectangle {
                guard !rect.isEmpty else { break }
                ctx.clip(to: rect)
            } else {
                let radius = options.brush.diameter / 2
                if points.count <= 1 {
                    ctx.addEllipse(in: CGRect(x: start.x - radius, y: start.y - radius, width: radius * 2, height: radius * 2))
                } else {
                    let path = CGMutablePath()
                    path.addLines(between: points)
                    ctx.addPath(path.copy(strokingWithWidth: radius * 2, lineCap: .round, lineJoin: .round, miterLimit: 1))
                }
                ctx.clip()
            }
            guard let texture = textures?.texture(options.pattern) else { break }
            ctx.interpolationQuality = options.pattern.style == .pixelate ? .none : .medium
            drawUpright(texture, in: CGRect(origin: .zero, size: canvas), on: ctx)
        case .text:
            let line = textLine()
            var ascent: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, nil, nil)
            ctx.translateBy(x: start.x, y: start.y + ascent)
            ctx.scaleBy(x: 1, y: -1)
            ctx.textMatrix = .identity
            ctx.textPosition = .zero
            CTLineDraw(line, ctx)
        }
    }
}

func drawUpright(_ image: CGImage, in rect: CGRect, on ctx: CGContext) {
    ctx.saveGState()
    ctx.translateBy(x: rect.minX, y: rect.maxY)
    ctx.scaleBy(x: 1, y: -1)
    ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
    ctx.restoreGState()
}

struct Shot {
    let image: CGImage
    let size: CGSize // AppKit points; top-left origin.

    var scaleX: CGFloat { CGFloat(image.width) / size.width }
    var scaleY: CGFloat { CGFloat(image.height) / size.height }
    var canvas: CGRect { CGRect(origin: .zero, size: size) }

    func pixels(_ rect: CGRect) -> CGRect {
        let r = rect.standardized.intersection(canvas)
        guard !r.isNull, !r.isEmpty else { return .zero }
        let x = floor(r.minX * scaleX + 1e-8), y = floor(r.minY * scaleY + 1e-8)
        let right = ceil(r.maxX * scaleX - 1e-8), bottom = ceil(r.maxY * scaleY - 1e-8)
        return CGRect(x: x, y: y, width: right - x, height: bottom - y)
    }

    func rendered(_ rect: CGRect, marks: [Mark], textures: MosaicTextures? = nil) -> CGImage? {
        let crop = pixels(rect)
        guard !crop.isEmpty, let cropped = image.cropping(to: crop) else { return nil }
        guard !marks.isEmpty else { return cropped }
        guard let ctx = bitmap(cropped.width, cropped.height, colorSpace: image.colorSpace) else { return nil }
        ctx.draw(cropped, in: CGRect(origin: .zero, size: crop.size))
        ctx.translateBy(x: -crop.minX, y: crop.maxY)
        ctx.scaleBy(x: scaleX, y: -scaleY)
        ctx.clip(to: rect)
        let mosaic = textures ?? (marks.contains(where: { $0.tool == .mosaic }) ? MosaicTextures(shot: self) : nil)
        for mark in marks { mark.paint(ctx, textures: mosaic, canvas: size) }
        return ctx.makeImage()
    }
}

func bitmap(_ width: Int, _ height: Int, colorSpace: CGColorSpace? = nil) -> CGContext? {
    let space = colorSpace?.model == .rgb ? colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!
    return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                     space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
}

func png(_ image: CGImage) -> Data? {
    let data = NSMutableData()
    guard let writer = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(writer, image, nil)
    return CGImageDestinationFinalize(writer) ? data as Data : nil
}

struct ResizeEdges: OptionSet {
    let rawValue: Int
    static let left = Self(rawValue: 1), right = Self(rawValue: 2)
    static let top = Self(rawValue: 4), bottom = Self(rawValue: 8)

    static func hit(at p: CGPoint, in r: CGRect, tolerance: CGFloat = 7) -> Self {
        guard r.insetBy(dx: -tolerance, dy: -tolerance).contains(p) else { return [] }
        var edges = Self()
        if abs(p.x-r.minX) <= min(tolerance, r.width/2) { edges.insert(.left) }
        else if abs(p.x-r.maxX) <= min(tolerance, r.width/2) { edges.insert(.right) }
        if abs(p.y-r.minY) <= min(tolerance, r.height/2) { edges.insert(.top) }
        else if abs(p.y-r.maxY) <= min(tolerance, r.height/2) { edges.insert(.bottom) }
        return edges
    }

    func resized(_ rect: CGRect, by delta: CGPoint, within bounds: CGRect) -> CGRect {
        var l = rect.minX, r = rect.maxX, t = rect.minY, b = rect.maxY
        let minW = min(rect.width, 8), minH = min(rect.height, 8)
        if contains(.left) { l = min(r - minW, max(bounds.minX, l + delta.x)) }
        if contains(.right) { r = max(l + minW, min(bounds.maxX, r + delta.x)) }
        if contains(.top) { t = min(b - minH, max(bounds.minY, t + delta.y)) }
        if contains(.bottom) { b = max(t + minH, min(bounds.maxY, b + delta.y)) }
        return CGRect(x: l, y: t, width: r-l, height: b-t)
    }
}
