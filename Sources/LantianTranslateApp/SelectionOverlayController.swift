import AppKit
import CoreGraphics
import Foundation
import LantianTranslateCore

struct SelectionConfirmation {
    let croppedImage: CGImage
    let anchorScreenRect: CGRect
    let screen: NSScreen
}

@MainActor
final class SelectionOverlayController {
    private var windows: [SelectionOverlayWindow] = []
    private var canvases: [SelectionCanvasView] = []
    private var activeCanvas: SelectionCanvasView?

    var isPresenting: Bool {
        !windows.isEmpty
    }

    func present(
        capturedScreens: [CapturedScreen],
        onConfirm: @escaping (SelectionConfirmation) -> Void,
        onCancel: @escaping () -> Void
    ) {
        dismiss()
        guard !capturedScreens.isEmpty else {
            onCancel()
            return
        }

        let mouseLocation = NSEvent.mouseLocation
        var keyWindowCandidate: SelectionOverlayWindow?

        for captured in capturedScreens {
            let window = SelectionOverlayWindow(screen: captured.screen)
            let containerBounds = NSRect(origin: .zero, size: captured.screen.frame.size)
            let container = NSView(frame: containerBounds)
            container.wantsLayer = true

            // Static GPU-backed frozen screenshot layer (drawn once, never repainted during drag).
            let bgView = NSView(frame: containerBounds)
            bgView.wantsLayer = true
            bgView.layer?.contents = captured.image
            bgView.layer?.contentsGravity = .resize
            bgView.autoresizingMask = [.width, .height]
            container.addSubview(bgView)

            let canvas = SelectionCanvasView(
                frame: containerBounds,
                capturedScreen: captured
            )
            canvas.autoresizingMask = [.width, .height]

            canvas.onDidStartNewSelection = { [weak self, weak canvas] in
                guard let self, let canvas else { return }
                self.clearOtherSelections(except: canvas)
                self.activeCanvas = canvas
                canvas.window?.makeKey()
            }

            canvas.onConfirmSelection = { [weak self] selectionInView in
                guard let self else { return }
                guard let cropRect = GeometryHelpers.imageCropRect(
                    selectionInView: selectionInView,
                    viewBounds: canvas.bounds,
                    imageWidth: captured.image.width,
                    imageHeight: captured.image.height
                ),
                let croppedRaw = captured.image.cropping(to: cropRect) else {
                    NSSound.beep()
                    return
                }
                let cropped = materializeBitmapCopy(of: croppedRaw) ?? croppedRaw

                let anchorInScreen = CGRect(
                    x: captured.screen.frame.origin.x + selectionInView.origin.x,
                    y: captured.screen.frame.origin.y + selectionInView.origin.y,
                    width: selectionInView.width,
                    height: selectionInView.height
                )

                self.dismiss()
                onConfirm(
                    SelectionConfirmation(
                        croppedImage: cropped,
                        anchorScreenRect: anchorInScreen,
                        screen: captured.screen
                    )
                )
            }

            canvas.onCancel = { [weak self] in
                self?.dismiss()
                onCancel()
            }

            container.addSubview(canvas)
            window.contentView = container
            window.orderFrontRegardless()
            windows.append(window)
            canvases.append(canvas)

            if captured.screen.frame.contains(mouseLocation) {
                keyWindowCandidate = window
                activeCanvas = canvas
            }
        }

        NSApp.activate(ignoringOtherApps: true)
        (keyWindowCandidate ?? windows.first)?.makeKeyAndOrderFront(nil)
        if let targetCanvas = activeCanvas ?? canvases.first {
            targetCanvas.window?.makeFirstResponder(targetCanvas)
        }
    }

    func dismiss() {
        for window in windows {
            window.orderOut(nil)
            window.contentView?.subviews.forEach { $0.layer?.contents = nil }
            window.contentView = nil
        }
        windows.removeAll()
        canvases.removeAll()
        activeCanvas = nil
        NSCursor.arrow.set()
    }

    private func clearOtherSelections(except active: SelectionCanvasView) {
        for canvas in canvases where canvas !== active {
            canvas.clearSelection()
        }
    }

    /// Copies the cropped region into a standalone compact bitmap CGImage so Vision does not retain
    /// or traverse the full-screen IOSurface backing store.
    private func materializeBitmapCopy(of image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }
}

// MARK: - Overlay Window

