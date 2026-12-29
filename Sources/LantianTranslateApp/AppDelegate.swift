import AppKit
import Foundation
import LantianTranslateCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let configStore = ConfigStore()
    private let deepSeekClient = DeepSeekClient()
    private let selectionController = SelectionOverlayController()
    private let resultController = ResultWindowController()
    private lazy var settingsController = SettingsWindowController(configStore: configStore, client: deepSeekClient)

    private var statusItem: NSStatusItem?
    private var captureMenuItem: NSMenuItem?
    private var hotkeyStatusMenuItem: NSMenuItem?
    private var hotkeyMonitor: GlobalHotkeyMonitor?
    private var permissionPollTimer: Timer?

    private var currentConfig: AppConfig = AppConfig()
    private var activeOCRTask: Task<Void, Never>?
    private var activeTranslationTask: Task<Void, Never>?
    private var activeTranslationStartTime: Date?
    private var isCapturing: Bool = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        currentConfig = configStore.load()

        setupMainMenu()
        setupStatusBar()
        wireCallbacks()
        startHotkeyMonitorOrPoll()
        OCRService.warmUp()

        // First-launch convenience: open Settings if API key is missing or permissions need setup.
        if !currentConfig.hasAPIKey || !PermissionsManager.isAccessibilityGranted() || !PermissionsManager.isScreenRecordingGranted() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.settingsController.show()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsController.show()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        cancelAllWork()
        permissionPollTimer?.invalidate()
        hotkeyMonitor?.stop()
        selectionController.dismiss()
    }

    private func cancelAllWork() {
        activeOCRTask?.cancel()
        activeOCRTask = nil
        activeTranslationTask?.cancel()
        activeTranslationTask = nil
    }

    // MARK: - Setup

    /// Ensures Cmd+C / Cmd+V / Cmd+X / Cmd+A / Cmd+Z work smoothly in LSUIElement accessory windows.
    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出岚天翻译", action: #selector(quitApp), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let symbol = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "岚天翻译")
            symbol?.isTemplate = true
            button.image = symbol
            button.toolTip = "岚天翻译 (\(currentConfig.hotkey.shortDisplayString))"
        }

        let menu = NSMenu()

        let captureItem = NSMenuItem(
            title: "框选翻译  (\(currentConfig.hotkey.shortDisplayString))",
            action: #selector(triggerSelectionFromMenu),
            keyEquivalent: ""
        )
        captureItem.target = self
        captureMenuItem = captureItem
        menu.addItem(captureItem)

        menu.addItem(.separator())

        let statusLine = NSMenuItem(title: "快捷键状态：检测中…", action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        hotkeyStatusMenuItem = statusLine
        menu.addItem(statusLine)

        let settingsItem = NSMenuItem(title: "设置与权限…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出岚天翻译", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        statusItem = item
    }

    private func wireCallbacks() {
        settingsController.viewModel.onConfigSaved = { [weak self] updated in
            guard let self else { return }
            self.currentConfig = updated
            self.hotkeyMonitor?.updateShortcut(updated.hotkey)
            self.resultController.model.hotkeyDisplay = updated.hotkey.shortDisplayString
            self.refreshHotkeyLabels()
        }
        settingsController.viewModel.onRefreshHotkey = { [weak self] in
            guard let self else { return false }
            return self.tryActivateHotkeyMonitor()
        }
        settingsController.viewModel.onRecordingStateChanged = { [weak self] recording in
            self?.hotkeyMonitor?.isSuspended = recording
        }
        resultController.model.hotkeyDisplay = currentConfig.hotkey.shortDisplayString

        resultController.model.onStop = { [weak self] in
            guard let self else { return }
            let wasTranslating = self.activeTranslationTask != nil || self.activeOCRTask != nil
            self.cancelAllWork()
            guard wasTranslating else { return }

            let model = self.resultController.model
            if case .translating = model.phase {
                if !model.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let elapsed = self.activeTranslationStartTime.map { Date().timeIntervalSince($0) } ?? 0
                    model.phase = .completed(elapsedSeconds: elapsed)
                } else {
                    model.phase = .failed("已手动停止翻译。")
                }
            }
        }
        resultController.model.onRetry = { [weak self] in
            guard let self else { return }
            let source = self.resultController.model.sourceText
            guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            self.startTranslation(for: source)
        }
        resultController.model.onRetranslateEditedSource = { [weak self] edited in
            self?.startTranslation(for: edited)
        }
        resultController.model.onReselect = { [weak self] in
            self?.beginScreenSelection()
        }
        resultController.model.onOpenSettings = { [weak self] in
            self?.settingsController.show()
        }
    }

    // MARK: - Global Hotkey Lifecycle

    private func startHotkeyMonitorOrPoll() {
        let monitor = GlobalHotkeyMonitor(shortcut: currentConfig.hotkey) { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleHotkeyTrigger()
            }
        }
        self.hotkeyMonitor = monitor

        if !tryActivateHotkeyMonitor() {
            permissionPollTimer?.invalidate()
            permissionPollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.tryActivateHotkeyMonitor() {
                        self.permissionPollTimer?.invalidate()
                        self.permissionPollTimer = nil
                    }
                }
            }
        }
    }

    @discardableResult
    private func tryActivateHotkeyMonitor() -> Bool {
        guard let monitor = hotkeyMonitor else { return false }
        let active = monitor.isRunning || monitor.start()
        refreshHotkeyLabels(isActive: active)
        return active
    }

    private func refreshHotkeyLabels(isActive: Bool? = nil) {
        let active = isActive ?? (hotkeyMonitor?.isRunning ?? false)
        let short = currentConfig.hotkey.shortDisplayString
        statusItem?.button?.toolTip = "岚天翻译 (\(short))"
        captureMenuItem?.title = "框选翻译  (\(short))"
        hotkeyStatusMenuItem?.title = active
            ? "快捷键：已就绪 (\(short))"
            : "快捷键：需开启「辅助功能」权限"
    }

    private func handleHotkeyTrigger() {
        if selectionController.isPresenting {
            selectionController.dismiss()
            return
        }
        beginScreenSelection()
    }

    // MARK: - Screen Selection -> OCR -> Streaming Translation

    private func beginScreenSelection() {
        guard !isCapturing else { return }
        isCapturing = true

        // Hide previous result card briefly so it never covers screen text.
        resultController.hide()

        Task { [weak self] in
            guard let self else { return }
            defer { self.isCapturing = false }

            // Let window hide settle for one frame so the screenshot is clean.
            try? await Task.sleep(nanoseconds: 45_000_000)

            do {
                let captured = try await ScreenCaptureService.captureAllScreens()
                self.selectionController.present(
                    capturedScreens: captured,
                    onConfirm: { [weak self] confirmation in
                        self?.handleSelectionConfirmed(confirmation)
                    },
                    onCancel: {}
                )
            } catch let captureError as ScreenCaptureError where captureError.isPermissionDenied {
                self.presentPermissionGuideAlert()
            } catch {
                self.presentSimpleErrorAlert(title: "无法截取屏幕", message: error.localizedDescription)
            }
        }
    }

    private func handleSelectionConfirmed(_ confirmation: SelectionConfirmation) {
        cancelAllWork()
        currentConfig = configStore.load()

        let model = resultController.model
        model.resetForRecognition(
            model: currentConfig.effectiveModel,
            autoExpandSource: currentConfig.autoExpandSourceText
        )
        resultController.show(near: confirmation.anchorScreenRect, on: confirmation.screen)

        let image = confirmation.croppedImage
        let ocrStart = Date()
        activeOCRTask = Task { [weak self] in
            guard let self else { return }
            do {
                let recognized = try await OCRService.recognizeText(in: image)
                try Task.checkCancellation()
                self.activeOCRTask = nil
                model.ocrElapsedSeconds = Date().timeIntervalSince(ocrStart)
                model.sourceText = recognized

                guard self.currentConfig.hasAPIKey else {
                    model.phase = .needsAPIKey
                    return
                }
                self.startTranslation(for: recognized)
            } catch is CancellationError {
                self.activeOCRTask = nil
                return
            } catch {
                self.activeOCRTask = nil
                model.phase = .failed(error.localizedDescription)
            }
        }
    }

    private func startTranslation(for sourceText: String) {
        activeTranslationTask?.cancel()
        activeTranslationTask = nil
        currentConfig = configStore.load()

        let model = resultController.model
        model.modelLabel = currentConfig.effectiveModel
        model.translatedText = ""

        guard currentConfig.hasAPIKey else {
            model.phase = .needsAPIKey
            return
        }

        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            model.phase = .failed(TranslationError.emptyInput.localizedDescription)
            return
        }

        model.phase = .translating
        let config = currentConfig
        let client = deepSeekClient
        let startTime = Date()
        activeTranslationStartTime = startTime

        activeTranslationTask = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await client.streamTranslate(text: trimmed, config: config) { fragment in
                    await MainActor.run {
                        model.translatedText += fragment
                    }
                }
                try Task.checkCancellation()
                let elapsed = Date().timeIntervalSince(startTime)
                model.phase = .completed(elapsedSeconds: elapsed)
                self.activeTranslationTask = nil
            } catch let error as TranslationError where error == .cancelled {
                self.finishCancelledTranslation(model: model, startTime: startTime)
            } catch is CancellationError {
                self.finishCancelledTranslation(model: model, startTime: startTime)
            } catch {
                model.phase = .failed(error.localizedDescription)
                self.activeTranslationTask = nil
            }
        }
    }

    private func finishCancelledTranslation(model: TranslationSessionModel, startTime: Date) {
        if case .translating = model.phase {
            if !model.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                model.phase = .completed(elapsedSeconds: Date().timeIntervalSince(startTime))
            } else {
                model.phase = .failed("已手动停止翻译。")
            }
        }
        activeTranslationTask = nil
    }

    // MARK: - Alerts & Actions

    private func presentPermissionGuideAlert() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "需要开启「录屏与系统录音」权限"
        alert.informativeText = "岚天翻译需要录屏权限才能截取你框选的区域进行离线文字识别。勾选后如未立即生效，可重启一次岚天翻译。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            PermissionsManager.openScreenRecordingSettings()
        }
    }

    private func presentSimpleErrorAlert(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    @objc private func triggerSelectionFromMenu() {
        beginScreenSelection()
    }

    @objc private func openSettings() {
        settingsController.show()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

private extension ScreenCaptureError {
    var isPermissionDenied: Bool {
        if case .permissionDenied = self { return true }
        return false
    }
}
