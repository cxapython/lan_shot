import AppKit
import Carbon.HIToolbox

@MainActor
final class LanShotSettingsWindow: NSWindow {
    private let current = NSTextField(labelWithString: "")
    private let hint = NSTextField(wrappingLabelWithString: "")
    private lazy var recordButton = NSButton(title: "录制快捷键…", target: self, action: #selector(toggleRecording))
    private lazy var resetButton = NSButton(title: "恢复默认", target: self, action: #selector(restoreDefault))
    private var monitor: Any?
    private let settings: CaptureShortcutSettings
    var onChange: (() -> Void)?
    var isRecording: Bool { monitor != nil }

    init(settings: CaptureShortcutSettings) {
        self.settings = settings
        super.init(contentRect: CGRect(x: 0, y: 0, width: 430, height: 188),
                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        title = "岚截图设置"
        isReleasedWhenClosed = false
        isRestorable = false
        center()
        buildContent()
        refresh()
    }

    private func buildContent() {
        guard let contentView else { return }
        let heading = NSTextField(labelWithString: "全局截图快捷键")
        heading.font = .systemFont(ofSize: 16, weight: .semibold)
        current.font = .systemFont(ofSize: 14, weight: .medium)
        hint.font = .systemFont(ofSize: 13)
        hint.maximumNumberOfLines = 2
        recordButton.bezelStyle = .rounded
        recordButton.setAccessibilityLabel("录制截图快捷键")
        resetButton.bezelStyle = .rounded
        let buttons = NSStackView(views: [recordButton, resetButton])
        buttons.spacing = 8
        [heading, current, hint, buttons].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview($0)
        }
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 22),
            heading.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 22),
            current.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 10),
            current.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            hint.topAnchor.constraint(equalTo: current.bottomAnchor, constant: 10),
            hint.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -22),
            buttons.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            buttons.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -20),
            buttons.topAnchor.constraint(greaterThanOrEqualTo: hint.bottomAnchor, constant: 10),
            recordButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 116),
        ])
    }

    func refresh(message: String? = nil, error: Bool = false) {
        current.stringValue = "当前：\(settings.active?.displayName ?? "未注册")"
        if let message {
            hint.stringValue = message
        } else if isRecording {
            hint.stringValue = "按下新的组合键，须包含 ⌃、⌥ 或 ⌘。按 Esc 取消。"
        } else if !settings.preferred.matches(settings.active) {
            hint.stringValue = "已保存的 \(settings.preferred.displayName) 暂不可用，可录制新的快捷键。"
        } else {
            hint.stringValue = "录制后立即生效，重新打开岚截图时仍会保留。"
        }
        hint.textColor = error ? .systemRed : .secondaryLabelColor
        recordButton.title = isRecording ? "取消录制" : "录制快捷键…"
        resetButton.isEnabled = !isRecording && (!CaptureShortcut.standard.matches(settings.active) ||
                                                !CaptureShortcut.standard.matches(settings.preferred))
    }

    @objc private func toggleRecording() {
        if isRecording { stopRecording(); return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isKeyWindow, event.window === self else { return event }
            self.record(event)
            return nil
        }
        if isRecording { refresh() }
        else { refresh(message: "无法开始录制，请重试。", error: true) }
    }

    private func record(_ event: NSEvent) {
        guard !event.isARepeat else { return }
        let modifiers = event.modifierFlags.intersection([.control, .option, .command, .shift])
        if event.keyCode == UInt16(kVK_Escape) && modifiers.isEmpty { stopRecording(); return }
        guard let shortcut = CaptureShortcut.record(event) else {
            refresh(message: "请同时按下 ⌃、⌥ 或 ⌘ 与另一个键，或按 Esc 取消。", error: true)
            return
        }
        submit(shortcut)
    }

    func submit(_ shortcut: CaptureShortcut) {
        if settings.select(shortcut) {
            stopRecording()
            onChange?()
        } else {
            refresh(message: "\(shortcut.displayName) 无法注册，可能已被占用。原快捷键保持不变，请试试其他组合。", error: true)
        }
    }

    @objc private func restoreDefault() {
        if settings.restoreDefault() {
            refresh()
            onChange?()
        } else {
            refresh(message: "默认快捷键 \(CaptureShortcut.standard.displayName) 暂不可用，原快捷键保持不变。", error: true)
        }
    }

    private func stopRecording() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        refresh()
    }

    override func resignKey() {
        stopRecording()
        super.resignKey()
    }

    override func close() {
        stopRecording()
        super.close()
    }
}