private final class SelectionOverlayWindow: NSPanel {
    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        setFrame(screen.frame, display: true)
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 1)
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        hidesOnDeactivate = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: - Interactive Selection Canvas

private final class SelectionCanvasView: NSView {
    private enum Handle: CaseIterable {
        case topLeft, top, topRight
        case left, right
        case bottomLeft, bottom, bottomRight
    }

    private enum DragMode {
        case none
        case creating(anchor: CGPoint)
        case moving(lastPoint: CGPoint)
        case resizing(handle: Handle, fixedAnchor: CGPoint, originalRect: CGRect)
    }

    let capturedScreen: CapturedScreen
    var onDidStartNewSelection: (() -> Void)?
    var onConfirmSelection: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?

    private var selectionRect: CGRect?
    private var dragMode: DragMode = .none
    private let toolbarView = SelectionToolbarView()
    private var trackingArea: NSTrackingArea?

    private let minSelectionSize: CGFloat = 10
    private let handleHitRadius: CGFloat = 9
    private let handleVisualDiameter: CGFloat = 8

    init(frame frameRect: NSRect, capturedScreen: CapturedScreen) {
        self.capturedScreen = capturedScreen
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        setupToolbar()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    private func setupToolbar() {
        toolbarView.isHidden = true
        toolbarView.onTranslate = { [weak self] in
            self?.confirmIfReady()
        }
        toolbarView.onReselect = { [weak self] in
            self?.clearSelection()
        }
        toolbarView.onCancel = { [weak self] in
            self?.onCancel?()
        }
        addSubview(toolbarView)
    }

    func clearSelection() {
        selectionRect = nil
        dragMode = .none
        toolbarView.isHidden = true
        updateCursor(at: convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil))
        needsDisplay = true
    }

    private func confirmIfReady() {
        guard let rect = selectionRect, rect.width >= minSelectionSize, rect.height >= minSelectionSize else {
            return
        }
        onConfirmSelection?(rect)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        NSCursor.crosshair.set()
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: // Escape
            onCancel?()
        case 36, 76, 49: // Return, Enter, Space
            if selectionRect != nil {
                confirmIfReady()
            }
        default:
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    // MARK: - Mouse Events

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        updateCursor(at: point)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = clampToBounds(convert(event.locationInWindow, from: nil))

        // Do not intercept clicks inside the floating action bar.
        if !toolbarView.isHidden && toolbarView.frame.contains(point) {
            return
        }

        if let rect = selectionRect {
            if let handle = hitHandle(at: point, in: rect) {
                toolbarView.isHidden = true
                let anchor = oppositePoint(for: handle, in: rect)
                dragMode = .resizing(handle: handle, fixedAnchor: anchor, originalRect: rect)
                needsDisplay = true
                return
            }

            if rect.contains(point) {
                if event.clickCount == 2 {
                    confirmIfReady()
                    return
                }
                toolbarView.isHidden = true
                dragMode = .moving(lastPoint: point)
                NSCursor.closedHand.set()
                needsDisplay = true
                return
            }
        }

        // Start a brand-new selection.
        onDidStartNewSelection?()
        toolbarView.isHidden = true
        selectionRect = CGRect(origin: point, size: .zero)
        dragMode = .creating(anchor: point)
        NSCursor.crosshair.set()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = clampToBounds(convert(event.locationInWindow, from: nil))

        switch dragMode {
        case .none:
            return

        case .creating(let anchor):
            selectionRect = GeometryHelpers.normalizedRect(from: anchor, to: point).intersection(bounds)
            needsDisplay = true

        case .moving(let lastPoint):
            guard var rect = selectionRect else { return }
            let dx = point.x - lastPoint.x
            let dy = point.y - lastPoint.y
            rect.origin.x = min(max(bounds.minX, rect.origin.x + dx), bounds.maxX - rect.width)
            rect.origin.y = min(max(bounds.minY, rect.origin.y + dy), bounds.maxY - rect.height)
            selectionRect = rect
            dragMode = .moving(lastPoint: point)
            needsDisplay = true

        case .resizing(let handle, let anchor, let originalRect):
            let updated: CGRect
            switch handle {
            case .topLeft, .topRight, .bottomLeft, .bottomRight:
                updated = GeometryHelpers.normalizedRect(from: anchor, to: point)
            case .left, .right:
                let minX = min(anchor.x, point.x)
                let maxX = max(anchor.x, point.x)
                updated = CGRect(x: minX, y: originalRect.minY, width: maxX - minX, height: originalRect.height)
            case .top, .bottom:
                let minY = min(anchor.y, point.y)
                let maxY = max(anchor.y, point.y)
                updated = CGRect(x: originalRect.minX, y: minY, width: originalRect.width, height: maxY - minY)
            }
            selectionRect = updated.intersection(bounds)
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let point = clampToBounds(convert(event.locationInWindow, from: nil))

        switch dragMode {
        case .none:
            return
        case .creating, .moving, .resizing:
            dragMode = .none
            if let rect = selectionRect, rect.width >= minSelectionSize, rect.height >= minSelectionSize {
                positionToolbar(for: rect)
                toolbarView.isHidden = false
            } else {
                selectionRect = nil
                toolbarView.isHidden = true
            }
            updateCursor(at: point)
            needsDisplay = true
        }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // Frozen screenshot is rendered once on `backgroundLayer` (GPU-composited at 120Hz).
        // 1. Dimming mask with crisp selection cutout
        ctx.saveGState()
        let overlayPath = CGMutablePath()
        overlayPath.addRect(bounds)
        if let rect = selectionRect, rect.width > 0.5, rect.height > 0.5 {
            overlayPath.addRect(rect)
        }
        ctx.addPath(overlayPath)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.34).cgColor)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        // 3. Top instruction hint when no selection yet
        if selectionRect == nil {
            drawTopHintPill(in: ctx)
            return
        }

