import AppKit
import Vision

struct LanShotTextRecognition {
    static func recognize(_ image: CGImage, autoDetectLanguage: Bool = false) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        if autoDetectLanguage {
            request.automaticallyDetectsLanguage = true
        } else {
            let supported = (try? request.supportedRecognitionLanguages()) ?? []
            let languages = ["zh-Hans", "zh-Hant", "en-US"].filter(supported.contains)
            if !languages.isEmpty { request.recognitionLanguages = languages }
        }
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func recognizeInBackground(_ image: CGImage, autoDetectLanguage: Bool = false, completion: @escaping @MainActor @Sendable (Result<String, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try recognize(image, autoDetectLanguage: autoDetectLanguage) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    @MainActor
    static func copyResult(_ result: Result<String, Error>, to pasteboard: NSPasteboard) -> String {
        switch result {
        case let .success(text) where !text.isEmpty:
            pasteboard.clearContents()
            return pasteboard.setString(text, forType: .string) ? "识别的文字已复制" : "识别成功，复制失败"
        case .success: return "没有识别到文字"
        case .failure: return "文字识别失败"
        }
    }
}

private final class RecognitionTextView: NSTextView {
    var copySelection: (() -> Void)?
    var copyEverything: (() -> Void)?
    override func copy(_ sender: Any?) { copySelection?() }
    @objc private func copyAllText(_ sender: Any?) { copyEverything?() }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard !string.isEmpty else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let copy = menu.addItem(withTitle: "复制选中", action: #selector(copy(_:)), keyEquivalent: "")
        copy.target = self; copy.isEnabled = selectedRange().length > 0
        menu.addItem(withTitle: "全选", action: #selector(selectAll(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: "复制全部", action: #selector(copyAllText(_:)), keyEquivalent: "").target = self
        return menu
    }
}

@MainActor
final class LanShotRecognitionPanel: NSPanel, NSTextViewDelegate {
    private let textView = RecognitionTextView(frame: .zero)
    private let heading = NSTextField(labelWithString: "识别文字")
    private let help = NSTextField(wrappingLabelWithString: "正在本机识别，请稍候…")
    private let statusLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private var selectAllButton: NSButton!
    private var copySelectionButton: NSButton!
    private var copyAllButton: NSButton!
    private var translateButton: NSButton?
    private let pasteboard: NSPasteboard
    var onClose: (() -> Void)?
    var onTranslate: ((String) -> Void)? { didSet { refreshSelection() } }

    init(visibleFrame: CGRect, pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        let width = min(570, max(400, visibleFrame.width - 50))
        let height = min(350, max(260, visibleFrame.height - 60))
        let frame = CGRect(x: visibleFrame.midX - width / 2, y: visibleFrame.midY - height / 2,
                           width: width, height: height)
        super.init(contentRect: frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        title = "岚截图 · 识别结果"
        isReleasedWhenClosed = false
        isRestorable = false
        isFloatingPanel = false
        hidesOnDeactivate = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        contentMinSize = CGSize(width: 390, height: 235)
        buildContent()
    }

    private func buildContent() {
        guard let view = contentView else { return }
        heading.font = .systemFont(ofSize: 20, weight: .semibold)
        help.font = .systemFont(ofSize: 12)
        help.textColor = .secondaryLabelColor
        help.maximumNumberOfLines = 0

        spinner.style = .spinning; spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.startAnimation(nil)
        let header = NSStackView(views: [heading, spinner])
        header.spacing = 8; header.alignment = .centerY

        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: 11, height: 10)
        textView.font = .systemFont(ofSize: 14)
        textView.setAccessibilityLabel("识别出的文字")
        textView.delegate = self
        textView.copySelection = { [weak self] in self?.copySelected() }
        textView.copyEverything = { [weak self] in self?.copyAll() }
        scroll.documentView = textView

        statusLabel.textColor = .secondaryLabelColor
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        selectAllButton = NSButton(title: "全选", target: self, action: #selector(selectAllText))
        copySelectionButton = NSButton(title: "复制选中", target: self, action: #selector(copySelected))
        copyAllButton = NSButton(title: "复制全部", target: self, action: #selector(copyAll))
        let buttons = NSStackView(views: [selectAllButton, copySelectionButton, copyAllButton])
        if #available(macOS 15.0, *) {
            let translate = NSButton(title: "翻译…", target: self, action: #selector(translateText))
            translate.toolTip = "翻译选中的文字；没有选中时翻译全文"
            buttons.insertArrangedSubview(translate, at: 0)
            translateButton = translate
        }
        buttons.spacing = 8; buttons.alignment = .centerY
        for item in [header, help, scroll, statusLabel, buttons] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.topAnchor, constant: 18),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 19),
            help.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            help.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            help.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -19),
            scroll.topAnchor.constraint(equalTo: help.bottomAnchor, constant: 13),
            scroll.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: help.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -13),
            buttons.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -15),
            statusLabel.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -8),
            statusLabel.centerYAnchor.constraint(equalTo: buttons.centerYAnchor),
        ])
        refreshSelection()
    }

    func display(_ result: Result<String, Error>) {
        spinner.stopAnimation(nil)
        textView.string = ""
        switch result {
        case let .success(text) where !text.isEmpty:
            help.stringValue = "双击选词，或拖动选择一段；⌘A 全选，⌘C 复制选中。"
            textView.string = text
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
            makeFirstResponder(textView)
        case .success:
            help.stringValue = "没有识别到文字。可以重新截图，框选更清晰的文字区域。"
        case .failure:
            help.stringValue = "文字识别失败。关闭此窗口后可重新截图再试一次。"
        }
        refreshSelection()
    }

    func textViewDidChangeSelection(_ notification: Notification) { refreshSelection() }

    private var selectedText: String? {
        let range = textView.selectedRange()
        guard range.length > 0, let substring = Range(range, in: textView.string) else { return nil }
        return String(textView.string[substring])
    }

    private func refreshSelection() {
        let hasText = !textView.string.isEmpty
        selectAllButton?.isEnabled = hasText
        copySelectionButton?.isEnabled = selectedText != nil
        copyAllButton?.isEnabled = hasText
        translateButton?.isEnabled = hasText && onTranslate != nil
        statusLabel.stringValue = selectedText.map { "已选 \($0.count) 字" } ?? (hasText ? "共 \(textView.string.count) 字" : "")
    }

    @objc private func selectAllText() {
        guard !textView.string.isEmpty else { return }
        makeFirstResponder(textView)
        textView.selectAll(nil)
        refreshSelection()
    }

    @objc private func copySelected() {
        if let selectedText { copyText(selectedText) }
    }

    @objc private func copyAll() { copyText(textView.string) }

    @objc private func translateText() {
        let text = selectedText ?? textView.string
        if !text.isEmpty { onTranslate?(text) }
    }

    private func copyText(_ text: String) {
        guard !text.isEmpty else { return }
        pasteboard.clearContents()
        statusLabel.stringValue = pasteboard.setString(text, forType: .string) ? "已复制 \(text.count) 字" : "复制失败"
    }

    override func cancelOperation(_ sender: Any?) { close() }
    override func close() {
        super.close()
        onClose?()
    }
}
