import AppKit
import Carbon.HIToolbox
import UniformTypeIdentifiers

@MainActor
final class CaptureSession: CanvasActions {
    let window: CaptureWindow
    let canvas: CaptureCanvas
    var onFinish: ((CaptureCanvas, OutputAction) -> Void)?

    init(display: DisplayShot, initialPointer: CGPoint = NSEvent.mouseLocation) {
        canvas = CaptureCanvas(display: display, initialPointer: initialPointer)
        window = CaptureWindow(contentRect: display.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = canvas
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.hidesOnDeactivate = false; window.isReleasedWhenClosed = false; window.hasShadow = false
        window.acceptsMouseMovedEvents = true
        window.setFrame(display.frame, display: false)
        canvas.actions = self
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvas)
        canvas.refreshCursor()
    }

    func hide() {
        window.orderOut(nil)
        if window.frame.contains(NSEvent.mouseLocation) { NSCursor.arrow.set() }
    }

    func finish(_ canvas: CaptureCanvas, as action: OutputAction) { onFinish?(canvas, action) }
}

private final class PinPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }
}

final class HotKey {
    static let signature: OSType = 0x4C534854 // LSHT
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

    func register(code: UInt32, modifiers: UInt32, exclusive: Bool = false) -> Bool {
        guard handler != nil else { return false }
        var next: EventHotKeyRef?
        let status = RegisterEventHotKey(code, modifiers, EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), exclusive ? UInt32(kEventHotKeyExclusive) : 0, &next)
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
    private var controlWindow: LanShotControlWindow?
    private var requestedScreenPermission = false
    private var captureItem: NSMenuItem!
    private var hotkeyMenu: NSMenu!
    private var shortcutSettings: CaptureShortcutSettings!
    private var settingsWindow: LanShotSettingsWindow?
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
        menu.addItem(withTitle: "截图权限…", action: #selector(showControlWindow), keyEquivalent: "").target = self
        menu.addItem(withTitle: "设置…", action: #selector(showShortcutSettings), keyEquivalent: "").target = self
        captureItem = menu.addItem(withTitle: "开始截图", action: #selector(startFromMenu), keyEquivalent: "")
        captureItem.target = self
        hotkeyMenu = NSMenu(title: "截图快捷键")
        let parent = menu.addItem(withTitle: "截图快捷键", action: nil, keyEquivalent: "")
        menu.setSubmenu(hotkeyMenu, for: parent)
        for (i, config) in CaptureShortcut.presets.enumerated() {
            let item = hotkeyMenu.addItem(withTitle: config.displayName, action: #selector(changeHotkey(_:)), keyEquivalent: "")
            item.target = self; item.tag = i
        }
        let hotkey = HotKey { [weak self] in
            Task { @MainActor in self?.handleCaptureHotkey() }
        }
        shortcutSettings = CaptureShortcutSettings(defaults: .standard) { shortcut in
            hotkey.register(code: shortcut.code, modifiers: shortcut.modifiers, exclusive: true)
        }
        shortcutSettings.activate()
        updateHotkeyDisplay()
        closePinsItem = menu.addItem(withTitle: "关闭所有贴图", action: #selector(closePins), keyEquivalent: "")
        closePinsItem.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "屏幕录制权限…", action: #selector(permissionSettings), keyEquivalent: "").target = self
        menu.addItem(withTitle: "辅助功能权限…", action: #selector(scrollPermissionSettings), keyEquivalent: "").target = self
        menu.addItem(withTitle: "关于岚截图", action: #selector(about), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出岚截图", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        checkPermissionsAtLaunch()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        presentShortcutSettings(showDock: true)
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDidBecomeActive(_ notification: Notification) {
        if controlWindow?.isVisible == true { refreshControlWindow() }
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        if let session, session.window.isVisible, !ScreenGrabber.displays.contains(session.canvas.display.target) { dismiss() }
    }

    private func checkPermissionsAtLaunch() {
        let canCapture = ScreenGrabber.hasPermission
        let canScroll = AutomaticScrollTarget.hasPermission
        guard !canCapture || !canScroll else { return }
        showControlWindow()
        guard !canCapture else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, self.controlWindow?.isVisible == true else { return }
            _ = self.requestScreenPermissionIfNeeded()
        }
    }

    private func makeControlWindow() -> LanShotControlWindow {
        let window = LanShotControlWindow()
        window.delegate = self
        window.onCapture = { [weak self] in self?.startCapture(delay: true) }
        window.onPermissionSettings = { [weak self] in self?.permissionSettings() }
        window.onScrollPermissionSettings = { [weak self] in self?.scrollPermissionSettings() }
        return window
    }

    @objc private func showControlWindow() {
        guard session == nil, !capturePending, !dialogOpen else { return }
        let window = controlWindow ?? makeControlWindow()
        controlWindow = window
        refreshControlWindow()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func refreshControlWindow() {
        controlWindow?.update(permissionGranted: ScreenGrabber.hasPermission,
                              scrollPermissionGranted: AutomaticScrollTarget.hasPermission,
                              shortcut: shortcutSettings?.active?.displayName)
    }

    private func requestScreenPermissionIfNeeded() -> Bool {
        if ScreenGrabber.hasPermission { return true }
        guard !requestedScreenPermission else { return false }
        requestedScreenPermission = true
        let granted = ScreenGrabber.requestPermission()
        refreshControlWindow()
        return granted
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
        applicationMenu.addItem(withTitle: "设置…", action: #selector(showShortcutSettings), keyEquivalent: ",").target = self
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
    @objc private func showShortcutSettings() { presentShortcutSettings(showDock: false) }

    private func presentShortcutSettings(showDock: Bool) {
        guard session == nil, !capturePending, !dialogOpen, rollingCapture == nil, let shortcutSettings else { return }
        if showDock, NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        let window = settingsWindow ?? LanShotSettingsWindow(settings: shortcutSettings)
        window.delegate = self
        window.onChange = { [weak self] in self?.updateHotkeyDisplay() }
        settingsWindow = window
        window.refresh()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func updateHotkeyDisplay() {
        let active = shortcutSettings.active
        if let active { captureItem.title = "开始截图    \(active.displayName)" }
        else { captureItem.title = "开始截图（快捷键未注册）" }
        for item in hotkeyMenu.items {
            item.state = CaptureShortcut.presets[item.tag].matches(active) ? .on : .off
        }
        settingsWindow?.refresh()
        if controlWindow?.isVisible == true { refreshControlWindow() }
    }

    @objc private func changeHotkey(_ item: NSMenuItem) {
        let shortcut = CaptureShortcut.presets[item.tag]
        guard shortcutSettings.select(shortcut) else {
            showAlert("无法设置该快捷键", "它可能已被其他应用或系统占用。已有设置保持不变。")
            return
        }
        updateHotkeyDisplay()
    }

    private func handleCaptureHotkey() {
        if let window = settingsWindow, window.isRecording, let active = shortcutSettings.active {
            window.submit(active)
        } else {
            startCapture(delay: false)
        }
    }

    @objc private func startFromMenu() { startCapture(delay: true) }
    private func startCapture(delay: Bool) {
        guard !capturePending, !dialogOpen else { return }
        guard let target = ScreenGrabber.targetDisplay(at: NSEvent.mouseLocation) else {
            showAlert("无法截图", "没有可截图的显示器。")
            return
        }
        if let rollingCapture {
            guard rollingCapture.canStartNewCapture else { return }
            rollingCapture.close()
        }
        if let session { session.hide(); self.session = nil; restoreFocus() }
        toastPanel?.orderOut(nil); toastPanel = nil
        previousApp = NSWorkspace.shared.frontmostApplication
        if !ScreenGrabber.hasPermission {
            showControlWindow()
            guard requestScreenPermissionIfNeeded() else {
                previousApp = nil
                return
            }
        }
        ocrPanel?.close()
        pendingTranslation = nil
        translationPanel?.close()
        let windowWasVisible = controlWindow?.isVisible == true
        let settingsWereVisible = settingsWindow?.isVisible == true
        controlWindow?.orderOut(nil)
        settingsWindow?.orderOut(nil)
        capturePending = true
        Task {
            defer { capturePending = false }
            if delay || windowWasVisible || settingsWereVisible { try? await Task.sleep(for: .milliseconds(125)) }
            do {
                let display = try await ScreenGrabber.grab(on: target)
                let active = CaptureSession(display: display)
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
                guard response == .OK, let url = panel.url else { self.resumeCapture(session); return }
                do { try data.write(to: url, options: .atomic); self.dismiss() }
                catch { self.showAlert("保存失败", error.localizedDescription); self.resumeCapture(session) }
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
        guard selection.width >= 80, selection.height >= 96 else {
            NSSound.beep()
            return
        }
        let pixels = display.shot.pixels(selection)
        guard let initial = display.shot.image.cropping(to: pixels) else { return }
        let source = CGRect(x: pixels.minX / display.shot.scaleX, y: pixels.minY / display.shot.scaleY,
                            width: pixels.width / display.shot.scaleX, height: pixels.height / display.shot.scaleY)
        dismiss()
        let rolling = LanShotRollingCapture(displayID: display.target.id, source: source, pixels: pixels, displayFrame: display.frame,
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

    private func resumeCapture(_ session: CaptureSession) {
        guard ScreenGrabber.displays.contains(session.canvas.display.target) else { dismiss(); return }
        session.show()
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
        guard let window = notification.object as? NSWindow else { return }
        if window === controlWindow || window === settingsWindow {
            // Wait for AppKit to finish closing the window before checking what remains visible.
            Task { @MainActor [weak self] in
                guard let self, self.controlWindow?.isVisible != true, self.settingsWindow?.isVisible != true,
                      NSApp.activationPolicy() == .regular else { return }
                NSApp.setActivationPolicy(.accessory)
            }
        } else if let panel = window as? NSPanel {
            pins.removeAll { $0 === panel }
        }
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