        guard let rect = selectionRect, rect.width > 1, rect.height > 1 else {
            return
        }

        // 4. Dual-tone selection border (visible on both light and dark screens)
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.75).cgColor)
        ctx.setLineWidth(2.5)
        ctx.stroke(rect.insetBy(dx: -0.5, dy: -0.5))

        ctx.setStrokeColor(NSColor(calibratedRed: 0.04, green: 0.52, blue: 1.0, alpha: 1.0).cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(rect)
        ctx.restoreGState()

        // 5. Dimension badge
        drawDimensionBadge(for: rect)

        // 6. Eight resize handles once selection stops
        if case .none = dragMode {
            drawHandles(for: rect, in: ctx)
        }
    }

    private func drawTopHintPill(in ctx: CGContext) {
        let text = "拖动框选要翻译的内容 · 选完可微调并点击翻译 · Esc 取消"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.95)
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let textSize = attributed.size()
        let padX: CGFloat = 18
        let padY: CGFloat = 9
        let pillWidth = textSize.width + padX * 2
        let pillHeight = textSize.height + padY * 2
        let pillRect = CGRect(
            x: bounds.midX - pillWidth * 0.5,
            y: bounds.maxY - pillHeight - 54,
            width: pillWidth,
            height: pillHeight
        )

        ctx.saveGState()
        let path = CGPath(roundedRect: pillRect, cornerWidth: pillHeight * 0.5, cornerHeight: pillHeight * 0.5, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(NSColor(calibratedWhite: 0.08, alpha: 0.78).cgColor)
        ctx.fillPath()

        ctx.addPath(path)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.18).cgColor)
        ctx.setLineWidth(1)
        ctx.strokePath()
        ctx.restoreGState()

        attributed.draw(at: CGPoint(x: pillRect.minX + padX, y: pillRect.minY + padY))
    }

    private func drawDimensionBadge(for rect: CGRect) {
        let scale = capturedScreen.screen.backingScaleFactor
        let w = Int((rect.width * scale).rounded())
        let h = Int((rect.height * scale).rounded())
        let label = "\(w) × \(h)"

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.95)
        ]
        let attributed = NSAttributedString(string: label, attributes: attrs)
        let size = attributed.size()
        let padX: CGFloat = 8
        let padY: CGFloat = 3
        let badgeW = size.width + padX * 2
        let badgeH = size.height + padY * 2

        let badgeY: CGFloat
        if rect.maxY + 6 + badgeH <= bounds.maxY - 6 {
            badgeY = rect.maxY + 6
        } else {
            badgeY = max(bounds.minY + 6, rect.maxY - badgeH - 6)
        }
        let badgeX = min(max(bounds.minX + 6, rect.minX), bounds.maxX - badgeW - 6)
        let badgeRect = CGRect(x: badgeX, y: badgeY, width: badgeW, height: badgeH)

        let path = NSBezierPath(roundedRect: badgeRect, xRadius: 5, yRadius: 5)
        NSColor(calibratedWhite: 0.08, alpha: 0.78).setFill()
        path.fill()

        attributed.draw(at: CGPoint(x: badgeRect.minX + padX, y: badgeRect.minY + padY))
    }

    private func drawHandles(for rect: CGRect, in ctx: CGContext) {
        let accent = NSColor(calibratedRed: 0.04, green: 0.52, blue: 1.0, alpha: 1.0).cgColor
        for handle in Handle.allCases {
            let center = point(for: handle, in: rect)
            let handleRect = CGRect(
                x: center.x - handleVisualDiameter * 0.5,
                y: center.y - handleVisualDiameter * 0.5,
                width: handleVisualDiameter,
                height: handleVisualDiameter
            )
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 2, color: NSColor.black.withAlphaComponent(0.35).cgColor)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: handleRect)
            ctx.restoreGState()

            ctx.saveGState()
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: handleRect)
            ctx.restoreGState()
        }
    }

    // MARK: - Helpers

    private func positionToolbar(for rect: CGRect) {
        let size = toolbarView.intrinsicContentSize
        let frame = GeometryHelpers.toolbarFrame(for: rect, toolbarSize: size, in: bounds, margin: 10)
        toolbarView.frame = frame
    }

    private func clampToBounds(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(bounds.minX, point.x), bounds.maxX),
            y: min(max(bounds.minY, point.y), bounds.maxY)
        )
    }

    private func point(for handle: Handle, in rect: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: rect.minX, y: rect.maxY)
        case .top: return CGPoint(x: rect.midX, y: rect.maxY)
        case .topRight: return CGPoint(x: rect.maxX, y: rect.maxY)
        case .left: return CGPoint(x: rect.minX, y: rect.midY)
        case .right: return CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomLeft: return CGPoint(x: rect.minX, y: rect.minY)
        case .bottom: return CGPoint(x: rect.midX, y: rect.minY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.minY)
        }
    }

    private func oppositePoint(for handle: Handle, in rect: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: rect.maxX, y: rect.minY)
        case .top: return CGPoint(x: rect.midX, y: rect.minY)
        case .topRight: return CGPoint(x: rect.minX, y: rect.minY)
        case .left: return CGPoint(x: rect.maxX, y: rect.midY)
        case .right: return CGPoint(x: rect.minX, y: rect.midY)
        case .bottomLeft: return CGPoint(x: rect.maxX, y: rect.maxY)
        case .bottom: return CGPoint(x: rect.midX, y: rect.maxY)
        case .bottomRight: return CGPoint(x: rect.minX, y: rect.maxY)
        }
    }

    private func hitHandle(at point: CGPoint, in rect: CGRect) -> Handle? {
        for handle in Handle.allCases {
            let center = self.point(for: handle, in: rect)
            let dist = hypot(point.x - center.x, point.y - center.y)
            if dist <= handleHitRadius {
                return handle
            }
        }
        return nil
    }

    private func updateCursor(at point: CGPoint) {
        if !toolbarView.isHidden && toolbarView.frame.contains(point) {
            NSCursor.arrow.set()
            return
        }

        guard let rect = selectionRect else {
            NSCursor.crosshair.set()
            return
        }

        if let handle = hitHandle(at: point, in: rect) {
            switch handle {
            case .left, .right:
                NSCursor.resizeLeftRight.set()
            case .top, .bottom:
                NSCursor.resizeUpDown.set()
            case .topLeft:
                if #available(macOS 15.0, *) {
                    NSCursor.frameResize(position: .topLeft, directions: .all).set()
                } else {
                    NSCursor.crosshair.set()
                }
            case .bottomRight:
                if #available(macOS 15.0, *) {
                    NSCursor.frameResize(position: .bottomRight, directions: .all).set()
                } else {
                    NSCursor.crosshair.set()
                }
            case .topRight:
                if #available(macOS 15.0, *) {
                    NSCursor.frameResize(position: .topRight, directions: .all).set()
                } else {
                    NSCursor.crosshair.set()
                }
            case .bottomLeft:
                if #available(macOS 15.0, *) {
                    NSCursor.frameResize(position: .bottomLeft, directions: .all).set()
                } else {
                    NSCursor.crosshair.set()
                }
            }
            return
        }

        if rect.contains(point) {
            NSCursor.openHand.set()
        } else {
            NSCursor.crosshair.set()
        }
    }
}

