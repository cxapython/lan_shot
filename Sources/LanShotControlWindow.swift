import AppKit

@MainActor
final class LanShotControlWindow: NSWindow {
    private let shortcutLabel = NSTextField(labelWithString: "")
    private let permissionLabel = NSTextField(labelWithString: "")
    private let helpLabel = NSTextField(wrappingLabelWithString: "")
    private var primaryButton: NSButton!
    private var permissionGranted = false
    var onCapture: (() -> Void)?
    var onPermissionSettings: (() -> Void)?

    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 450, height: 250),
                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        title = "岚截图"
        isReleasedWhenClosed = false
        isRestorable = false
        center()
        buildContent()
        update(permissionGranted: false, shortcut: nil)
    }

    private func buildContent() {
        guard let contentView else { return }
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 52).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 52).isActive = true

        let name = NSTextField(labelWithString: "岚截图")
        name.font = .systemFont(ofSize: 23, weight: .semibold)
        shortcutLabel.font = .systemFont(ofSize: 13)
        shortcutLabel.textColor = .secondaryLabelColor
        let heading = NSStackView(views: [name, shortcutLabel])
        heading.orientation = .vertical; heading.alignment = .leading; heading.spacing = 3
        let header = NSStackView(views: [icon, heading])
        header.alignment = .centerY; header.spacing = 11

        permissionLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        helpLabel.font = .systemFont(ofSize: 13)
        helpLabel.textColor = .secondaryLabelColor
        helpLabel.maximumNumberOfLines = 0
        let infoBox = NSView()
        infoBox.addSubview(permissionLabel); infoBox.addSubview(helpLabel)
        permissionLabel.translatesAutoresizingMaskIntoConstraints = false
        helpLabel.translatesAutoresizingMaskIntoConstraints = false

        primaryButton = NSButton(title: "", target: self, action: #selector(primaryAction))
        primaryButton.bezelStyle = .rounded
        primaryButton.controlSize = .large
        primaryButton.keyEquivalent = "\r"
        [header, infoBox, primaryButton].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview($0)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 21),
            header.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 22),
            infoBox.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 20),
            infoBox.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 26),
            infoBox.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -26),
            permissionLabel.topAnchor.constraint(equalTo: infoBox.topAnchor),
            permissionLabel.leadingAnchor.constraint(equalTo: infoBox.leadingAnchor),
            helpLabel.topAnchor.constraint(equalTo: permissionLabel.bottomAnchor, constant: 6),
            helpLabel.leadingAnchor.constraint(equalTo: infoBox.leadingAnchor),
            helpLabel.trailingAnchor.constraint(equalTo: infoBox.trailingAnchor),
            helpLabel.bottomAnchor.constraint(equalTo: infoBox.bottomAnchor),
            primaryButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -24),
            primaryButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -20),
            primaryButton.topAnchor.constraint(greaterThanOrEqualTo: infoBox.bottomAnchor, constant: 14),
        ])
    }

    func update(permissionGranted: Bool, shortcut: String?) {
        self.permissionGranted = permissionGranted
        shortcutLabel.stringValue = shortcut.map { "截图快捷键：\($0)" } ?? "可从窗口或菜单栏开始截图"
        permissionLabel.stringValue = permissionGranted ? "屏幕录制权限已开启" : "需要屏幕录制权限"
        helpLabel.stringValue = permissionGranted
            ? "点击「开始截图」后拖动框选区域。日常打开应用可直接框选；自动滚动另需「辅助功能」权限。"
            : "在「隐私与安全性 → 屏幕与系统音频录制」开启「岚截图」。如果没有看到岚截图，点列表下的 ＋，从应用程序添加；按系统提示退出并重新打开。"
        primaryButton.title = permissionGranted ? "开始截图" : "打开系统设置"
    }

    @objc private func primaryAction() {
        if permissionGranted { onCapture?() } else { onPermissionSettings?() }
    }
}
