import Foundation

public struct HotkeyShortcut: Codable, Equatable, Sendable {
    public enum ShiftMode: String, Codable, Equatable, Sendable {
        case none
        case any
        case leftOnly
        case rightOnly
    }

    public var keyCode: UInt16
    public var useCommand: Bool
    public var useControl: Bool
    public var useOption: Bool
    public var shiftMode: ShiftMode

    public static let `default` = HotkeyShortcut(
        keyCode: HotkeyMatcher.keyCodeQuote,
        useCommand: false,
        useControl: false,
        useOption: true,
        shiftMode: .rightOnly
    )

    public init(
        keyCode: UInt16,
        useCommand: Bool = false,
        useControl: Bool = false,
        useOption: Bool = false,
        shiftMode: ShiftMode = .none
    ) {
        self.keyCode = keyCode
        self.useCommand = useCommand
        self.useControl = useControl
        self.useOption = useOption
        self.shiftMode = shiftMode
    }

    /// Requires at least one primary modifier (Command, Option, or Control) so normal typing is never hijacked.
    public var isValid: Bool {
        guard !Self.modifierKeyCodes.contains(keyCode) else { return false }
        return useCommand || useOption || useControl
    }

    public var displayString: String {
        var parts: [String] = []
        if useControl { parts.append("⌃ Control") }
        if useOption { parts.append("⌥ Option") }
        switch shiftMode {
        case .none: break
        case .any: parts.append("⇧ Shift")
        case .leftOnly: parts.append("左⇧ Shift")
        case .rightOnly: parts.append("右⇧ Shift")
        }
        if useCommand { parts.append("⌘ Command") }
        parts.append(Self.keyDisplayName(for: keyCode))
        return parts.joined(separator: " + ")
    }

    public var shortDisplayString: String {
        var parts: [String] = []
        if useControl { parts.append("⌃") }
        if useOption { parts.append("⌥") }
        switch shiftMode {
        case .none: break
        case .any: parts.append("⇧")
        case .leftOnly: parts.append("左⇧")
        case .rightOnly: parts.append("右⇧")
        }
        if useCommand { parts.append("⌘") }
        parts.append(Self.keyDisplayName(for: keyCode))
        return parts.joined(separator: " ")
    }

    public static func fromRecordedKeyEvent(keyCode: UInt16, rawFlags: UInt64) -> HotkeyShortcut? {
        guard !modifierKeyCodes.contains(keyCode) else { return nil }

        let useCommand = (rawFlags & HotkeyMatcher.flagCommandMask) != 0
        let useControl = (rawFlags & HotkeyMatcher.flagControlMask) != 0
        let useOption = (rawFlags & HotkeyMatcher.flagAlternateMask) != 0
        let shiftDown = (rawFlags & HotkeyMatcher.flagShiftMask) != 0

        let shiftMode: ShiftMode
        if shiftDown {
            let rightShift = (rawFlags & HotkeyMatcher.deviceRightShiftMask) != 0
            let leftShift = (rawFlags & HotkeyMatcher.deviceLeftShiftMask) != 0
            if rightShift && !leftShift {
                shiftMode = .rightOnly
            } else {
                // Default Left Shift (or both/generic Shift) to `.any` for mainstream macOS ergonomics.
                shiftMode = .any
            }
        } else {
            shiftMode = .none
        }

        let candidate = HotkeyShortcut(
            keyCode: keyCode,
            useCommand: useCommand,
            useControl: useControl,
            useOption: useOption,
            shiftMode: shiftMode
        )
        return candidate.isValid ? candidate : nil
    }

    public static func keyDisplayName(for keyCode: UInt16) -> String {
        keyNames[keyCode] ?? "Key(\(keyCode))"
    }

    private static let modifierKeyCodes: Set<UInt16> = [
        0x36, // Right Command
        0x37, // Left Command
        0x38, // Left Shift
        0x39, // Caps Lock
        0x3A, // Left Option
        0x3B, // Left Control
        0x3C, // Right Shift
        0x3D, // Right Option
        0x3E, // Right Control
        0x3F  // Function
    ]

    private static let keyNames: [UInt16: String] = [
        0x00: "A", 0x01: "S", 0x02: "D", 0x03: "F", 0x04: "H", 0x05: "G",
        0x06: "Z", 0x07: "X", 0x08: "C", 0x09: "V", 0x0B: "B", 0x0C: "Q",
        0x0D: "W", 0x0E: "E", 0x0F: "R", 0x10: "Y", 0x11: "T",
        0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x16: "6", 0x17: "5",
        0x18: "=", 0x19: "9", 0x1A: "7", 0x1B: "-", 0x1C: "8", 0x1D: "0",
        0x1E: "]", 0x1F: "O", 0x20: "U", 0x21: "[", 0x22: "I", 0x23: "P",
        0x24: "↩", 0x25: "L", 0x26: "J", 0x27: "'", 0x28: "K", 0x29: ";",
        0x2A: "\\", 0x2B: ",", 0x2C: "/", 0x2D: "N", 0x2E: "M", 0x2F: ".",
        0x30: "Tab", 0x31: "Space", 0x32: "`", 0x33: "⌫",
        0x60: "F5", 0x61: "F6", 0x62: "F7", 0x63: "F3", 0x64: "F8",
        0x65: "F9", 0x67: "F11", 0x6D: "F10", 0x6F: "F12",
        0x76: "F4", 0x78: "F2", 0x7A: "F1",
        0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑"
    ]
}

