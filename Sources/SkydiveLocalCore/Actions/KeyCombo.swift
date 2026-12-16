import CoreGraphics

/// A parsed shortcut such as "cmd+shift+t": one key code plus modifier flags.
public struct KeyCombo: Equatable, Sendable {
    public var keyCode: CGKeyCode
    public var flags: CGEventFlags

    public static func == (a: KeyCombo, b: KeyCombo) -> Bool {
        a.keyCode == b.keyCode && a.flags.rawValue == b.flags.rawValue
    }

    /// Normalised text form, used by the safety rules ("cmd+delete").
    public let normalized: String

    public static func parse(_ text: String) -> KeyCombo? {
        let parts = text.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .split(whereSeparator: { $0 == "+" || $0 == "-" })
            .map(String.init)
        guard !parts.isEmpty else { return nil }
        var flags = CGEventFlags()
        var mods: [String] = []
        var keyName: String? = nil
        for p in parts {
            switch p {
            case "cmd", "command", "⌘", "meta", "super": flags.insert(.maskCommand); mods.append("cmd")
            case "shift", "⇧": flags.insert(.maskShift); mods.append("shift")
            case "alt", "option", "opt", "⌥": flags.insert(.maskAlternate); mods.append("alt")
            case "ctrl", "control", "⌃": flags.insert(.maskControl); mods.append("ctrl")
            case "fn": flags.insert(.maskSecondaryFn); mods.append("fn")
            default:
                guard keyName == nil else { return nil } // two non-modifier keys
                keyName = p
            }
        }
        guard let name = keyName, let code = keyCodes[aliases[name] ?? name] else { return nil }
        let order = ["ctrl", "alt", "shift", "cmd", "fn"]
        let sortedMods = mods.sorted { order.firstIndex(of: $0)! < order.firstIndex(of: $1)! }
        let canonical = (sortedMods + [aliases[name] ?? name]).joined(separator: "+")
        return KeyCombo(keyCode: code, flags: flags, normalized: canonical)
    }

    static let aliases: [String: String] = [
        "enter": "return", "ret": "return", "esc": "escape", "backspace": "delete",
        "del": "forwarddelete", "forward_delete": "forwarddelete", "spacebar": "space",
        "arrowleft": "left", "arrowright": "right", "arrowup": "up", "arrowdown": "down",
        "pgup": "pageup", "pgdn": "pagedown", "page_up": "pageup", "page_down": "pagedown",
        "minus": "-", "plus": "=", "equals": "=", "comma": ",", "period": ".", "slash": "/",
    ]

    /// US-layout virtual key codes (Carbon kVK_* values).
    static let keyCodes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "return": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43,
        "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
        "delete": 51, "escape": 53,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
        "f9": 101, "f10": 109, "f11": 103, "f12": 111,
        "home": 115, "pageup": 116, "forwarddelete": 117, "end": 119, "pagedown": 121,
        "left": 123, "right": 124, "down": 125, "up": 126,
    ]
}
