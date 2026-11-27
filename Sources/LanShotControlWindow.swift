import AppKit

@MainActor
final class LanShotControlWindow: NSWindow {
    private let shortcutLabel = NSTextField(labelWithString: "")
    private let permissionLabel = NSTextField(labelWithString: "")
    private let helpLabel = NSTextField(wrappingLabelWithString: "")
    private let scrollPermissionLabel = NSTextField(labelWithString: "")
    private let scrollHelpLabel = NSTextField(wrappingLabelWithString: "仅自动滚动长截图需要，不影响普通截图。")
    private lazy var scrollSettingsButton = NSButton(title: "打开辅助功能设置", target: self, action: #selector(scrollSettingsAction))
    private var primaryButton: NSButton!
    private var permissionGranted = false
    var onCapture: (() -> Void)?
    var onPermissionSettings: (() -> Void)?
    var onScrollPermissionSettings: (() -> Void)?

    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 450, height: 298),
                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        title = "岚截图权限"
        isReleasedWhenClosed = false
        isRestorable = false
        center()
        buildContent()
        update(permissionGranted: false, scrollPermissionGranted: false, shortcut: nil)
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
        scrollPermissionLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        scrollHelpLabel.font = .systemFont(ofSize: 13)
        scrollHelpLabel.textColor = .secondaryLabelColor
        scrollSettingsButton.bezelStyle = .rounded
        let divider = NSBox()
        divider.boxType = .separator
        [header, infoBox, divider, scrollPermissionLabel, scrollHelpLabel, scrollSettingsButton, primaryButton].forEach {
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
            divider.topAnchor.constraint(equalTo: infoBox.bottomAnchor, constant: 16),
            divider.leadingAnchor.constraint(equalTo: infoBox.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: infoBox.trailingAnchor),
            scrollPermissionLabel.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 14),
            scrollPermissionLabel.leadingAnchor.constraint(equalTo: infoBox.leadingAnchor),
            scrollHelpLabel.topAnchor.constraint(equalTo: scrollPermissionLabel.bottomAnchor, constant: 6),
            scrollHelpLabel.leadingAnchor.constraint(equalTo: infoBox.leadingAnchor),
            scrollHelpLabel.trailingAnchor.constraint(equalTo: infoBox.trailingAnchor),
            primaryButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -24),
            primaryButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -20),
            primaryButton.topAnchor.constraint(greaterThanOrEqualTo: scrollHelpLabel.bottomAnchor, constant: 14),
            scrollSettingsButton.leadingAnchor.constraint(equalTo: infoBox.leadingAnchor),
            scrollSettingsButton.centerYAnchor.constraint(equalTo: primaryButton.centerYAnchor),
        ])
    }

    func update(permissionGranted: Bool, scrollPermissionGranted: Bool, shortcut: String?) {
        self.permissionGranted = permissionGranted
        shortcutLabel.stringValue = shortcut.map { "截图快捷键：\($0)" } ?? "可从窗口或菜单栏开始截图"
        permissionLabel.stringValue = permissionGranted ? "屏幕录制权限已开启" : "需要屏幕录制权限"
        helpLabel.stringValue = permissionGranted
            ? "可按截图快捷键开始框选。"
            : "在「隐私与安全性 → 屏幕与系统音频录制」开启「岚截图」。如果列表里没有岚截图，点 ＋ 从「应用程序」添加。"
        scrollPermissionLabel.stringValue = scrollPermissionGranted ? "辅助功能权限已开启" : "辅助功能权限未开启"
        scrollSettingsButton.isHidden = scrollPermissionGranted
        primaryButton.title = permissionGranted ? "开始截图" : "打开屏幕录制设置"
    }

    @objc private func scrollSettingsAction() { onScrollPermissionSettings?() }

    @objc private func primaryAction() {
        if permissionGranted { onCapture?() } else { onPermissionSettings?() }
    }
}
