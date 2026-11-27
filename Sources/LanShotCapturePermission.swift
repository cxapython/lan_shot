import AppKit

enum CapturePermission {
    case screenRecording, accessibility

    var name: String {
        switch self {
        case .screenRecording: return "屏幕录制"
        case .accessibility: return "辅助功能"
        }
    }

    @MainActor
    func openSettings() {
        let anchor = self == .accessibility ? "Privacy_Accessibility" : "Privacy_ScreenCapture"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    func makeAlert(retainedImage: Bool) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "需要\(name)权限"
        let instructions: String
        switch self {
        case .screenRecording:
            instructions = "请在「屏幕与系统音频录制」中启用「岚截图」。按系统提示重新打开应用，再截图。"
        case .accessibility:
            instructions = "自动滚动需要辅助功能权限。请在系统设置中启用「岚截图」，再重新框选并点击「滚动截图」。如果开关已开启但仍提示，请移除旧条目，再添加「应用程序」里的岚截图。"
        }
        alert.informativeText = retainedImage ? "已截取的内容仍可复制或保存。\n\n" + instructions : instructions
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "稍后").keyEquivalent = "\u{1b}"
        return alert
    }
}