/// Pure state-machine matcher for customizable macOS global hotkeys,
/// including precise Left/Right Shift discrimination.
public struct HotkeyMatcher: Sendable {
    // macOS virtual key codes (from Events.h)
    public static let keyCodeQuote: UInt16 = 0x27       // '\'' key
    public static let keyCodeSlash: UInt16 = 0x2C       // '/' key
    public static let keyCodeRightShift: UInt16 = 0x3C  // Right Shift
    public static let keyCodeLeftShift: UInt16 = 0x38   // Left Shift

    // Device-dependent modifier masks (from IOLLEvent.h)
    public static let deviceLeftShiftMask: UInt64 = 0x0000_0002
    public static let deviceRightShiftMask: UInt64 = 0x0000_0004

    // Standard CGEventFlags masks
    public static let flagShiftMask: UInt64 = 0x0002_0000
    public static let flagControlMask: UInt64 = 0x0004_0000
    public static let flagAlternateMask: UInt64 = 0x0008_0000
    public static let flagCommandMask: UInt64 = 0x0010_0000

    public var shortcut: HotkeyShortcut
    public private(set) var isRightShiftDown: Bool = false
    public private(set) var isLeftShiftDown: Bool = false

    public init(shortcut: HotkeyShortcut = .default) {
        self.shortcut = shortcut
    }

    public mutating func reset() {
        isRightShiftDown = false
        isLeftShiftDown = false
    }

    /// Updates internal modifier state on `flagsChanged` events.
    public mutating func handleFlagsChanged(keyCode: UInt16, rawFlags: UInt64) {
        let shiftActive = (rawFlags & Self.flagShiftMask) != 0
        if !shiftActive {
            isRightShiftDown = false
            isLeftShiftDown = false
            return
        }

        let rightShiftMaskPresent = (rawFlags & Self.deviceRightShiftMask) != 0
        let leftShiftMaskPresent = (rawFlags & Self.deviceLeftShiftMask) != 0

        if rightShiftMaskPresent || leftShiftMaskPresent {
            isRightShiftDown = rightShiftMaskPresent
            isLeftShiftDown = leftShiftMaskPresent
        } else if keyCode == Self.keyCodeRightShift {
            // Fallback for keyboards that emit keyCode 0x3C without device mask bits.
            isRightShiftDown = true
        } else if keyCode == Self.keyCodeLeftShift {
            isLeftShiftDown = true
        }
    }

    /// Returns `true` when the configured shortcut is pressed (without extra modifiers or key autorepeat).
    public mutating func matchesKeyDown(keyCode: UInt16, rawFlags: UInt64, isAutoRepeat: Bool) -> Bool {
        guard !isAutoRepeat else { return false }
        guard shortcut.isValid else { return false }
        guard keyCode == shortcut.keyCode else { return false }

        let optionDown = (rawFlags & Self.flagAlternateMask) != 0
        let commandDown = (rawFlags & Self.flagCommandMask) != 0
        let controlDown = (rawFlags & Self.flagControlMask) != 0
        let shiftDown = (rawFlags & Self.flagShiftMask) != 0

        guard optionDown == shortcut.useOption,
              commandDown == shortcut.useCommand,
              controlDown == shortcut.useControl else {
            return false
        }

        let rightShiftMaskPresent = (rawFlags & Self.deviceRightShiftMask) != 0
        let leftShiftMaskPresent = (rawFlags & Self.deviceLeftShiftMask) != 0

        switch shortcut.shiftMode {
        case .none:
            return !shiftDown

        case .any:
            return shiftDown

        case .rightOnly:
            guard shiftDown else { return false }
            if rightShiftMaskPresent {
                isRightShiftDown = true
                return true
            }
            if leftShiftMaskPresent {
                isRightShiftDown = false
                return false
            }
            return isRightShiftDown

        case .leftOnly:
            guard shiftDown else { return false }
            if leftShiftMaskPresent && !rightShiftMaskPresent {
                isLeftShiftDown = true
                return true
            }
            if rightShiftMaskPresent {
                isLeftShiftDown = false
                return false
            }
            return isLeftShiftDown
        }
    }
}
