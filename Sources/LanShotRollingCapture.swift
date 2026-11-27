import AppKit
import UniformTypeIdentifiers

@MainActor
private final class RollingPanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
}

@MainActor
final class LanShotRollingCapture: NSObject, NSWindowDelegate {
    let onClose: () -> Void
    private let displayID: CGDirectDisplayID
    private let source: CGRect
    private let pixels: CGRect
    private let screen: CGRect
    private let viewport: CGRect
    private let panel: RollingPanel
    private let outline: NSPanel
    private let stitcher = ScrollStitcher()
    private let status = NSTextField(wrappingLabelWithString: "准备取屏，请稍候…")
    private var finishButton: NSButton!
    private var modeButton: NSButton!
    private var autoTarget: AutomaticScrollTarget?
    private var progress: ScrollProgress?
    private var task: Task<Void, Never>?
    private var capture: RollingScreenCapture?
    private var didCapture = false
    private var finishing = false
    private var closed = false
    private var resultData: Data?

    init(displayID: CGDirectDisplayID, source: CGRect, pixels: CGRect, displayFrame: CGRect, onClose: @escaping () -> Void) {
        self.displayID = displayID
        self.source = source
        self.pixels = pixels
        self.onClose = onClose
        screen = NSScreen.screens.first(where: { $0.frame == displayFrame })?.visibleFrame ?? displayFrame
        viewport = CGRect(x: displayFrame.minX + source.minX, y: displayFrame.maxY - source.maxY,
                          width: source.width, height: source.height)
        panel = RollingPanel(contentRect: CGRect(x: 0, y: 0, width: 325, height: 92),
                             styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        let outlineFrame = viewport.insetBy(dx: -2, dy: -2)
        outline = NSPanel(contentRect: outlineFrame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.title = "岚截图 · 滚动截图"
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self
        panel.onEscape = { [weak panel] in panel?.close() }
        setupOutline()
        setupControls()
    }

    var isShowingResult: Bool { resultData != nil }

    func start() {
        outline.orderFrontRegardless()
        panel.orderFrontRegardless()
        task = Task { [weak self] in await self?.collect() }
    }

    private func setupOutline() {
        outline.isOpaque = false
        outline.backgroundColor = .clear
        outline.hasShadow = false
        outline.ignoresMouseEvents = true
        outline.hidesOnDeactivate = false
        outline.level = .floating
        outline.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        let view = NSView(frame: CGRect(origin: .zero, size: outline.frame.size))
        view.wantsLayer = true
        view.layer?.borderWidth = 2
        view.layer?.borderColor = NSColor.systemTeal.cgColor
        outline.contentView = view
        outline.setFrame(viewport.insetBy(dx: -2, dy: -2), display: false)
    }

    private func setupControls() {
        guard let view = panel.contentView else { return }
        status.font = .systemFont(ofSize: 13)
        status.maximumNumberOfLines = 2
        let cancel = NSButton(title: "取消", target: self, action: #selector(close))
        finishButton = NSButton(title: "完成", target: self, action: #selector(finish))
        finishButton.isEnabled = false
        modeButton = NSButton(title: "自动滚动", target: self, action: #selector(switchMode))
        modeButton.isEnabled = false
        let row = NSStackView(views: [modeButton, cancel, finishButton])
        row.spacing = 8
        for child in [status, row] { child.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(child) }
        NSLayoutConstraint.activate([
            status.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            status.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            status.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            row.trailingAnchor.constraint(equalTo: status.trailingAnchor),
            row.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),
        ])
        let w = panel.frame.width, h = panel.frame.height, gap: CGFloat = 9
        let available = screen.insetBy(dx: gap, dy: gap)
        let x = min(max(viewport.maxX - w, available.minX), available.maxX - w)
        let y = min(max(viewport.maxY - h, available.minY), available.maxY - h)
        let candidates = [CGPoint(x: x, y: viewport.minY - gap - h), CGPoint(x: viewport.maxX + gap, y: y),
                          CGPoint(x: viewport.minX - gap - w, y: y), CGPoint(x: x, y: viewport.maxY + gap)]
        let point = candidates.first { available.contains(CGRect(origin: $0, size: panel.frame.size)) }
            ?? CGPoint(x: available.maxX - w, y: available.maxY - h)
        panel.setFrameOrigin(point)
    }

    private func startAutomatic() {
        guard AutomaticScrollTarget.hasPermission else {
            useManual("未开启辅助功能。可在框内手动滚动。")
            return
        }
        guard let target = AutomaticScrollTarget(displayID: displayID, selection: source, appKitSelection: viewport, avoiding: panel.frame) else {
            useManual("没有找到可滚动的目标窗口，请手动滚动。")
            return
        }
        autoTarget = target
        progress = ScrollProgress(now: ProcessInfo.processInfo.systemUptime)
        modeButton.title = "改为手动"
        status.stringValue = "正在自动向下滚动…"
    }

    private func useManual(_ message: String) {
        autoTarget = nil
        progress = nil
        modeButton.title = "自动滚动"
        status.stringValue = message
    }

    @objc private func switchMode() {
        if progress != nil { useManual("已暂停自动滚动，可在框内手动向下滚动。") }
        else { startAutomatic() }
    }

    private func collect() async {
        do {
            let capture = try await ScreenGrabber.rollingCapture(displayID: displayID, rectangle: source, pixels: pixels)
            self.capture = capture
            var consecutiveErrors = 0
            while !Task.isCancelled {
                let start = ProcessInfo.processInfo.systemUptime
                do {
                    let frame = try await capture.frame()
                    guard !Task.isCancelled else { break }
                    let update = await stitcher.add(frame)
                    guard !Task.isCancelled else { break }
                    consecutiveErrors = 0
                    switch update {
                    case .started:
                        didCapture = true
                        finishButton.isEnabled = true
                        modeButton.isEnabled = true
                        startAutomatic()
                    case let .appended(height):
                        status.stringValue = progress != nil ? "自动滚动中 · 已拼接 \(height) 像素高。" : "已拼接 \(height) 像素高。可继续向下滚动。"
                    case .unchanged:
                        break
                    case .backward:
                        if progress == nil { status.stringValue = "请往下滚动；向上回滚不会重复拼接。" }
                    case .noOverlap:
                        if progress == nil { status.stringValue = "没找到重叠。向上回到上一段，再慢慢往下滚。" }
                    case .limit:
                        self.capture = nil
                        if didCapture { finish() }
                        else { status.stringValue = "选区过大，请取消后缩小选区。" }
                        return
                    }
                    if let decision = progress?.observe(update, now: ProcessInfo.processInfo.systemUptime) {
                        switch decision {
                        case .wait: break
                        case .scroll:
                            if autoTarget?.sendDown(avoiding: panel.frame) != true {
                                useManual("目标窗口已改变，自动滚动已暂停。可手动继续。")
                            }
                        case .finish:
                            self.capture = nil
                            finish()
                            return
                        case .manual:
                            useManual("拼接跟不上，自动滚动已暂停。可往回滚再手动继续。")
                        }
                    }
                } catch {
                    guard !Task.isCancelled else { break }
                    consecutiveErrors += 1
                    if consecutiveErrors >= 3 { throw error }
                }
                let spent = ProcessInfo.processInfo.systemUptime - start
                try await Task.sleep(for: .seconds(max(0.015, 0.09 - spent)))
            }
        } catch {
            guard !Task.isCancelled else { return }
            capture = nil
            progress = nil
            modeButton.isEnabled = false
            status.stringValue = didCapture ? "取屏中断，点「完成」保留已截内容。" : "无法取屏：\(error.localizedDescription)"
            outline.orderOut(nil)
        }
    }

    @objc private func finish() {
        guard didCapture, !finishing else { return }
        finishing = true
        finishButton.isEnabled = false
        modeButton.isEnabled = false
        progress = nil
        autoTarget = nil
        status.stringValue = "正在生成长图…"
        let collection = task
        collection?.cancel()
        outline.orderOut(nil)
        let capture = self.capture
        self.capture = nil
        task = Task { [weak self, stitcher] in
            await collection?.value
            guard !Task.isCancelled else { return }
            // Pick up the last settled frame, even if the user clicked just between samples.
            if let capture, let last = try? await capture.frame(), !Task.isCancelled {
                _ = await stitcher.add(last)
            }
            guard !Task.isCancelled else { return }
            guard let image = await stitcher.image() else {
                if !Task.isCancelled { self?.status.stringValue = "长图生成失败。" }
                return
            }
            let data = await Task.detached(priority: .userInitiated) { png(image) }.value
            guard let self, !Task.isCancelled else { return }
            guard let data else { self.status.stringValue = "长图 PNG 生成失败。"; return }
            self.resultData = data
            self.showResult(image)
        }
    }

    private func showResult(_ image: CGImage) {
        let w = min(560, screen.width - 36), h = min(660, screen.height - 64)
        let frame = CGRect(x: screen.midX - w / 2, y: screen.midY - h / 2, width: w, height: h)
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        let dimensions = NSTextField(labelWithString: "\(image.width) × \(image.height) 像素")
        dimensions.textColor = .secondaryLabelColor
        let preview = NSScrollView()
        preview.borderType = .bezelBorder
        preview.hasVerticalScroller = true
        preview.autohidesScrollers = true
        let scale = min(1, (w - 52) / CGFloat(image.width))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        let imageView = NSImageView(frame: CGRect(origin: .zero, size: size))
        imageView.image = NSImage(cgImage: image, size: size)
        preview.documentView = imageView
        let copy = NSButton(title: "复制长图", target: self, action: #selector(copyResult(_:)))
        copy.keyEquivalent = "\r"
        let save = NSButton(title: "另存 PNG…", target: self, action: #selector(saveResult))
        let row = NSStackView(views: [save, copy]); row.spacing = 8
        for child in [dimensions, preview, row] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        NSLayoutConstraint.activate([
            dimensions.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            dimensions.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            preview.topAnchor.constraint(equalTo: dimensions.bottomAnchor, constant: 8),
            preview.leadingAnchor.constraint(equalTo: dimensions.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            preview.bottomAnchor.constraint(equalTo: row.topAnchor, constant: -10),
            row.trailingAnchor.constraint(equalTo: preview.trailingAnchor),
            row.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
        ])
        panel.title = "岚截图 · 长图预览"
        panel.contentView = view
        panel.setFrame(panel.frameRect(forContentRect: frame), display: true)
        view.layoutSubtreeIfNeeded()
        preview.contentView.scroll(to: CGPoint(x: 0, y: max(0, size.height - preview.contentView.bounds.height)))
        preview.reflectScrolledClipView(preview.contentView)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func copyResult(_ sender: NSButton) {
        guard let resultData else { return }
        let item = NSPasteboardItem()
        item.setData(resultData, forType: .png)
        let board = NSPasteboard.general
        board.clearContents()
        sender.title = board.writeObjects([item]) ? "已复制" : "复制失败"
    }

    @objc private func saveResult() {
        guard let resultData else { return }
        let save = NSSavePanel()
        save.allowedContentTypes = [.png]
        save.nameFieldStringValue = "滚动截图.png"
        save.beginSheetModal(for: panel) { [weak self] response in
            guard response == .OK, let url = save.url else { return }
            do { try resultData.write(to: url, options: .atomic) }
            catch {
                let alert = NSAlert(error: error)
                if let self { alert.beginSheetModal(for: self.panel) }
            }
        }
    }

    @objc func close() { panel.close() }

    func windowWillClose(_ notification: Notification) {
        guard !closed else { return }
        closed = true
        task?.cancel()
        outline.orderOut(nil)
        onClose()
    }
}
