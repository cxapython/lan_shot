import AppKit

@MainActor
protocol CanvasActions: AnyObject {
    func selected(_ canvas: CaptureCanvas)
    func reset(_ canvas: CaptureCanvas)
    func finish(_ canvas: CaptureCanvas, as action: OutputAction)
}

enum OutputAction: Int { case copy, save, pin, recognizeAndCopy, recognizeAndSelect, translate, scroll, cancel }

final class CaptureWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class CaptureCanvas: NSView, NSTextFieldDelegate {
    private enum Drag {
        case new(CGPoint, CGRect?)
        case move(CGPoint, CGRect)
        case moveText(CGPoint, index: Int, bounds: CGRect, delta: CGPoint)
        case resize(CGPoint, CGRect, ResizeEdges)
        case annotation(Mark)
    }

    private enum Edit {
        case add(Mark)
        case moveText(index: Int, delta: CGPoint)

        func translated(dx: CGFloat, dy: CGFloat) -> Self {
            if case let .add(mark) = self { return .add(mark.translated(dx: dx, dy: dy)) }
            return self
        }
    }

    weak var actions: CanvasActions?
    let display: DisplayShot
    var blocked = false { didSet { if blocked { hoveredButton = nil }; updateToolbarHint(); needsDisplay = true } }
    private(set) var selection: CGRect?
    private(set) var marks = [Mark]()
    private var undoStack = [Edit]()
    private var redoStack = [Edit]()
    private var draft: CGRect?
    private var hover: CGPoint?
    private var drag: Drag?
    private lazy var mosaicTextures = MosaicTextures(shot: display.shot)
    private var mosaicOptions = MosaicOptions()
    private let mosaicPanel = MosaicOptionsView()
    private var textField: NSTextField?
    private var textStart: CGPoint?
    private var tool: Tool = .select
    private var colorIndex = 0
    private var strokeWidth: CGFloat = 3
    private let colors: [NSColor] = [
        NSColor(srgbRed: 1, green: 0.26, blue: 0.26, alpha: 1),
        NSColor(srgbRed: 1, green: 0.81, blue: 0.23, alpha: 1),
        NSColor(srgbRed: 0.22, green: 0.84, blue: 0.58, alpha: 1),
        NSColor(srgbRed: 0.34, green: 0.68, blue: 1, alpha: 1), .white,
    ]
    private let bar = NSView()
    private let strip = NSStackView()
    private let toolbarHint = ToolbarHintView()
    private weak var hoveredButton: ToolbarHintButton?
    private var tools = [Tool: NSButton]()
    private var colorButtons = [NSButton]()
    private var widthButton: ToolbarHintButton!
    private var undoButton: NSButton!
    private var redoButton: NSButton!
    private var scrollButton: NSButton!
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(display: DisplayShot) {
        self.display = display
        super.init(frame: display.shot.canvas)
        setupToolbar()
        mosaicPanel.isHidden = true
        addSubview(mosaicPanel, positioned: .above, relativeTo: bar)
        addSubview(toolbarHint, positioned: .above, relativeTo: mosaicPanel)
        mosaicPanel.onChange = { [weak self] options in
            guard let self else { return }
            self.mosaicOptions = options
            self.window?.makeFirstResponder(self)
            self.refreshCursor()
            self.needsDisplay = true
        }
        let mouse = NSEvent.mouseLocation
        if display.frame.contains(mouse) {
            hover = .init(x: mouse.x - display.frame.minX, y: display.frame.maxY - mouse.y)
        }
    }
    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInActiveApp, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .cursorUpdate], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func layout() {
        super.layout()
        guard let r = selection else { return }
        let size = strip.fittingSize
        let width = size.width + 12, height = max(38, size.height + 8)
        let x = max(6, min(bounds.width - width - 6, r.maxX - width))
        let panelSize = mosaicPanel.isHidden ? .zero : mosaicPanel.intrinsicContentSize
        let panelSpace = mosaicPanel.isHidden ? 0 : panelSize.height + 5
        let hintSpace = ToolbarHintView.height + ToolbarHintView.gap
        let y: CGFloat
        var panelBelow = true
        if r.maxY + 8 + height + panelSpace + hintSpace <= bounds.maxY - 4 { y = r.maxY + 8 }
        else if r.minY - 8 - height - hintSpace - panelSpace >= 4 {
            y = r.minY - 8 - height - hintSpace; panelBelow = false
        } else {
            y = min(bounds.maxY - height - panelSpace - hintSpace - 4, max(4, r.maxY - height - hintSpace - 10))
        }
        bar.frame = CGRect(x: x, y: y, width: width, height: height)
        strip.frame = CGRect(x: 6, y: (height - size.height) / 2, width: size.width, height: size.height)
        if !mosaicPanel.isHidden {
            let panelX = max(6, min(bounds.width - panelSize.width - 6, x))
            mosaicPanel.frame = CGRect(x: panelX, y: panelBelow ? y + height + 5 : y - panelSpace,
                                       width: panelSize.width, height: panelSize.height)
        }
        updateToolbarHint()
    }

    private func updateToolbarHint() {
        guard !blocked, !bar.isHidden, let hoveredButton else { toolbarHint.isHidden = true; return }
        let button = convert(hoveredButton.bounds, from: hoveredButton)
        toolbarHint.show(hoveredButton.hint, button: button, below: bar.frame,
                         avoiding: mosaicPanel.isHidden ? nil : mosaicPanel.frame, within: bounds)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        let shot = display.shot
        drawUpright(shot.image, in: bounds, on: cg)
        let selected = blocked ? nil : (draft ?? selection ?? hover.flatMap(windowUnder))
        let mask = CGMutablePath()
        mask.addRect(bounds)
        if let selected { mask.addRect(selected) }
        cg.setFillColor(NSColor.black.withAlphaComponent(0.42).cgColor)
        cg.addPath(mask); cg.drawPath(using: .eoFill)
        if let selected {
            cg.saveGState()
            cg.clip(to: selected)
            let visibleMarks: [Mark]
            if case let .move(_, initial) = drag {
                visibleMarks = translated(marks, dx: selected.minX - initial.minX, dy: selected.minY - initial.minY)
            } else { visibleMarks = marks }
            for (index, mark) in visibleMarks.enumerated() {
                if case let .moveText(_, moving, _, delta) = drag, index == moving {
                    mark.translated(dx: delta.x, dy: delta.y).paint(cg, textures: mosaicTextures, canvas: shot.size)
                } else {
                    mark.paint(cg, textures: mosaicTextures, canvas: shot.size)
                }
            }
            if case let .annotation(mark) = drag {
                mark.paint(cg, textures: mosaicTextures, canvas: shot.size)
                if mark.tool == .mosaic && mark.mosaicOptions.area == .rectangle {
                    let area = CGRect(corner: mark.start, to: mark.end)
                    if !area.isEmpty {
                        cg.setStrokeColor(accent.cgColor); cg.setLineWidth(1)
                        cg.setLineDash(phase: 0, lengths: [3, 3]); cg.stroke(area)
                    }
                }
            } else if let ring = brushRing(at: hover) {
                cg.setStrokeColor(NSColor.black.withAlphaComponent(0.8).cgColor); cg.setLineWidth(2.5); cg.strokeEllipse(in: ring)
                cg.setStrokeColor(NSColor.white.cgColor); cg.setLineWidth(1); cg.strokeEllipse(in: ring)
            }
            cg.restoreGState()
            cg.setStrokeColor(accent.cgColor)
            cg.setLineWidth(1.2)
            if selection == nil && draft == nil { cg.setLineDash(phase: 0, lengths: [5, 3]) }
            cg.stroke(selected.insetBy(dx: 0.6, dy: 0.6))
            cg.setLineDash(phase: 0, lengths: [])
            if selection != nil && tool == .select {
                cg.setFillColor(accent.cgColor)
                for x in [selected.minX, selected.midX, selected.maxX] {
                    for y in [selected.minY, selected.midY, selected.maxY] where x != selected.midX || y != selected.midY {
                        cg.fill(CGRect(x: x - 2.5, y: y - 2.5, width: 5, height: 5))
                    }
                }
            }
            let px = shot.pixels(selected)
            let tag = "\(Int(px.width)) × \(Int(px.height)) px"
            pill(tag, at: CGPoint(x: selected.minX + 2, y: selected.minY > 27 ? selected.minY - 25 : selected.minY + 7), mono: true)
        } else if !blocked, let p = hover, selection == nil {
            cg.setStrokeColor(NSColor.white.withAlphaComponent(0.55).cgColor)
            cg.setLineWidth(1)
            cg.move(to: .init(x: 0, y: p.y)); cg.addLine(to: .init(x: bounds.maxX, y: p.y))
            cg.move(to: .init(x: p.x, y: 0)); cg.addLine(to: .init(x: p.x, y: bounds.maxY)); cg.strokePath()
            pill("拖拽框选 · 点击窗口 · F 全屏 · Esc 取消", at: CGPoint(x: p.x + 13, y: p.y + 15))
        }
    }

    private func pill(_ title: String, at p: CGPoint, mono: Bool = false) {
        let label = NSAttributedString(string: title, attributes: [
            .font: mono ? NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium) : NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.95)
        ])
        let size = label.size()
        let width = ceil(size.width) + 14, height = ceil(size.height) + 7
        let r = CGRect(x: max(4, min(bounds.width - width - 4, p.x)),
                       y: max(4, min(bounds.height - height - 4, p.y)), width: width, height: height)
        NSColor(srgbRed: 0.08, green: 0.11, blue: 0.12, alpha: 0.96).setFill()
        NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
        label.draw(at: .init(x: r.minX + 7, y: r.minY + 3))
    }

    private func windowUnder(_ p: CGPoint) -> CGRect? { display.windows.first(where: { $0.contains(p) }) }
    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil).clamped(to: bounds) }

    private func overControls(_ p: CGPoint) -> Bool {
        (!bar.isHidden && bar.frame.contains(p)) || (!mosaicPanel.isHidden && mosaicPanel.frame.contains(p))
    }

    private func brushRing(at point: CGPoint?) -> CGRect? {
        guard tool == .mosaic, mosaicOptions.area == .brush, let point,
              selection?.contains(point) == true, !overControls(point) else { return nil }
        let diameter = mosaicOptions.brush.diameter
        return CGRect(x: point.x - diameter / 2, y: point.y - diameter / 2, width: diameter, height: diameter)
    }

    private func invalidateRing(at point: CGPoint?) {
        if let frame = brushRing(at: point) { setNeedsDisplay(frame.insetBy(dx: -4, dy: -4)) }
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        guard !blocked else { NSCursor.arrow.set(); return }
        invalidateRing(at: hover)
        hover = point(event)
        invalidateRing(at: hover)
        if selection == nil, !((window?.isKeyWindow) ?? true) {
            window?.makeKey(); window?.makeFirstResponder(self)
        }
        selectionCursor(at: hover!).set()
        if selection == nil { needsDisplay = true }
    }
    override func mouseExited(with event: NSEvent) {
        invalidateRing(at: hover)
        hover = nil
        hoveredButton = nil
        updateToolbarHint()
        NSCursor.arrow.set()
        if selection == nil && drag == nil { needsDisplay = true }
    }

    override func cursorUpdate(with event: NSEvent) { selectionCursor(at: point(event)).set() }

    func selectionCursor(at p: CGPoint) -> NSCursor {
        if blocked { return .arrow }
        if case .move = drag { return .closedHand }
        if case .moveText = drag { return .closedHand }
        if case let .resize(_, _, edges) = drag { return resizeCursor(edges) }
        if case let .annotation(mark) = drag { return LanShotToolCursors.annotation(mark.tool) }
        if overControls(p) { return .arrow }
        if let textField, textField.frame.contains(p) { return .iBeam }
        guard let r = selection else { return .crosshair }
        if tool != .select { return r.contains(p) ? LanShotToolCursors.annotation(tool) : .arrow }
        if textIndex(at: p, in: r) != nil { return .openHand }
        let edges = ResizeEdges.hit(at: p, in: r)
        if !edges.isEmpty { return resizeCursor(edges) }
        return r.contains(p) ? .openHand : .crosshair
    }

    private func textIndex(at point: CGPoint, in selection: CGRect) -> Int? {
        guard selection.contains(point) else { return nil }
        return marks.indices.reversed().first { index in
            marks[index].textBounds?.insetBy(dx: -3, dy: -3).contains(point) == true
        }
    }

    private func resizeCursor(_ edges: ResizeEdges) -> NSCursor {
        if edges == [.left, .top] || edges == [.right, .bottom] { return LanShotToolCursors.diagonalNWSE }
        if edges == [.right, .top] || edges == [.left, .bottom] { return LanShotToolCursors.diagonalNESW }
        if edges == .left || edges == .right { return .resizeLeftRight }
        return .resizeUpDown
    }

    private func refreshCursor() {
        guard let window, window.isVisible, window.frame.contains(NSEvent.mouseLocation) else { return }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        selectionCursor(at: p).set()
    }

    override func mouseDown(with event: NSEvent) {
        guard !blocked else { return }
        commitText()
        window?.makeKey(); window?.makeFirstResponder(self)
        let p = point(event)
        hover = p
        if let r = selection {
            if tool == .select {
                if let index = textIndex(at: p, in: r), let box = marks[index].textBounds {
                    drag = .moveText(p, index: index, bounds: box, delta: .zero)
                    NSCursor.closedHand.set()
                    return
                }
                let edges = ResizeEdges.hit(at: p, in: r)
                if !edges.isEmpty { drag = .resize(p, r, edges); return }
                if r.contains(p) { drag = .move(p, r); NSCursor.closedHand.set(); return }
            } else if r.contains(p) {
                if tool == .text { openText(at: p); return }
                drag = .annotation(Mark(tool: tool, start: p, end: p, color: colors[colorIndex], width: strokeWidth,
                                        points: [p], mosaicOptions: mosaicOptions))
                needsDisplay = true
                return
            } else { return }
            // A new drag outside the existing box replaces it; a stray click does not.
            drag = .new(p, nil)
        } else { drag = .new(p, windowUnder(p)) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !blocked, let drag else { return }
        let p = point(event)
        switch drag {
        case let .new(start, _):
            guard draft != nil || hypot(start.x - p.x, start.y - p.y) >= 4 else { return }
            if selection != nil { clearSelection(notify: false) }
            draft = CGRect(corner: start, to: p)
        case let .move(start, initial):
            let x = min(max(initial.minX + p.x - start.x, bounds.minX), bounds.maxX - initial.width)
            let y = min(max(initial.minY + p.y - start.y, bounds.minY), bounds.maxY - initial.height)
            selection = CGRect(x: x, y: y, width: initial.width, height: initial.height)
            // Translate the annotations only when the move commits; draw the translated preview now.
            needsLayout = true
        case let .moveText(start, index, box, _):
            guard let r = selection else { return }
            // Clamp where the text fits; allow clipped text to move back toward the crop.
            func limit(_ d: CGFloat, _ near: CGFloat, _ far: CGFloat) -> CGFloat {
                let lower = min(0, near, far), upper = max(0, near, far)
                return min(upper, max(lower, d))
            }
            let dx = limit(p.x - start.x, r.minX - box.minX, r.maxX - box.maxX)
            let dy = limit(p.y - start.y, r.minY - box.minY, r.maxY - box.maxY)
            self.drag = .moveText(start, index: index, bounds: box, delta: CGPoint(x: dx, y: dy))
        case let .resize(start, initial, edges):
            selection = edges.resized(initial, by: .init(x: p.x - start.x, y: p.y - start.y), within: bounds)
            needsLayout = true
        case var .annotation(mark):
            guard let selection else { return }
            mark.end = p.clamped(to: selection)
            if (mark.tool == .pen || (mark.tool == .mosaic && mark.mosaicOptions.area == .brush)),
               mark.points.last != mark.end { mark.points.append(mark.end) }
            self.drag = .annotation(mark)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard !blocked else { return }
        mouseDragged(with: event)
        hover = point(event)
        guard let drag else { return }
        self.drag = nil
        switch drag {
        case let .new(_, snapped):
            if let r = draft, r.width >= 5 && r.height >= 5 { select(r) }
            else if draft == nil, let snapped { select(snapped) }
            else if selection == nil { actions?.reset(self) }
            draft = nil
        case let .annotation(mark):
            if mark.tool == .mosaic {
                let area = CGRect(corner: mark.start, to: mark.end)
                if mark.mosaicOptions.area == .brush || (area.width >= 2 && area.height >= 2) { append(mark) }
            } else if mark.tool == .pen || hypot(mark.start.x - mark.end.x, mark.start.y - mark.end.y) > 2 { append(mark) }
        case let .move(_, initial):
            if let r = selection { translateAnnotations(dx: r.minX - initial.minX, dy: r.minY - initial.minY) }
        case let .moveText(_, index, _, delta):
            if delta != .zero { apply(.moveText(index: index, delta: delta)) }
        case .resize: refreshToolbar()
        }
        selectionCursor(at: point(event)).set()
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        if textField != nil { closeText() }
        else if selection != nil { clearSelection(notify: true) }
        else { actions?.finish(self, as: .cancel) }
    }
    override var mouseDownCanMoveWindow: Bool { false }

    func select(_ r: CGRect) {
        selection = r.intersection(bounds)
        bar.isHidden = false
        refreshToolbar()
        needsLayout = true
        layoutSubtreeIfNeeded()
        actions?.selected(self)
        refreshCursor()
        needsDisplay = true
    }

    private func clearSelection(notify: Bool) {
        selection = nil
        marks.removeAll(); undoStack.removeAll(); redoStack.removeAll()
        tool = .select; bar.isHidden = true; mosaicPanel.isHidden = true
        hoveredButton = nil; updateToolbarHint()
        if notify { drag = nil; draft = nil; actions?.reset(self); refreshCursor() }
        needsDisplay = true
    }

    private func translated(_ marks: [Mark], dx: CGFloat, dy: CGFloat) -> [Mark] {
        marks.map { $0.translated(dx: dx, dy: dy) }
    }
    private func translateAnnotations(dx: CGFloat, dy: CGFloat) {
        marks = translated(marks, dx: dx, dy: dy)
        undoStack = undoStack.map { $0.translated(dx: dx, dy: dy) }
        redoStack = redoStack.map { $0.translated(dx: dx, dy: dy) }
    }

    func export() -> CGImage? {
        commitText()
        guard let selection else { return nil }
        return display.shot.rendered(selection, marks: marks, textures: mosaicTextures)
    }

    @objc func copy(_ sender: Any?) { actions?.finish(self, as: .copy) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard textField == nil, flags.contains(.command), let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        switch key {
        case "z": flags.contains(.shift) ? redo() : undo()
        case "s": actions?.finish(self, as: .save)
        case "c": actions?.finish(self, as: .copy)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { actions?.finish(self, as: .cancel); return }
        if event.keyCode == 36 || event.keyCode == 76 { actions?.finish(self, as: .copy); return }
        if event.charactersIgnoringModifiers?.lowercased() == "f" {
            select(bounds); return
        }
        if let key = event.charactersIgnoringModifiers, let n = Int(key), (1...7).contains(n), selection != nil {
            choose(Tool.allCases[n - 1]); return
        }
        super.keyDown(with: event)
    }

    private func append(_ mark: Mark) { apply(.add(mark)) }

    private func apply(_ edit: Edit) {
        perform(edit, forward: true)
        undoStack.append(edit); redoStack.removeAll()
        refreshToolbar(); needsDisplay = true
    }

    private func perform(_ edit: Edit, forward: Bool) {
        switch edit {
        case let .add(mark):
            if forward { marks.append(mark) } else { _ = marks.popLast() }
        case let .moveText(index, delta):
            let direction: CGFloat = forward ? 1 : -1
            marks[index] = marks[index].translated(dx: delta.x * direction, dy: delta.y * direction)
        }
    }

    @objc private func undo() {
        guard drag == nil, let edit = undoStack.popLast() else { return }
        perform(edit, forward: false); redoStack.append(edit)
        refreshToolbar(); refreshCursor(); needsDisplay = true
    }
    @objc private func redo() {
        guard drag == nil, let edit = redoStack.popLast() else { return }
        perform(edit, forward: true); undoStack.append(edit)
        refreshToolbar(); refreshCursor(); needsDisplay = true
    }

    private func openText(at p: CGPoint) {
        guard let r = selection else { return }
        let width = min(230, max(90, r.width - 8))
        let size = max(14, strokeWidth * 5 + 2)
        let box = NSTextField(frame: CGRect(x: max(4, min(bounds.maxX - width - 4, p.x)),
                                            y: min(bounds.maxY - size - 12, p.y), width: width, height: size + 10))
        box.placeholderString = "输入文字，按回车"
        box.font = .systemFont(ofSize: size, weight: .semibold)
        box.textColor = colors[colorIndex]
        box.backgroundColor = NSColor(srgbRed: 0.10, green: 0.12, blue: 0.13, alpha: 1)
        box.drawsBackground = true
        box.isBezeled = true
        box.cell?.isScrollable = true
        box.delegate = self
        textStart = p; textField = box
        addSubview(box, positioned: .above, relativeTo: bar)
        window?.makeFirstResponder(box)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) { commitText(); return true }
        if selector == #selector(NSResponder.cancelOperation(_:)) { closeText(); return true }
        return false
    }
    private func commitText() {
        guard let box = textField, let start = textStart else { return }
        let value = box.currentEditor()?.string ?? box.stringValue
        let line = value.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        closeText()
        if !line.isEmpty {
            append(Mark(tool: .text, start: start, end: start, color: colors[colorIndex], width: strokeWidth, text: line))
        }
    }
    private func closeText() {
        let box = textField
        textField = nil; textStart = nil
        window?.makeFirstResponder(self)
        box?.removeFromSuperview()
    }

    private func setupToolbar() {
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor(srgbRed: 0.10, green: 0.12, blue: 0.14, alpha: 0.98).cgColor
        bar.layer?.cornerRadius = 9
        bar.layer?.borderColor = NSColor.white.withAlphaComponent(0.19).cgColor
        bar.layer?.borderWidth = 1
        bar.layer?.shadowColor = NSColor.black.cgColor
        bar.layer?.shadowOpacity = 0.42
        bar.layer?.shadowRadius = 8
        bar.layer?.shadowOffset = CGSize(width: 0, height: -4)
        bar.isHidden = true
        strip.orientation = .horizontal; strip.alignment = .centerY; strip.spacing = 2
        addSubview(bar); bar.addSubview(strip)
        for (i, item) in Tool.allCases.enumerated() {
            let button = icon(item.icon, label: "\(item.label)（\(i + 1)）", action: #selector(toolClicked(_:)))
            button.tag = i; tools[item] = button
        }
        separator()
        for (i, color) in colors.enumerated() {
            let name = ["红色", "黄色", "绿色", "蓝色", "白色"][i]
            let button = icon("circle.fill", label: name, action: #selector(colorClicked(_:)), width: 20, size: 11)
            button.tag = i; button.contentTintColor = color; colorButtons.append(button)
        }
        widthButton = icon("lineweight", label: "切换线宽 / 字号", action: #selector(cycleWidth), width: 24)
        separator()
        undoButton = icon("arrow.uturn.backward", label: "撤销（⌘Z）", action: #selector(undo))
        redoButton = icon("arrow.uturn.forward", label: "重做（⇧⌘Z）", action: #selector(redo))
        separator()
        _ = outputButton("text.viewfinder", label: "提取文本并复制", output: .recognizeAndCopy)
        _ = outputButton("text.alignleft", label: "提取文本并选取", output: .recognizeAndSelect)
        let translate = outputButton("character.bubble", label: "翻译（macOS 15 或以上）", output: .translate)
        if #unavailable(macOS 15.0) { translate.isEnabled = false }
        scrollButton = outputButton("arrow.up.and.down", label: "滚动截图（自动滚动，Esc 停止并预览）", output: .scroll)
        _ = outputButton("pin", label: "贴到桌面", output: .pin)
        _ = outputButton("square.and.arrow.down", label: "另存 PNG（⌘S）", output: .save)
        _ = outputButton("xmark", label: "取消（Esc）", output: .cancel)
        let copy = outputButton("checkmark", label: "复制到剪贴板（回车 / ⌘C）", output: .copy)
        copy.contentTintColor = accent
        copy.layer?.backgroundColor = accent.withAlphaComponent(0.14).cgColor
    }

    private func outputButton(_ name: String, label: String, output: OutputAction) -> NSButton {
        icon(name, label: label, action: #selector(outputClicked(_:)), tag: output.rawValue)
    }

    private func icon(_ name: String, label: String, action: Selector, tag: Int = 0, width: CGFloat = 27, size: CGFloat = 14) -> ToolbarHintButton {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: label) ?? NSImage()
        let b = ToolbarHintButton(frame: .zero)
        b.image = image; b.target = self; b.action = action
        b.symbolConfiguration = .init(pointSize: size, weight: .medium)
        b.isBordered = false; b.imagePosition = .imageOnly
        b.contentTintColor = NSColor.white.withAlphaComponent(0.9)
        b.hint = label; b.tag = tag
        b.onHover = { [weak self] button, entered in
            guard let self else { return }
            if entered { self.hoveredButton = button }
            else if self.hoveredButton === button { self.hoveredButton = nil }
            self.updateToolbarHint()
        }
        b.wantsLayer = true; b.layer?.cornerRadius = 5
        strip.addArrangedSubview(b)
        b.widthAnchor.constraint(equalToConstant: width).isActive = true
        b.heightAnchor.constraint(equalToConstant: 27).isActive = true
        return b
    }
    private func separator() {
        let view = NSView()
        view.wantsLayer = true; view.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.16).cgColor
        strip.addArrangedSubview(view)
        strip.setCustomSpacing(4, after: view)
        view.widthAnchor.constraint(equalToConstant: 1).isActive = true
        view.heightAnchor.constraint(equalToConstant: 16).isActive = true
    }
    private func refreshToolbar() {
        let showMosaicPanel = tool == .mosaic && selection != nil
        if mosaicPanel.isHidden == showMosaicPanel {
            mosaicPanel.isHidden = !showMosaicPanel
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
        for (item, button) in tools {
            button.contentTintColor = item == tool ? accent : NSColor.white.withAlphaComponent(0.9)
            button.layer?.backgroundColor = item == tool ? accent.withAlphaComponent(0.14).cgColor : nil
        }
        for (i, button) in colorButtons.enumerated() {
            button.layer?.backgroundColor = i == colorIndex ? NSColor.white.withAlphaComponent(0.16).cgColor : nil
        }
        widthButton.hint = "切换线宽 / 字号（当前 \(Int(strokeWidth)) pt）"
        undoButton.isEnabled = !undoStack.isEmpty; redoButton.isEnabled = !redoStack.isEmpty
        scrollButton.isEnabled = (selection?.width ?? .zero) >= 80 && (selection?.height ?? .zero) >= 96
        updateToolbarHint()
    }
    private func choose(_ item: Tool) {
        commitText()
        tool = item
        window?.makeFirstResponder(self); refreshToolbar(); refreshCursor(); needsDisplay = true
    }
    @objc private func toolClicked(_ sender: NSButton) { choose(Tool.allCases[sender.tag]) }
    @objc private func colorClicked(_ sender: NSButton) {
        commitText(); colorIndex = sender.tag; refreshToolbar(); window?.makeFirstResponder(self)
    }
    @objc private func cycleWidth() {
        commitText(); strokeWidth = strokeWidth == 2 ? 3 : (strokeWidth == 3 ? 5 : (strokeWidth == 5 ? 8 : 2))
        refreshToolbar(); window?.makeFirstResponder(self)
    }
    @objc private func outputClicked(_ sender: NSButton) {
        guard let output = OutputAction(rawValue: sender.tag) else { return }
        actions?.finish(self, as: output)
    }
}
