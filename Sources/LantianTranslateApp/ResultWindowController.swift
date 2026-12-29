import AppKit
import Foundation
import LantianTranslateCore
import SwiftUI

enum TranslationPhase: Equatable {
    case recognizing
    case translating
    case completed(elapsedSeconds: Double)
    case needsAPIKey
    case failed(String)
}

@MainActor
final class TranslationSessionModel: ObservableObject {
    @Published var sourceText: String = ""
    @Published var translatedText: String = ""
    @Published var phase: TranslationPhase = .recognizing
    @Published var isSourceExpanded: Bool = false
    @Published var isPinned: Bool = true
    @Published var copiedTranslation: Bool = false
    @Published var copiedSource: Bool = false
    @Published var modelLabel: String = AppConfig.defaultModel
    @Published var ocrElapsedSeconds: Double = 0
    @Published var hotkeyDisplay: String = HotkeyShortcut.default.shortDisplayString

    var onRetry: (() -> Void)?
    var onRetranslateEditedSource: ((String) -> Void)?
    var onStop: (() -> Void)?
    var onReselect: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onClose: (() -> Void)?
    var onTogglePin: ((Bool) -> Void)?
    var onSourceExpansionChanged: ((Bool) -> Void)?

    func resetForRecognition(model: String, autoExpandSource: Bool) {
        sourceText = ""
        translatedText = ""
        phase = .recognizing
        modelLabel = model
        isSourceExpanded = autoExpandSource
        copiedTranslation = false
        copiedSource = false
        ocrElapsedSeconds = 0
    }

    func copyTranslation() {
        let content = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(content, forType: .string)
        copiedTranslation = true
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            self?.copiedTranslation = false
        }
    }

    func copySource() {
        let content = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(content, forType: .string)
        copiedSource = true
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            self?.copiedSource = false
        }
    }
}

@MainActor
final class ResultWindowController: NSObject, NSWindowDelegate {
    let model = TranslationSessionModel()
    private var panel: ResultPanel?
    private let sourceExpansionDelta: CGFloat = 132

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    override init() {
        super.init()
        model.onClose = { [weak self] in
            self?.hide()
        }
        model.onTogglePin = { [weak self] pinned in
            self?.panel?.level = pinned ? .floating : .normal
        }
        model.onSourceExpansionChanged = { [weak self] expanded in
            self?.adjustHeightForSourceToggle(expanded: expanded)
        }
    }

    func show(near anchorScreenRect: CGRect, on screen: NSScreen) {
        let panel = ensurePanel()
        let baseHeight: CGFloat = model.isSourceExpanded ? (360 + sourceExpansionDelta) : 360
        let defaultSize = NSSize(width: 520, height: baseHeight)
        let targetFrame = GeometryHelpers.resultWindowFrame(
            anchorScreenRect: anchorScreenRect,
            windowSize: defaultSize,
            visibleFrame: screen.visibleFrame,
            margin: 12
        )
        panel.setFrame(targetFrame, display: true)
        panel.level = model.isPinned ? .floating : .normal
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    private func adjustHeightForSourceToggle(expanded: Bool) {
        guard let panel, panel.isVisible else { return }
        let visible = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? panel.frame
        let target = GeometryHelpers.resizedWindowFrame(
            currentFrame: panel.frame,
            heightDelta: expanded ? sourceExpansionDelta : -sourceExpansionDelta,
            minHeight: 240,
            maxHeight: 780,
            visibleFrame: visible,
            margin: 10
        )
        panel.setFrame(target, display: true, animate: true)
    }

    func hide() {
        model.onStop?()
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> ResultPanel {
        if let panel {
            return panel
        }

        let panel = ResultPanel(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 360),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.delegate = self
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isMovableByWindowBackground = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.minSize = NSSize(width: 380, height: 240)
        panel.maxSize = NSSize(width: 880, height: 780)
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.onEscape = { [weak self] in
            self?.hide()
        }
        panel.onCopyShortcut = { [weak self] in
            self?.model.copyTranslation()
        }

        let hosting = NSHostingView(rootView: ResultCardView(model: model))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView = hosting

        self.panel = panel
        return panel
    }
}

private final class ResultPanel: NSPanel {
    var onEscape: (() -> Void)?
    var onCopyShortcut: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53 { // Escape works even while editing source text
            onEscape?()
            return true
        }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "c" {
            // If user selected partial text in a text view, let standard Cmd+C copy that selection.
            if let textView = firstResponder as? NSTextView, textView.selectedRange().length > 0 {
                return super.performKeyEquivalent(with: event)
            }
            onCopyShortcut?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }
}

// MARK: - SwiftUI Card View

private struct ResultCardView: View {
    @ObservedObject var model: TranslationSessionModel

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().opacity(0.45)

            mainBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !model.sourceText.isEmpty {
                Divider().opacity(0.45)
                sourceSection
            }

            Divider().opacity(0.45)
            footerBar
        }
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "viewfinder")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            Text("岚天翻译")
                .font(.system(size: 13, weight: .semibold))

