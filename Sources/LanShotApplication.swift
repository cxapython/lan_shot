import AppKit
import Carbon.HIToolbox
import UniformTypeIdentifiers

@MainActor
final class CaptureSession: CanvasActions {
    let windows: [CaptureWindow]
    let canvases: [CaptureCanvas]
    private weak var key: CaptureWindow?
    var onFinish: ((CaptureCanvas, OutputAction) -> Void)?

    init(displays: [DisplayShot]) {
        canvases = displays.map(CaptureCanvas.init(display:))
        windows = zip(displays, canvases).map { display, canvas in
            let w = CaptureWindow(contentRect: display.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.contentView = canvas
            w.level = .screenSaver
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            w.hidesOnDeactivate = false; w.isReleasedWhenClosed = false; w.hasShadow = false
            w.acceptsMouseMovedEvents = true
            w.setFrame(display.frame, display: false)
            return w
        }
        canvases.forEach { $0.actions = self }
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        for w in windows { w.orderFrontRegardless() }
        let w = key ?? windows.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? windows.first
        w?.makeKeyAndOrderFront(nil)
        if let canvas = w?.contentView { w?.makeFirstResponder(canvas) }
        NSCursor.crosshair.set()
    }
    func hide() {
        key = windows.first(where: \.isKeyWindow) ?? key
        windows.forEach { $0.orderOut(nil) }
        NSCursor.arrow.set()
    }
    func selected(_ canvas: CaptureCanvas) { canvases.forEach { $0.blocked = $0 !== canvas } }
    func reset(_ canvas: CaptureCanvas) { canvases.forEach { $0.blocked = false } }
    func finish(_ canvas: CaptureCanvas, as action: OutputAction) { onFinish?(canvas, action) }
}

private final class PinPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }
}

final class HotKey {
    static let signature: OSType = 0x4C534854 // LSHT
    static let options: [(name: String, code: UInt32, modifiers: UInt32)] = [
        ("⌃⇧A", UInt32(kVK_ANSI_A), UInt32(controlKey | shiftKey)),
        ("⌃⌘A", UInt32(kVK_ANSI_A), UInt32(controlKey | cmdKey)),
        ("⌃⌥A", UInt32(kVK_ANSI_A), UInt32(controlKey | optionKey)),
    ]
    private var handler: EventHandlerRef?
    private var ref: EventHotKeyRef?
    private let id: UInt32
    private let callback: () -> Void

    init(id: UInt32 = 1, callback: @escaping () -> Void) {
        self.id = id
        self.callback = callback
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
            guard let event, let data else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr, id.signature == HotKey.signature else { return OSStatus(eventNotHandledErr) }
            let hotkey = Unmanaged<HotKey>.fromOpaque(data).takeUnretainedValue()
            guard id.id == hotkey.id else { return OSStatus(eventNotHandledErr) }
            hotkey.callback()
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    func register(_ index: Int) -> Bool {
        guard Self.options.indices.contains(index) else { return false }
        let item = Self.options[index]
        return register(code: item.code, modifiers: item.modifiers)
    }

    func register(code: UInt32, modifiers: UInt32) -> Bool {
        guard handler != nil else { return false }
        var next: EventHotKeyRef?
        let status = RegisterEventHotKey(code, modifiers, EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), 0, &next)
        guard status == noErr, let next else { return false }
        if let ref { UnregisterEventHotKey(ref) }
        ref = next
        return true
    }
    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}

