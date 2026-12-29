import AppKit
import Foundation
import LantianTranslateCore
import SwiftUI

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published var apiKey: String
    @Published var baseURL: String
    @Published var model: String
    @Published var autoExpandSourceText: Bool
    @Published var hotkey: HotkeyShortcut
    @Published var isRecordingHotkey: Bool = false
    @Published var hotkeyHint: String?
    @Published var revealKey: Bool = false

    @Published var isAccessibilityGranted: Bool = false
    @Published var isScreenRecordingGranted: Bool = false
    @Published var isHotkeyActive: Bool = false
    @Published var launchAtLogin: Bool = false
    @Published var launchAtLoginNotice: String?

    @Published var isTestingConnection: Bool = false
    @Published var testStatusText: String?
    @Published var testSucceeded: Bool = false
    @Published var saveFeedback: String?

    let configFilePath: String
    private let configStore: ConfigStore
    private let client: DeepSeekClient
    private var keyMonitor: Any?
    var onConfigSaved: ((AppConfig) -> Void)?
    var onRefreshHotkey: (() -> Bool)?
    var onRecordingStateChanged: ((Bool) -> Void)?

    init(configStore: ConfigStore, client: DeepSeekClient) {
        self.configStore = configStore
        self.client = client
        self.configFilePath = configStore.fileURL.path
        let loaded = configStore.load()
        self.apiKey = loaded.apiKey
        self.baseURL = loaded.baseURL
        self.model = loaded.model
        self.autoExpandSourceText = loaded.autoExpandSourceText
        self.hotkey = loaded.hotkey
        refreshSystemStatus()
    }

    func toggleHotkeyRecording() {
        if isRecordingHotkey {
            stopHotkeyRecording()
        } else {
            startHotkeyRecording()
        }
    }

    func startHotkeyRecording() {
        stopHotkeyRecording()
        isRecordingHotkey = true
        hotkeyHint = "请直接按下新的组合键（需含 ⌥/⌘/⌃，按 Esc 取消）"
        onRecordingStateChanged?(true)

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 { // Escape cancels recording
                self.stopHotkeyRecording()
                return nil
            }

            let rawFlags = event.cgEvent?.flags.rawValue ?? UInt64(event.modifierFlags.rawValue)
            if let recorded = HotkeyShortcut.fromRecordedKeyEvent(keyCode: event.keyCode, rawFlags: rawFlags) {
                self.hotkey = recorded
                self.stopHotkeyRecording()
                self.save()
                self.hotkeyHint = "已更新快捷键：\(recorded.displayString)"
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 2_200_000_000)
                    if self?.isRecordingHotkey == false {
                        self?.hotkeyHint = nil
                    }
                }
            } else {
                self.hotkeyHint = "请至少搭配 ⌥ Option / ⌘ Command / ⌃ Control 之一"
            }
            return nil
        }
    }

    func stopHotkeyRecording() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if isRecordingHotkey {
            isRecordingHotkey = false
            onRecordingStateChanged?(false)
        }
    }

    func restoreDefaultHotkey() {
        stopHotkeyRecording()
        hotkey = .default
        hotkeyHint = nil
        save()
    }

    func refreshSystemStatus() {
        isAccessibilityGranted = PermissionsManager.isAccessibilityGranted()
        isScreenRecordingGranted = PermissionsManager.isScreenRecordingGranted()
        if let active = onRefreshHotkey?() {
            isHotkeyActive = active
        }
        launchAtLogin = PermissionsManager.isLaunchAtLoginEnabled
    }

    func currentDraftConfig() -> AppConfig {
        AppConfig(
            apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
            baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? AppConfig.defaultBaseURL
                : baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            model: model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? AppConfig.defaultModel
                : model.trimmingCharacters(in: .whitespacesAndNewlines),
            timeoutSeconds: AppConfig.defaultTimeoutSeconds,
            autoExpandSourceText: autoExpandSourceText,
            hotkey: hotkey
        )
    }

    func save() {
        let draft = currentDraftConfig()
        do {
            try configStore.save(draft)
            apiKey = draft.apiKey
            baseURL = draft.baseURL
            model = draft.model
            onConfigSaved?(draft)
            saveFeedback = "已保存"
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                self?.saveFeedback = nil
            }
        } catch {
            saveFeedback = "保存失败：\(error.localizedDescription)"
        }
    }

    func restoreDefaults() {
        baseURL = AppConfig.defaultBaseURL
        model = AppConfig.defaultModel
    }

    func testConnection() {
        guard !isTestingConnection else { return }
        let draft = currentDraftConfig()
        isTestingConnection = true
        testStatusText = "正在测试连接…"
        testSucceeded = false

        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await client.testConnection(config: draft)
                // Save automatically when connection succeeds so user doesn't forget.
                try? configStore.save(draft)
                onConfigSaved?(draft)
                isTestingConnection = false
                testSucceeded = true
                testStatusText = "连接正常（\(result.elapsedMilliseconds)ms）· 测试译文：\(result.reply)"
            } catch {
                isTestingConnection = false
                testSucceeded = false
                testStatusText = error.localizedDescription
            }
        }
    }

    func updateLaunchAtLogin(_ enabled: Bool) {
        do {
            try PermissionsManager.setLaunchAtLogin(enabled)
            launchAtLogin = PermissionsManager.isLaunchAtLoginEnabled
            launchAtLoginNotice = nil
        } catch {
            launchAtLogin = PermissionsManager.isLaunchAtLoginEnabled
            launchAtLoginNotice = "请先将「岚天翻译.app」放在「应用程序」文件夹中再开启自启。"
        }
    }
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    let viewModel: SettingsViewModel
    private var window: NSWindow?

    init(configStore: ConfigStore, client: DeepSeekClient) {
        self.viewModel = SettingsViewModel(configStore: configStore, client: client)
        super.init()
    }

    func show() {
        viewModel.refreshSystemStatus()
        let window = ensureWindow()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        viewModel.refreshSystemStatus()
    }

    func windowWillClose(_ notification: Notification) {
        viewModel.stopHotkeyRecording()
    }

    func windowDidResignKey(_ notification: Notification) {
        viewModel.stopHotkeyRecording()
    }

    private func ensureWindow() -> NSWindow {
        if let window {
            return window
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 510, height: 635),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "岚天翻译 · 设置"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()

        let hosting = NSHostingView(rootView: SettingsView(viewModel: viewModel))
        window.contentView = hosting
        self.window = window
        return window
    }
}