// MARK: - Floating Action Bar

private final class SelectionToolbarView: NSView {
    var onTranslate: (() -> Void)?
    var onReselect: (() -> Void)?
    var onCancel: (() -> Void)?

    private let backgroundEffect = NSVisualEffectView()
    private let reselectButton = ToolbarPillButton(title: "重选", systemSymbol: "arrow.counterclockwise", isPrimary: false)
    private let cancelButton = ToolbarPillButton(title: "取消", systemSymbol: "xmark", isPrimary: false)
    private let translateButton = ToolbarPillButton(title: "翻译 ↵", systemSymbol: "sparkles", isPrimary: true)

    override var intrinsicContentSize: NSSize {
        NSSize(width: 246, height: 40)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        backgroundEffect.material = .hudWindow
        backgroundEffect.blendingMode = .withinWindow
        backgroundEffect.state = .active
        backgroundEffect.wantsLayer = true
        backgroundEffect.layer?.cornerRadius = 11
        backgroundEffect.layer?.masksToBounds = true
        backgroundEffect.layer?.borderWidth = 1
        backgroundEffect.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        backgroundEffect.appearance = NSAppearance(named: .darkAqua)
        backgroundEffect.translatesAutoresizingMaskIntoConstraints = false
        addSubview(backgroundEffect)

        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.32
        layer?.shadowRadius = 10
        layer?.shadowOffset = CGSize(width: 0, height: -4)

        reselectButton.target = self
        reselectButton.action = #selector(didClickReselect)

        cancelButton.target = self
        cancelButton.action = #selector(didClickCancel)

        translateButton.target = self
        translateButton.action = #selector(didClickTranslate)

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.16).cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.heightAnchor.constraint(equalToConstant: 18)
        ])

        let stack = NSStackView(views: [reselectButton, cancelButton, divider, translateButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        backgroundEffect.addSubview(stack)

        NSLayoutConstraint.activate([
            backgroundEffect.leadingAnchor.constraint(equalTo: leadingAnchor),
            backgroundEffect.trailingAnchor.constraint(equalTo: trailingAnchor),
            backgroundEffect.topAnchor.constraint(equalTo: topAnchor),
            backgroundEffect.bottomAnchor.constraint(equalTo: bottomAnchor),

            stack.leadingAnchor.constraint(equalTo: backgroundEffect.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: backgroundEffect.trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: backgroundEffect.centerYAnchor)
        ])
    }

    @objc private func didClickTranslate() {
        onTranslate?()
    }

    @objc private func didClickReselect() {
        onReselect?()
    }

    @objc private func didClickCancel() {
        onCancel?()
    }
}

