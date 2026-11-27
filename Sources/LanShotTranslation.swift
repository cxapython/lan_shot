import AppKit
import NaturalLanguage
import SwiftUI
import Translation

enum TranslationTarget: String, CaseIterable, Identifiable {
    case chinese = "zh-Hans", english = "en", japanese = "ja", korean = "ko"
    case french = "fr", german = "de", spanish = "es"

    var id: Self { self }
    var language: Locale.Language { Locale.Language(identifier: rawValue) }
    var title: String {
        switch self {
        case .chinese: "简体中文"
        case .english: "英语"
        case .japanese: "日语"
        case .korean: "韩语"
        case .french: "法语"
        case .german: "德语"
        case .spanish: "西班牙语"
        }
    }

    static func suggested(for text: String) -> Self {
        switch NLLanguageRecognizer.dominantLanguage(for: text) {
        case .simplifiedChinese, .traditionalChinese: return .english
        default: return .chinese
        }
    }
}

final class LanShotTranslationPanel: NSPanel {
    var onClose: (() -> Void)?

    @available(macOS 15.0, *)
    init(text: String, visibleFrame: CGRect) {
        let width = min(620, max(420, visibleFrame.width - 50))
        let height = min(470, max(320, visibleFrame.height - 60))
        let rect = CGRect(x: visibleFrame.midX - width / 2, y: visibleFrame.midY - height / 2, width: width, height: height)
        super.init(contentRect: rect, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        title = "岚截图 · 翻译"
        isReleasedWhenClosed = false
        isRestorable = false
        hidesOnDeactivate = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        contentMinSize = CGSize(width: 390, height: 270)
        let hosted = NSHostingView(rootView: TranslationResultView(text: text))
        hosted.sizingOptions = []
        let view = NSView(frame: CGRect(origin: .zero, size: rect.size))
        hosted.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hosted)
        NSLayoutConstraint.activate([
            hosted.leadingAnchor.constraint(equalTo: view.leadingAnchor), hosted.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosted.topAnchor.constraint(equalTo: view.topAnchor), hosted.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        contentView = view
    }

    override func cancelOperation(_ sender: Any?) { close() }
    override func close() {
        super.close()
        contentView = nil // Cancels the view-bound translation session.
        onClose?()
    }
}

@available(macOS 15.0, *)
private struct TranslationResultView: View {
    private enum Phase {
        case translating, translated(String), failed(String)

        var translation: String? {
            if case let .translated(text) = self { return text }
            return nil
        }
    }

    let text: String
    @State private var target: TranslationTarget
    @State private var configuration: TranslationSession.Configuration?
    @State private var phase = Phase.translating
    @State private var revision = UUID()
    @State private var copyStatus = ""

    init(text: String) {
        self.text = text
        let target = TranslationTarget.suggested(for: text)
        _target = State(initialValue: target)
        _configuration = State(initialValue: .init(source: nil, target: target.language))
    }

    var body: some View {
        let requestedRevision = revision
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("截图翻译").font(.title2.bold())
                Spacer()
                Picker("翻译为", selection: $target) {
                    ForEach(TranslationTarget.allCases) { item in Text(item.title).tag(item) }
                }.fixedSize()
            }
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("识别原文").font(.headline)
                    textBox(text)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("译文").font(.headline)
                    switch phase {
                    case .translating:
                        VStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("正在翻译…首次使用此语种可能需要下载语言包。")
                                .font(.callout).foregroundStyle(.secondary)
                        }.multilineTextAlignment(.center).padding(10)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    case let .translated(translation): textBox(translation)
                    case let .failed(message):
                        VStack(spacing: 10) {
                            Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary)
                            Button("重试") { requestTranslation() }
                        }.padding(10).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            HStack {
                Text(copyStatus.isEmpty ? "Apple 本机翻译 · 下载语言包后可离线使用" : copyStatus)
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button("复制原文") { copy(text, label: "原文") }
                Button("复制译文") {
                    if let translation = phase.translation { copy(translation, label: "译文") }
                }.disabled(phase.translation == nil)
            }
        }
        .padding(16)
        .onChange(of: target) { _, _ in requestTranslation() }
        .translationTask(configuration) { session in
            guard revision == requestedRevision, !Task.isCancelled else { return }
            do {
                let translation = try await session.translate(text).targetText
                guard !Task.isCancelled, revision == requestedRevision else { return }
                phase = translation.isEmpty ? .failed("没有取得译文。") : .translated(translation)
            } catch {
                guard !Task.isCancelled, revision == requestedRevision else { return }
                switch error {
                case TranslationError.unsupportedLanguagePairing, TranslationError.unsupportedTargetLanguage:
                    phase = .failed("这组语言不受支持，请换一个目标语言。")
                case TranslationError.unsupportedSourceLanguage, TranslationError.unableToIdentifyLanguage:
                    phase = .failed("无法识别原文语言，或该语言暂不支持翻译。")
                default:
                    phase = .failed("翻译未完成。请检查系统里的翻译语言包，或重试。")
                }
            }
        }
    }

    private func textBox(_ value: String) -> some View {
        ScrollView {
            Text(verbatim: value).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
    }

    private func requestTranslation() {
        phase = .translating
        copyStatus = ""
        revision = UUID()
        if configuration?.target == target.language { configuration?.invalidate() }
        else { configuration = .init(source: nil, target: target.language) }
    }

    private func copy(_ value: String, label: String) {
        let board = NSPasteboard.general
        board.clearContents()
        copyStatus = board.setString(value, forType: .string) ? "已复制\(label)" : "复制失败"
    }
}
