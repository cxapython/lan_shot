import AppKit
import Carbon.HIToolbox

struct CaptureShortcut: Codable, Equatable {
    let code: UInt32
    let modifiers: UInt32
    let keyName: String

    static let presets = [
        Self(code: UInt32(kVK_ANSI_A), modifiers: UInt32(controlKey | shiftKey), keyName: "A"),
        Self(code: UInt32(kVK_ANSI_A), modifiers: UInt32(controlKey | cmdKey), keyName: "A"),
        Self(code: UInt32(kVK_ANSI_A), modifiers: UInt32(controlKey | optionKey), keyName: "A"),
    ]
    static let standard = presets[0]
    private static let modifierNames: [(NSEvent.ModifierFlags, UInt32, String)] = [
        (.control, UInt32(controlKey), "⌃"), (.option, UInt32(optionKey), "⌥"),
        (.shift, UInt32(shiftKey), "⇧"), (.command, UInt32(cmdKey), "⌘"),
    ]
    private static let modifierMask = modifierNames.reduce(UInt32(0)) { $0 | $1.1 }
    private static let requiredModifiers = UInt32(controlKey | optionKey | cmdKey)
    private static let specialKeys: [Int: String] = {
        var names = [kVK_Space: "空格", kVK_Return: "↩", kVK_ANSI_KeypadEnter: "数字键盘回车",
                     kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "Esc",
                     kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
                     kVK_Home: "Home", kVK_End: "End", kVK_PageUp: "Page Up", kVK_PageDown: "Page Down",
                     kVK_ANSI_KeypadDecimal: "数字键盘.", kVK_ANSI_KeypadPlus: "数字键盘+",
                     kVK_ANSI_KeypadMinus: "数字键盘−", kVK_ANSI_KeypadMultiply: "数字键盘×",
                     kVK_ANSI_KeypadDivide: "数字键盘÷", kVK_ANSI_KeypadEquals: "数字键盘="]
        let functionCodes = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                             kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        let keypadCodes = [kVK_ANSI_Keypad0, kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4,
                           kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9]
        for (i, code) in functionCodes.enumerated() { names[code] = "F\(i + 1)" }
        for (i, code) in keypadCodes.enumerated() { names[code] = "数字键盘\(i)" }
        return names
    }()

    var displayName: String {
        Self.modifierNames.filter { modifiers & $0.1 != 0 }.map { $0.2 }.joined() + keyName
    }
    var isValid: Bool {
        code <= UInt16.max && modifiers & ~Self.modifierMask == 0 && modifiers & Self.requiredModifiers != 0
            && !keyName.isEmpty && keyName.count <= 16
    }

    func matches(_ other: Self?) -> Bool { code == other?.code && modifiers == other?.modifiers }

    @MainActor
    static func record(_ event: NSEvent) -> Self? {
        guard event.type == .keyDown else { return nil }
        let flags = event.modifierFlags
        let modifiers = modifierNames.reduce(UInt32(0)) { flags.contains($1.0) ? $0 | $1.1 : $0 }
        guard modifiers & requiredModifiers != 0 else { return nil }
        let characters = [event.characters(byApplyingModifiers: []), event.charactersIgnoringModifiers]
        let printable = characters.compactMap { $0 }.first {
            !$0.isEmpty && $0.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .privateUse }
        }
        guard let name = specialKeys[Int(event.keyCode)] ?? printable?.uppercased() else { return nil }
        let shortcut = Self(code: UInt32(event.keyCode), modifiers: modifiers, keyName: name)
        return shortcut.isValid ? shortcut : nil
    }
}

@MainActor
final class CaptureShortcutSettings {
    private static let preferenceKey = "captureShortcut"
    private static let legacyKey = "captureHotKey"
    private let defaults: UserDefaults
    private let register: (CaptureShortcut) -> Bool
    private(set) var preferred: CaptureShortcut
    private(set) var active: CaptureShortcut?

    init(defaults: UserDefaults, register: @escaping (CaptureShortcut) -> Bool) {
        self.defaults = defaults
        self.register = register
        let legacyIndex = defaults.integer(forKey: Self.legacyKey)
        if let data = defaults.data(forKey: Self.preferenceKey),
           let saved = try? PropertyListDecoder().decode(CaptureShortcut.self, from: data), saved.isValid {
            preferred = saved
        } else if CaptureShortcut.presets.indices.contains(legacyIndex) {
            preferred = CaptureShortcut.presets[legacyIndex]
        } else {
            preferred = .standard
        }
    }

    func activate() {
        for shortcut in [preferred] + CaptureShortcut.presets.filter({ !$0.matches(preferred) }) {
            if apply(shortcut) { return }
        }
    }

    @discardableResult
    func select(_ shortcut: CaptureShortcut) -> Bool {
        guard shortcut.isValid, let data = try? PropertyListEncoder().encode(shortcut), apply(shortcut) else { return false }
        defaults.set(data, forKey: Self.preferenceKey)
        defaults.removeObject(forKey: Self.legacyKey)
        preferred = shortcut
        return true
    }

    func restoreDefault() -> Bool {
        guard apply(.standard) else { return false }
        defaults.removeObject(forKey: Self.preferenceKey)
        defaults.removeObject(forKey: Self.legacyKey)
        preferred = .standard
        return true
    }

    private func apply(_ shortcut: CaptureShortcut) -> Bool {
        guard shortcut.matches(active) || register(shortcut) else { return false }
        active = shortcut
        return true
    }
}