private final class ToolbarPillButton: NSButton {
    private let isPrimaryStyle: Bool
    private var isHovered = false
    private var tracking: NSTrackingArea?

    init(title: String, systemSymbol: String, isPrimary: Bool) {
        self.isPrimaryStyle = isPrimary
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 7
        font = NSFont.systemFont(ofSize: 12.5, weight: isPrimary ? .semibold : .medium)
        contentTintColor = isPrimary ? .white : NSColor.white.withAlphaComponent(0.92)
        if let symbolImage = NSImage(systemSymbolName: systemSymbol, accessibilityDescription: title) {
            let config = NSImage.SymbolConfiguration(pointSize: 11.5, weight: isPrimary ? .semibold : .medium)
            image = symbolImage.withSymbolConfiguration(config)
            imagePosition = .imageLeading
            imageHugsTitle = true
        }
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            widthAnchor.constraint(greaterThanOrEqualToConstant: isPrimary ? 82 : 62)
        ])
        refreshStyle()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        NSCursor.pointingHand.set()
        refreshStyle()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshStyle()
    }

    private func refreshStyle() {
        let color: NSColor
        if isPrimaryStyle {
            color = isHovered
                ? NSColor(calibratedRed: 0.12, green: 0.58, blue: 1.0, alpha: 1.0)
                : NSColor(calibratedRed: 0.04, green: 0.50, blue: 0.98, alpha: 1.0)
        } else {
            color = isHovered
                ? NSColor.white.withAlphaComponent(0.16)
                : NSColor.clear
        }
        layer?.backgroundColor = color.cgColor
    }
}
