import AppKit

final class ToolbarHintButton: NSButton {
    var hint = "" { didSet { setAccessibilityLabel(hint) } }
    var onHover: ((ToolbarHintButton, Bool) -> Void)?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { onHover?(self, true) }
    override func mouseExited(with event: NSEvent) { onHover?(self, false) }
}

final class ToolbarHintView: NSView {
    static let height: CGFloat = 23
    static let gap: CGFloat = 5
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 0.98).cgColor
        layer?.cornerRadius = 5
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        setAccessibilityElement(false)
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ text: String, button: CGRect, below bar: CGRect, avoiding accessory: CGRect?, within bounds: CGRect) {
        label.stringValue = text
        let gap = Self.gap, height = Self.height
        let w = min(max(1, bounds.width - 12), ceil(label.fittingSize.width) + 16)
        let x = max(bounds.minX + 6, min(bounds.maxX - w - 6, button.midX - w / 2))
        var box = CGRect(x: x, y: bar.maxY + gap, width: w, height: height)
        if let accessory, box.intersects(accessory) { box.origin.y = accessory.maxY + gap }
        frame = box.integral
        label.frame = CGRect(x: 8, y: (height - label.fittingSize.height) / 2, width: max(1, w - 16), height: label.fittingSize.height)
        isHidden = false
    }
}