private struct SettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerSection
                apiSection
                shortcutAndPermissionsSection
                generalSection
            }
            .padding(20)
        }
        .frame(width: 510, height: 635)
    }

    private var headerSection: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.08, green: 0.45, blue: 0.96),
                                Color(red: 0.06, green: 0.67, blue: 0.86)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 42, height: 42)
                Image(systemName: "viewfinder")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("岚天翻译")
                    .font(.system(size: 16, weight: .semibold))
                Text("框选屏幕文字 → 离线秒级识别 → DeepSeek Flash 流式直译成中文")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var apiSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("API 密钥")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 6) {
                        Group {
                            if viewModel.revealKey {
                                TextField("粘贴你的 DeepSeek API Key (sk-...)", text: $viewModel.apiKey)
                            } else {
                                SecureField("粘贴你的 DeepSeek API Key (sk-...)", text: $viewModel.apiKey)
                            }
                        }
                        .textFieldStyle(.roundedBorder)

                        Button {
                            viewModel.revealKey.toggle()
                        } label: {
                            Image(systemName: viewModel.revealKey ? "eye.slash" : "eye")
                                .frame(width: 24)
                        }
                        .buttonStyle(.bordered)
                        .help(viewModel.revealKey ? "隐藏密钥" : "显示密钥")
                    }
                }

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("API 地址（Base URL）")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField("https://api.deepseek.com", text: $viewModel.baseURL)
                            .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text("模型名称")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField("deepseek-flash", text: $viewModel.model)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 155)
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        viewModel.testConnection()
                    } label: {
                        HStack(spacing: 5) {
                            if viewModel.isTestingConnection {
                                ProgressView().controlSize(.mini)
                            }
                            Text(viewModel.isTestingConnection ? "测试中…" : "测试连接")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(viewModel.isTestingConnection)

                    Button("恢复默认") {
                        viewModel.restoreDefaults()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)

                    Spacer()

                    if let feedback = viewModel.saveFeedback {
                        Text(feedback)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.green)
                    }

                    Button("保存配置") {
                        viewModel.save()
                    }
                    .buttonStyle(.borderedProminent)
                }

                if let testStatus = viewModel.testStatusText {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: viewModel.testSucceeded ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .foregroundStyle(viewModel.testSucceeded ? Color.green : Color.orange)
                            .font(.system(size: 12.5))
                        Text(testStatus)
                            .font(.system(size: 12))
                            .foregroundStyle(viewModel.testSucceeded ? Color.primary : Color.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        (viewModel.testSucceeded ? Color.green : Color.orange).opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 8)
                    )
                }
            }
            .padding(6)
        } label: {
            Label("DeepSeek Flash 接口", systemImage: "bolt.horizontal.fill")
                .font(.system(size: 12.5, weight: .semibold))
        }
    }

    private var shortcutAndPermissionsSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("框选翻译快捷键")
                        .font(.system(size: 13))
                    Spacer()

                    Button {
                        viewModel.toggleHotkeyRecording()
                    } label: {
                        Text(viewModel.isRecordingHotkey ? "请按下快捷键…" : viewModel.hotkey.displayString)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(viewModel.isRecordingHotkey ? Color.white : Color.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                viewModel.isRecordingHotkey
                                    ? Color.accentColor
                                    : Color.primary.opacity(0.07),
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(
                                        viewModel.isRecordingHotkey ? Color.accentColor : Color.primary.opacity(0.12),
                                        lineWidth: 1
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .help("点击修改快捷键")

                    if viewModel.hotkey != .default {
                        Button("恢复默认") {
                            viewModel.restoreDefaultHotkey()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    }

                    statusBadge(granted: viewModel.isHotkeyActive, okText: "已生效", warnText: "未激活")
                }

                if let hint = viewModel.hotkeyHint {
                    Text(hint)
                        .font(.system(size: 11))
                        .foregroundStyle(viewModel.isRecordingHotkey ? Color.accentColor : Color.secondary)
                }

                Divider()

                permissionRow(
                    title: "辅助功能权限",
                    subtitle: "用于监听「\(viewModel.hotkey.displayString)」全局快捷键",
                    granted: viewModel.isAccessibilityGranted
                ) {
                    PermissionsManager.requestAccessibilityPrompt()
                    PermissionsManager.openAccessibilitySettings()
                }

                permissionRow(
                    title: "录屏与系统录音权限",
                    subtitle: "用于冻结当前画面并裁切你框选的区域进行离线识别",
                    granted: viewModel.isScreenRecordingGranted
                ) {
                    PermissionsManager.requestScreenRecordingPrompt()
                    PermissionsManager.openScreenRecordingSettings()
                }

                HStack {
                    Spacer()
                    Button("刷新状态") {
                        viewModel.refreshSystemStatus()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(6)
        } label: {
            Label("快捷键与系统权限", systemImage: "keyboard")
                .font(.system(size: 12.5, weight: .semibold))
        }
    }

    private var generalSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("开机自动启动岚天翻译", isOn: Binding(
                    get: { viewModel.launchAtLogin },
                    set: { viewModel.updateLaunchAtLogin($0) }
                ))
                .font(.system(size: 13))

                if let notice = viewModel.launchAtLoginNotice {
                    Text(notice)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                }

                Toggle("结果弹窗默认展开 OCR 原文", isOn: Binding(
                    get: { viewModel.autoExpandSourceText },
                    set: {
                        viewModel.autoExpandSourceText = $0
                        viewModel.save()
                    }
                ))
                .font(.system(size: 13))

                Text("配置与密钥仅保存在本机（权限 600）：\(viewModel.configFilePath)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
            }
            .padding(6)
        } label: {
            Label("常规", systemImage: "slider.horizontal.3")
                .font(.system(size: 12.5, weight: .semibold))
        }
    }

    private func permissionRow(
        title: String,
        subtitle: String,
        granted: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            statusBadge(granted: granted, okText: "已授权", warnText: "需开启")
            if !granted {
                Button("前往开启", action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
    }

    private func statusBadge(granted: Bool, okText: String, warnText: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(granted ? Color.green : Color.orange)
                .frame(width: 6, height: 6)
            Text(granted ? okText : warnText)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(granted ? Color.green : Color.orange)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background((granted ? Color.green : Color.orange).opacity(0.1), in: Capsule())
    }
}