            statusPill

            Spacer(minLength: 8)

            headerIconButton(symbol: "viewfinder", help: "重新框选 (\(model.hotkeyDisplay))") {
                model.onReselect?()
            }

            headerIconButton(
                symbol: model.isPinned ? "pin.fill" : "pin",
                help: model.isPinned ? "取消置顶" : "窗口置顶",
                tint: model.isPinned ? .accentColor : .secondary
            ) {
                model.isPinned.toggle()
                model.onTogglePin?(model.isPinned)
            }

            headerIconButton(symbol: "gearshape", help: "打开设置") {
                model.onOpenSettings?()
            }

            headerIconButton(symbol: "xmark", help: "关闭 (Esc)") {
                model.onClose?()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    @ViewBuilder
    private var statusPill: some View {
        switch model.phase {
        case .recognizing:
            HStack(spacing: 5) {
                ProgressView()
                    .controlSize(.mini)
                Text("提取文字…")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.06), in: Capsule())

        case .translating:
            HStack(spacing: 5) {
                ProgressView()
                    .controlSize(.mini)
                Text("DeepSeek 翻译中…")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.12), in: Capsule())

        case .completed(let elapsed):
            HStack(spacing: 4) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 6, height: 6)
                Text(String(format: "%.1fs", elapsed))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.05), in: Capsule())
            .help(String(format: "提字 %.2fs · DeepSeek %.2fs", model.ocrElapsedSeconds, elapsed))

        case .needsAPIKey:
            Text("未配置密钥")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.orange)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.orange.opacity(0.12), in: Capsule())

        case .failed:
            Text("未完成")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.red)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.red.opacity(0.12), in: Capsule())
        }
    }

    @ViewBuilder
    private var mainBody: some View {
        switch model.phase {
        case .needsAPIKey:
            VStack(alignment: .leading, spacing: 10) {
                Label("请先填写 DeepSeek API 密钥", systemImage: "key.fill")
                    .font(.system(size: 14, weight: .semibold))
                Text("密钥仅保存在本机，填好后按 \(model.hotkeyDisplay) 就能直接框选翻译。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button("前往填写密钥") {
                    model.onOpenSettings?()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(16)

        case .failed(let message):
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Label("翻译遇到问题", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.orange)

                    Text(message)
                        .font(.system(size: 13))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        if !model.sourceText.isEmpty {
                            Button("重试翻译") {
                                model.onRetry?()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)

                            Button("重新框选") {
                                model.onReselect?()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button("检查设置") {
                                model.onOpenSettings?()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        } else {
                            Button("重新框选") {
                                model.onReselect?()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }

        case .recognizing:
            VStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在提取选区文字…")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .translating, .completed:
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if model.translatedText.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在连接 \(model.modelLabel)…")
                                .font(.system(size: 13.5))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.top, 4)
                    } else {
                        Text(model.translatedText)
                            .font(.system(size: 15, weight: .regular))
                            .lineSpacing(5)
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .clipped()
        }
    }

    private var sourceSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    let nextExpanded = !model.isSourceExpanded
                    withAnimation(.easeInOut(duration: 0.16)) {
                        model.isSourceExpanded = nextExpanded
                    }
                    model.onSourceExpansionChanged?(nextExpanded)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: model.isSourceExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                        Text("原文 · \(model.sourceText.count) 字")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                if !model.isSourceExpanded {
                    Text(singleLinePreview(model.sourceText))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 6)

                Button {
                    model.copySource()
                } label: {
                    Label(model.copiedSource ? "已复制" : "复制原文", systemImage: model.copiedSource ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11))
                        .foregroundStyle(model.copiedSource ? Color.green : Color.secondary)
                }
                .buttonStyle(.plain)
            }

            if model.isSourceExpanded {
                TextEditor(text: $model.sourceText)
                    .font(.system(size: 12.5))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(height: 74)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))

                HStack {
                    Text("可直接修改 OCR 错字后重翻")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button("按此原文重翻") {
                        model.onRetranslateEditedSource?(model.sourceText)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.025))
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            Text("Esc 关闭 · ⌘C 复制")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)

            Spacer()

            if case .translating = model.phase {
                Button("停止") {
                    model.onStop?()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                if !model.sourceText.isEmpty {
                    Button {
                        model.onRetry?()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("重新翻译")
                }

                Button {
                    model.copyTranslation()
                } label: {
                    Label(
                        model.copiedTranslation ? "已复制" : "复制译文",
                        systemImage: model.copiedTranslation ? "checkmark" : "doc.on.doc"
                    )
                    .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .tint(model.copiedTranslation ? .green : .accentColor)
                .controlSize(.small)
                .disabled(model.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func headerIconButton(
        symbol: String,
        help: String,
        tint: Color = .secondary,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func singleLinePreview(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ")
    }
}
