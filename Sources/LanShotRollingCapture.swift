import AppKit
import Carbon.HIToolbox
import UniformTypeIdentifiers

@MainActor
private final class RollingPanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
}

@MainActor
final class LanShotRollingCapture: NSObject, NSWindowDelegate {
    private enum Completion {
        case finished, interrupted(String), missingPermission(CapturePermission)

        var note: String? {
            switch self {
            case .finished: return nil
            case let .interrupted(message): return message
            case let .missingPermission(permission): return "需要\(permission.name)权限，已保留截取的内容。"
            }
        }
    }

    let onClose: () -> Void
    private let displayID: CGDirectDisplayID
    private let source: CGRect
    private let pixels: CGRect
    private let screen: CGRect
    private let viewport: CGRect
    private let panel: RollingPanel
    private let outline: NSPanel
    private let initial: CGImage
    private let stitcher = ScrollStitcher()
    private var progress = ScrollProgress(now: ProcessInfo.processInfo.systemUptime)
    private var escapeHotKey: HotKey?
    private var task: Task<Void, Never>?
    private var closed = false
    private var resultData: Data?

    init(displayID: CGDirectDisplayID, source: CGRect, pixels: CGRect, displayFrame: CGRect,
         initial: CGImage, onClose: @escaping () -> Void) {
        self.displayID = displayID
        self.source = source
        self.pixels = pixels
        self.initial = initial
        self.onClose = onClose
        screen = NSScreen.screens.first(where: { $0.frame == displayFrame })?.visibleFrame ?? displayFrame
        viewport = CGRect(x: displayFrame.minX + source.minX, y: displayFrame.maxY - source.maxY,
                          width: source.width, height: source.height)
        panel = RollingPanel(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let outlineFrame = viewport.insetBy(dx: -2, dy: -2)
        outline = NSPanel(contentRect: outlineFrame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self
        panel.onEscape = { [weak panel] in panel?.close() }
        setupOutline()
    }

    var canStartNewCapture: Bool { resultData != nil && panel.attachedSheet == nil }

    func start() {
        let key = HotKey(id: 2) { [weak self] in self?.progress.stop() }
        if key.register(code: UInt32(kVK_Escape), modifiers: 0) { escapeHotKey = key }
        outline.orderFrontRegardless()
        task = Task { [weak self] in await self?.collectAndPreview() }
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

    private func collectAndPreview() async {
        guard initial.height <= ScrollStitcher.maximumHeight(forWidth: initial.width) else {
            showFailure("选区超过长图尺寸上限，请缩小选区后重试。")
            return
        }
        var completion: Completion = .finished
        if progress.end == nil {
            if !ScreenGrabber.hasPermission {
                completion = .missingPermission(.screenRecording)
            } else if !AutomaticScrollTarget.hasPermission {
                completion = .missingPermission(.accessibility)
            } else if escapeHotKey == nil {
                completion = .interrupted("无法启用 Esc 停止键，仅保留当前选区。")
            } else if let target = AutomaticScrollTarget(displayID: displayID, selection: source) {
                do { completion = try await collect(from: target) }
                catch {
                    completion = ScreenGrabber.isPermissionFailure(error) ? .missingPermission(.screenRecording)
                        : .interrupted("取屏中断，已保留截取的内容。")
                }
            } else {
                completion = .interrupted("未找到可滚动的窗口，仅保留当前选区。")
            }
        }
        guard !Task.isCancelled else { return }
        outline.orderOut(nil)
        let image = await stitcher.image() ?? initial
        guard !Task.isCancelled else { return }
        let data = await Task.detached(priority: .userInitiated) { png(image) }.value
        guard !Task.isCancelled else { return }
        escapeHotKey = nil
        guard let data else { showFailure("无法生成长图 PNG。"); return }
        resultData = data
        showResult(image, note: completion.note)
        if case let .missingPermission(permission) = completion {
            permission.makeAlert(retainedImage: true).beginSheetModal(for: panel) { response in
                if response == .alertFirstButtonReturn { permission.openSettings() }
            }
        }
    }

    private func collect(from target: AutomaticScrollTarget) async throws -> Completion {
        var target = target
        let capture = try await ScreenGrabber.rollingCapture(displayID: displayID, rectangle: source, pixels: pixels)
        var consecutiveErrors = 0
        while !Task.isCancelled, progress.end == nil {
            let start = ProcessInfo.processInfo.systemUptime
            do {
                let frame = try await capture.frame()
                guard !Task.isCancelled else { return .finished }
                // An in-flight frame may still be stitched after Esc, but the stopped scheduler never sends another scroll.
                let update = await stitcher.add(frame)
                guard !Task.isCancelled else { return .finished }
                consecutiveErrors = 0
                let decision = progress.observe(update, now: ProcessInfo.processInfo.systemUptime)
                switch decision {
                case .wait: break
                case .scroll, .rewind:
                    guard ScreenGrabber.hasPermission else { return .missingPermission(.screenRecording) }
                    switch target.sendStep(rewind: decision == .rewind) {
                    case .sent: break
                    case .notAuthorized: return .missingPermission(.accessibility)
                    case .targetChanged: return .interrupted("滚动目标已改变，已保留截取的内容。")
                    case .eventUnavailable: return .interrupted("无法继续滚动，已保留截取的内容。")
                    }
                case .finish(.interrupted): return .finished
                case let .finish(reason):
                    if !ScreenGrabber.hasPermission { return .missingPermission(.screenRecording) }
                    if !AutomaticScrollTarget.hasPermission { return .missingPermission(.accessibility) }
                    return reason == .mismatch ? .interrupted("未找到可靠的重叠，已保留截取的部分。") : .finished
                }
            } catch {
                guard progress.end == nil else { break }
                if ScreenGrabber.isPermissionFailure(error) { return .missingPermission(.screenRecording) }
                consecutiveErrors += 1
                if consecutiveErrors >= 3 { throw error }
            }
            guard progress.end == nil else { break }
            let spent = ProcessInfo.processInfo.systemUptime - start
            try await Task.sleep(for: .seconds(max(0.015, 0.09 - spent)))
        }
        return .finished
    }

    private func showFailure(_ message: String) {
        close()
        let alert = NSAlert()
        alert.messageText = "无法生成长图"
        alert.informativeText = message
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func showResult(_ image: CGImage, note: String?) {
        let w = min(560, screen.width - 36), h = min(660, screen.height - 64)
        let frame = CGRect(x: screen.midX - w / 2, y: screen.midY - h / 2, width: w, height: h)
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        let dimensions = NSTextField(labelWithString: "\(image.width) × \(image.height) 像素" + (note.map { " · \($0)" } ?? ""))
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
            dimensions.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -14),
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

    func close() {
        tearDown()
        panel.close()
    }

    func windowWillClose(_ notification: Notification) { tearDown() }

    private func tearDown() {
        guard !closed else { return }
        closed = true
        task?.cancel()
        escapeHotKey = nil
        outline.orderOut(nil)
        onClose()
    }
}