@MainActor
final class ShotApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var status: NSStatusItem!
    private lazy var controlWindow = makeControlWindow()
    private var requestedScreenPermission = false
    private var openingTask: Task<Void, Never>?
    private let requestedScrollKey = "didRequestAutomaticScrollPermission"
    private var captureItem: NSMenuItem!
    private var hotkeyMenu: NSMenu!
    private var hotkey: HotKey!
    private var shortcut: Int?
    private var session: CaptureSession?
    private var capturePending = false
    private var dialogOpen = false
    private var previousApp: NSRunningApplication?
    private var pins: [NSPanel] = []
    private var closePinsItem: NSMenuItem!
    private var toastPanel: NSPanel?
    private var ocrPanel: LanShotRecognitionPanel?
    private var translationPanel: LanShotTranslationPanel?
    private var pendingTranslation: UUID?
    private var rollingCapture: LanShotRollingCapture?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()
        let menu = NSMenu()
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let glyph = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "岚截图")
        glyph?.isTemplate = true
        status.button?.image = glyph
        status.button?.toolTip = "岚截图 · 本地截图"
        status.menu = menu
        menu.addItem(withTitle: "权限与设置…", action: #selector(showControlWindow), keyEquivalent: "").target = self
        captureItem = menu.addItem(withTitle: "开始截图", action: #selector(startFromMenu), keyEquivalent: "")
        captureItem.target = self
        hotkeyMenu = NSMenu(title: "截图快捷键")
        let parent = menu.addItem(withTitle: "截图快捷键", action: nil, keyEquivalent: "")
        menu.setSubmenu(hotkeyMenu, for: parent)
        for (i, config) in HotKey.options.enumerated() {
            let item = hotkeyMenu.addItem(withTitle: config.name, action: #selector(changeHotkey(_:)), keyEquivalent: "")
            item.target = self; item.tag = i
        }
        hotkey = HotKey { [weak self] in
            Task { @MainActor in self?.startCapture(delay: false) }
        }
        let stored = UserDefaults.standard.integer(forKey: "captureHotKey")
        if hotkey.register(stored) { shortcut = stored }
        else if let fallback = HotKey.options.indices.first(where: { $0 != stored && hotkey.register($0) }) { shortcut = fallback }
        updateHotkeyDisplay()
        closePinsItem = menu.addItem(withTitle: "关闭所有贴图", action: #selector(closePins), keyEquivalent: "")
        closePinsItem.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "屏幕录制权限…", action: #selector(permissionSettings), keyEquivalent: "").target = self
        menu.addItem(withTitle: "辅助功能权限…", action: #selector(scrollPermissionSettings), keyEquivalent: "").target = self
        menu.addItem(withTitle: "关于岚截图", action: #selector(about), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出岚截图", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        openForCapture()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openForCapture()
        return false
    }

    private func openForCapture() {
        guard session == nil, !capturePending, !dialogOpen, rollingCapture == nil, openingTask == nil else { return }
        let needsScrollPrompt = !AutomaticScrollTarget.hasPermission && !UserDefaults.standard.bool(forKey: requestedScrollKey)
        if ScreenGrabber.hasPermission && !needsScrollPrompt {
            startCapture(delay: true)
            return
        }
        // Only show the control window while system permissions need attention.
        showControlWindow()
        openingTask = Task { [weak self] in
            defer { self?.openingTask = nil }
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, !Task.isCancelled, self.controlWindow.isVisible else { return }
            _ = self.ensureScreenPermission()
            self.refreshControlWindow()
            while !Task.isCancelled && self.controlWindow.isVisible {
                if ScreenGrabber.hasPermission, NSApp.isActive {
                    if !AutomaticScrollTarget.hasPermission && !UserDefaults.standard.bool(forKey: self.requestedScrollKey) {
                        UserDefaults.standard.set(true, forKey: self.requestedScrollKey)
                        _ = AutomaticScrollTarget.requestPermission()
                        try? await Task.sleep(for: .milliseconds(700))
                        continue
                    }
                    self.startCapture(delay: true)
                    return
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if controlWindow.isVisible { refreshControlWindow() }
    }

    private func makeControlWindow() -> LanShotControlWindow {
        let window = LanShotControlWindow()
        window.onCapture = { [weak self] in self?.startCapture(delay: true) }
        window.onPermissionSettings = { [weak self] in self?.permissionSettings() }
        return window
    }

    @objc private func showControlWindow() {
        guard session == nil, !capturePending, !dialogOpen else { return }
        refreshControlWindow()
        NSApp.activate(ignoringOtherApps: true)
        controlWindow.makeKeyAndOrderFront(nil)
    }

    private func refreshControlWindow() {
        controlWindow.update(permissionGranted: ScreenGrabber.hasPermission,
                             shortcut: shortcut.map { HotKey.options[$0].name })
    }

    private func ensureScreenPermission() -> Bool {
        if ScreenGrabber.hasPermission { return true }
        if requestedScreenPermission { return false }
        requestedScreenPermission = true
        return ScreenGrabber.requestPermission()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem === closePinsItem { return !pins.isEmpty }
        return true
    }
    private func setupMainMenu() {
        let main = NSMenu()
        let applicationItem = NSMenuItem()
        let applicationMenu = NSMenu(title: "岚截图")
        applicationMenu.addItem(withTitle: "关于岚截图", action: #selector(about), keyEquivalent: "").target = self
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(withTitle: "屏幕录制权限…", action: #selector(permissionSettings), keyEquivalent: "").target = self
        applicationMenu.addItem(withTitle: "辅助功能权限…", action: #selector(scrollPermissionSettings), keyEquivalent: "").target = self
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(withTitle: "退出岚截图", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(applicationItem)
        main.setSubmenu(applicationMenu, for: applicationItem)
        let editParent = NSMenuItem(title: "编辑", action: nil, keyEquivalent: "")
        let edit = NSMenu(title: "编辑")
        for (title, action, key) in [("剪切", #selector(NSText.cut(_:)), "x"), ("复制", #selector(NSText.copy(_:)), "c"), ("粘贴", #selector(NSText.paste(_:)), "v"),
                                      ("全选", #selector(NSResponder.selectAll(_:)), "a")] {
            edit.addItem(withTitle: title, action: action, keyEquivalent: key)
        }
        main.addItem(editParent); main.setSubmenu(edit, for: editParent)
        NSApp.mainMenu = main
    }
    private func updateHotkeyDisplay() {
        if let shortcut { captureItem.title = "开始截图    \(HotKey.options[shortcut].name)" }
        else { captureItem.title = "开始截图（快捷键未注册）" }
        for item in hotkeyMenu.items { item.state = item.tag == shortcut ? .on : .off }
        if controlWindow.isVisible { refreshControlWindow() }
    }
    @objc private func changeHotkey(_ item: NSMenuItem) {
        guard item.tag != shortcut else { return }
        guard hotkey.register(item.tag) else {
            showAlert("无法设置该快捷键", "它可能已被其他应用或系统占用。已有设置保持不变。")
            return
        }
        shortcut = item.tag
        UserDefaults.standard.set(item.tag, forKey: "captureHotKey")
        updateHotkeyDisplay()
    }

    @objc private func startFromMenu() { startCapture(delay: true) }
    private func startCapture(delay: Bool) {
        guard !capturePending, !dialogOpen else { return }
        if let rollingCapture {
            guard rollingCapture.canStartNewCapture else { return }
            rollingCapture.close()
        }
        if let session { session.hide(); self.session = nil; restoreFocus() }
        toastPanel?.orderOut(nil); toastPanel = nil
        previousApp = NSWorkspace.shared.frontmostApplication
        guard ensureScreenPermission() else {
            previousApp = nil
            showControlWindow()
            return
        }
        openingTask?.cancel()
        ocrPanel?.close()
        pendingTranslation = nil
        translationPanel?.close()
        let windowWasVisible = controlWindow.isVisible
        controlWindow.orderOut(nil)
        capturePending = true
        Task {
            defer { capturePending = false }
            if delay || windowWasVisible { try? await Task.sleep(for: .milliseconds(125)) }
            do {
                let shots = try await ScreenGrabber.grab()
                let active = CaptureSession(displays: shots)
                active.onFinish = { [weak self] canvas, type in self?.finish(canvas, action: type) }
                session = active
                active.show()
            } catch {
                capturePending = false
                if ScreenGrabber.isPermissionFailure(error) {
                    previousApp = nil
                    if !ScreenGrabber.hasPermission {
                        showControlWindow()
                    } else {
                        dialogOpen = true
                        NSApp.activate(ignoringOtherApps: true)
                        let response = CapturePermission.screenRecording.makeAlert(retainedImage: false).runModal()
                        dialogOpen = false
                        if response == .alertFirstButtonReturn { permissionSettings() }
                    }
                } else {
                    if windowWasVisible { showControlWindow() }
                    showAlert("无法截图", error.localizedDescription)
                    restoreFocus()
                }
            }
        }
    }

    private func finish(_ canvas: CaptureCanvas, action: OutputAction) {
        guard let session, !dialogOpen else { return }
        if action == .cancel { dismiss(); return }
        guard let selection = canvas.selection else { return }
        if action == .scroll {
            startRollingCapture(from: canvas.display, selection: selection)
            return
        }
        guard let image = canvas.export() else { showAlert("无法生成图片", "请重新框选。 "); return }
        switch action {
        case .copy:
            guard let data = png(image) else { toast("复制失败"); return }
            let paste = NSPasteboardItem()
            paste.setData(data, forType: .png)
            if let tiff = NSBitmapImageRep(cgImage: image).tiffRepresentation { paste.setData(tiff, forType: .tiff) }
            let pb = NSPasteboard.general
            pb.clearContents(); let copied = pb.writeObjects([paste])
            dismiss(); toast(copied ? "已复制到剪贴板" : "复制失败", around: canvas.display.frame)
        case .save:
            guard let data = png(image) else { toast("无法生成 PNG"); return }
            dialogOpen = true
            session.hide()
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.canCreateDirectories = true
            let stamp = DateFormatter(); stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
            panel.nameFieldStringValue = "截图 \(stamp.string(from: Date())).png"
            panel.begin { [weak self] response in
                guard let self else { return }
                self.dialogOpen = false
                guard response == .OK, let url = panel.url else { session.show(); return }
                do { try data.write(to: url, options: .atomic); self.dismiss() }
                catch { self.showAlert("保存失败", error.localizedDescription); session.show() }
            }
        case .pin:
            let anchor = canvas.selection ?? .zero
            dismiss()
            pin(image, size: anchor.size, frame: canvas.display.frame, anchor: anchor.origin)
        case .recognizeAndCopy:
            let destination = canvas.display.frame
            dismiss()
            LanShotTextRecognition.recognizeInBackground(image) { [weak self] result in
                guard let self else { return }
                let message = LanShotTextRecognition.copyResult(result, to: .general)
                self.toast(message, around: destination)
            }
        case .recognizeAndSelect:
            let destination = canvas.display.frame
            dismiss()
            showRecognition(of: image, on: destination)
        case .translate:
            guard #available(macOS 15.0, *) else { return }
            let destination = canvas.display.frame
            dismiss()
            let request = UUID()
            pendingTranslation = request
            LanShotTextRecognition.recognizeInBackground(image, autoDetectLanguage: true) { [weak self] result in
                guard let self, self.pendingTranslation == request else { return }
                self.pendingTranslation = nil
                switch result {
                case let .success(text) where !text.isEmpty: self.showTranslation(of: text, on: destination)
                case .success: self.toast("没有识别到文字", around: destination)
                case .failure: self.toast("文字识别失败", around: destination)
                }
            }
        case .scroll, .cancel: break
        }
    }

    private func startRollingCapture(from display: DisplayShot, selection: CGRect) {
        guard let id = display.displayID else { return }
        guard selection.width >= 80, selection.height >= 96 else {
            NSSound.beep()
            return
        }
        let pixels = display.shot.pixels(selection)
        guard let initial = display.shot.image.cropping(to: pixels) else { return }
        let source = CGRect(x: pixels.minX / display.shot.scaleX, y: pixels.minY / display.shot.scaleY,
                            width: pixels.width / display.shot.scaleX, height: pixels.height / display.shot.scaleY)
        dismiss()
        let rolling = LanShotRollingCapture(displayID: id, source: source, pixels: pixels, displayFrame: display.frame,
                                            initial: initial) { [weak self] in
            self?.rollingCapture = nil
        }
        rollingCapture = rolling
        rolling.start()
    }

    private func showRecognition(of image: CGImage, on frame: CGRect) {
        ocrPanel?.close()
        let visible = NSScreen.screens.first(where: { $0.frame == frame })?.visibleFrame ?? frame
        let panel = LanShotRecognitionPanel(visibleFrame: visible)
        panel.onClose = { [weak self] in self?.ocrPanel = nil }
        if #available(macOS 15.0, *) {
            panel.onTranslate = { [weak self] text in self?.showTranslation(of: text, on: frame) }
        }
        ocrPanel = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        LanShotTextRecognition.recognizeInBackground(image) { [weak panel] result in
            panel?.display(result)
        }
    }

    @available(macOS 15.0, *)
    private func showTranslation(of text: String, on frame: CGRect) {
        translationPanel?.close()
        let visible = NSScreen.screens.first(where: { $0.frame == frame })?.visibleFrame ?? frame
        let panel = LanShotTranslationPanel(text: text, visibleFrame: visible)
        panel.onClose = { [weak self] in self?.translationPanel = nil }
        translationPanel = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    private func dismiss() { session?.hide(); session = nil; restoreFocus() }
    private func restoreFocus() {
        if let previousApp, previousApp != NSRunningApplication.current { _ = previousApp.activate() }
        previousApp = nil
    }

    private func pin(_ image: CGImage, size: CGSize, frame: CGRect, anchor: CGPoint) {
        let factor = min(1, min(frame.width * 0.72 / max(1, size.width), frame.height * 0.72 / max(1, size.height)))
        let w = max(86, size.width * factor), h = max(42, size.height * factor)
        let x = max(frame.minX + 12, min(frame.maxX - w - 12, frame.minX + anchor.x))
        let y = max(frame.minY + 12, min(frame.maxY - h - 40, frame.maxY - anchor.y - h - 27))
        let panel = PinPanel(contentRect: CGRect(x: x, y: y, width: w, height: h),
                             styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "岚截图"; panel.level = .floating
        panel.isFloatingPanel = true; panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.minSize = NSSize(width: 86, height: 60)
        panel.delegate = self
        let view = NSImageView(image: NSImage(cgImage: image, size: .zero))
        view.imageScaling = .scaleProportionallyUpOrDown
        panel.contentView = view
        pins.append(panel); panel.orderFrontRegardless()
    }

    @objc private func closePins() { let all = pins; all.forEach { $0.close() } }
    func windowWillClose(_ notification: Notification) {
        if let panel = notification.object as? NSPanel { pins.removeAll { $0 === panel } }
    }

    private func toast(_ message: String, around frame: CGRect? = nil) {
        toastPanel?.orderOut(nil)
        guard session == nil else { return }
        let frame = frame ?? (NSScreen.main?.frame ?? .zero)
        let w: CGFloat = 192, h: CGFloat = 36
        let panel = NSPanel(contentRect: CGRect(x: frame.midX - w / 2, y: frame.minY + 96, width: w, height: h),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.level = .floating
        panel.ignoresMouseEvents = true; panel.hidesOnDeactivate = false; panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let label = NSTextField(labelWithString: message)
        label.alignment = .center; label.textColor = .white; label.font = .systemFont(ofSize: 13, weight: .medium)
        let view = NSView(frame: CGRect(x: 0, y: 0, width: w, height: h))
        view.wantsLayer = true
        view.layer?.cornerRadius = 9
        view.layer?.backgroundColor = NSColor(srgbRed: 0.07, green: 0.10, blue: 0.11, alpha: 0.95).cgColor
        label.frame = CGRect(x: 6, y: 10, width: w - 12, height: 18)
        view.addSubview(label); panel.contentView = view
        toastPanel = panel; panel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.35) { [weak self, weak panel] in
            panel?.orderOut(nil)
            if self?.toastPanel === panel { self?.toastPanel = nil }
        }
    }

    @objc private func permissionSettings() { CapturePermission.screenRecording.openSettings() }
    @objc private func scrollPermissionSettings() { CapturePermission.accessibility.openSettings() }
    @objc private func about() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        showAlert("岚截图 \(version)", "使用 macOS 原生框架取屏、标注、识别与翻译；无需登录。首次翻译可能需要系统下载语言包。")
    }
    private func showAlert(_ title: String, _ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = message; alert.runModal()
    }
}
