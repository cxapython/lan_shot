import AppKit
import CoreImage

struct MosaicPattern: Hashable {
    enum Style: Int { case pixelate, blur }
    enum Strength: Int {
        case fine, medium, coarse
        var blockSize: CGFloat { [5, 9, 17][rawValue] }
        var blurRadius: CGFloat { [3, 7, 14][rawValue] }
    }
    var style: Style = .pixelate
    var strength: Strength = .medium
}

struct MosaicOptions: Equatable {
    enum Area: Int { case rectangle, brush }
    enum Brush: Int {
        case small, medium, large
        var diameter: CGFloat { [16, 32, 64][rawValue] }
    }
    var pattern = MosaicPattern()
    var area: Area = .rectangle
    var brush: Brush = .medium
}

// One texture per style/strength, shared by strokes and export for this frozen screenshot.
final class MosaicTextures {
    private static let blurContext = CIContext(options: [.cacheIntermediates: false])
    private let shot: Shot
    private var images = [MosaicPattern: CGImage]()

    init(shot: Shot) { self.shot = shot }

    func texture(_ pattern: MosaicPattern) -> CGImage? {
        if let cached = images[pattern] { return cached }
        let image: CGImage?
        switch pattern.style {
        case .pixelate:
            image = scaled(step: pattern.strength.blockSize)
        case .blur:
            // A reduced-resolution blur texture is sufficient; masks still use full output resolution.
            if let base = scaled(step: 2) {
                let input = CIImage(cgImage: base)
                let radius = pattern.strength.blurRadius * CGFloat(base.width) / shot.size.width
                let filtered = input.clampedToExtent().applyingGaussianBlur(sigma: Double(radius)).cropped(to: input.extent)
                image = Self.blurContext.createCGImage(filtered, from: input.extent)
            } else { image = nil }
        }
        if let image { images[pattern] = image }
        return image
    }

    private func scaled(step: CGFloat) -> CGImage? {
        let width = max(1, Int(ceil(shot.size.width / step))), height = max(1, Int(ceil(shot.size.height / step)))
        guard let context = bitmap(width, height, colorSpace: shot.image.colorSpace) else { return nil }
        context.interpolationQuality = .medium
        context.draw(shot.image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

@MainActor
final class MosaicOptionsView: NSView {
    private let row = NSStackView()
    private let styles = NSSegmentedControl(labels: ["像素块", "模糊"], trackingMode: .selectOne, target: nil, action: nil)
    private let areas = NSSegmentedControl(labels: ["框选", "画笔"], trackingMode: .selectOne, target: nil, action: nil)
    private let brush = NSSegmentedControl(labels: ["小", "中", "大"], trackingMode: .selectOne, target: nil, action: nil)
    private let strength = NSSegmentedControl(labels: ["弱", "中", "强"], trackingMode: .selectOne, target: nil, action: nil)
    var onChange: ((MosaicOptions) -> Void)?

    init() {
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.10, green: 0.12, blue: 0.14, alpha: 0.99).cgColor
        layer?.borderColor = NSColor.white.withAlphaComponent(0.20).cgColor
        layer?.borderWidth = 1; layer?.cornerRadius = 8
        row.spacing = 10; row.alignment = .centerY
        addSubview(row)
        for (title, control) in [("样式", styles), ("区域", areas), ("笔刷", brush), ("强度", strength)] {
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 11, weight: .medium)
            label.textColor = .secondaryLabelColor
            control.setAccessibilityLabel(title)
            control.controlSize = .small
            control.segmentStyle = .rounded
            control.target = self; control.action = #selector(changed)
            let group = NSStackView(views: [label, control])
            group.spacing = 4; group.alignment = .centerY
            row.addArrangedSubview(group)
        }
        for (index, value) in ["16 pt", "32 pt", "64 pt"].enumerated() {
            brush.setToolTip(value, forSegment: index)
        }
        bridge(MosaicOptions())
    }
    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize { NSSize(width: ceil(row.fittingSize.width) + 16, height: 33) }
    override func layout() {
        super.layout()
        let size = row.fittingSize
        row.frame = NSRect(x: 8, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    func bridge(_ options: MosaicOptions) {
        styles.selectedSegment = options.pattern.style.rawValue
        areas.selectedSegment = options.area.rawValue
        brush.selectedSegment = options.brush.rawValue
        brush.isEnabled = options.area == .brush
        strength.selectedSegment = options.pattern.strength.rawValue
    }

    @objc private func changed() {
        guard let style = MosaicPattern.Style(rawValue: styles.selectedSegment),
              let area = MosaicOptions.Area(rawValue: areas.selectedSegment),
              let diameter = MosaicOptions.Brush(rawValue: brush.selectedSegment),
              let level = MosaicPattern.Strength(rawValue: strength.selectedSegment) else { return }
        let options = MosaicOptions(pattern: .init(style: style, strength: level), area: area, brush: diameter)
        bridge(options)
        onChange?(options)
    }
}
