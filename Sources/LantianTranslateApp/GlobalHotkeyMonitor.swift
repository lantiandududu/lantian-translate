import ApplicationServices
import CoreGraphics
import Foundation
import LantianTranslateCore

/// Listens globally for the user's configured shortcut using a CGEventTap on the main run loop.
/// Automatically re-enables itself if macOS temporarily disables the tap on timeout.
final class GlobalHotkeyMonitor {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var matcher: HotkeyMatcher
    private let onTrigger: () -> Void

    var isSuspended: Bool = false

    var isRunning: Bool {
        eventTap != nil
    }

    init(shortcut: HotkeyShortcut = .default, onTrigger: @escaping () -> Void) {
        self.matcher = HotkeyMatcher(shortcut: shortcut)
        self.onTrigger = onTrigger
    }

    func updateShortcut(_ shortcut: HotkeyShortcut) {
        matcher.shortcut = shortcut
        matcher.reset()
    }

    deinit {
        stop()
    }

    @discardableResult
    func start() -> Bool {
        if eventTap != nil {
            return true
        }
        guard PermissionsManager.isAccessibilityGranted() else {
            return false
        }

        let mask =
            (CGEventMask(1) << CGEventType.keyDown.rawValue) |
            (CGEventMask(1) << CGEventType.flagsChanged.rawValue)

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else {
                    return Unmanaged.passUnretained(event)
                }
                let monitor = Unmanaged<GlobalHotkeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
                return monitor.handleEvent(type: type, event: event)
            },
            userInfo: userInfo
        ) else {
            return false
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }

        self.eventTap = tap
        self.runLoopSource = source
        self.matcher.reset()

        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        matcher.reset()
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            matcher.reset()
            return Unmanaged.passUnretained(event)
        }

        if isSuspended {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let rawFlags = event.flags.rawValue

        switch type {
        case .flagsChanged:
            matcher.handleFlagsChanged(keyCode: keyCode, rawFlags: rawFlags)
            return Unmanaged.passUnretained(event)

        case .keyDown:
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if matcher.matchesKeyDown(keyCode: keyCode, rawFlags: rawFlags, isAutoRepeat: isRepeat) {
                DispatchQueue.main.async { [weak self] in
                    self?.onTrigger()
                }
                // Consume event so '/' / '¿' is not typed into the active application.
                return nil
            }
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }
}
