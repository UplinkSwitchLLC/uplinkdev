import Foundation

public struct ComputerUseChord: Sendable, Hashable, CustomStringConvertible {
    public enum Modifier: String, CaseIterable, Sendable, Hashable, Comparable {
        case control
        case option
        case shift
        case command

        public var flag: UInt64 {
            switch self {
            case .shift: 0x0002_0000
            case .control: 0x0004_0000
            case .option: 0x0008_0000
            case .command: 0x0010_0000
            }
        }

        private var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }

        public static func < (lhs: Modifier, rhs: Modifier) -> Bool { lhs.order < rhs.order }
    }

    public let key: String
    public let modifiers: Set<Modifier>

    public init(_ key: String, _ modifiers: Set<Modifier> = []) {
        self.key = key
        self.modifiers = modifiers
    }

    public var keyCode: UInt16 { Self.keyCodes[key] ?? 0 }

    public var flags: UInt64 { modifiers.reduce(0) { $0 | $1.flag } }

    public var description: String {
        (modifiers.sorted().map(\.rawValue) + [key]).joined(separator: "+")
    }

    private static let modifierNames: [String: Modifier] = [
        "cmd": .command, "command": .command, "meta": .command,
        "shift": .shift,
        "opt": .option, "option": .option, "alt": .option,
        "ctrl": .control, "control": .control,
    ]

    private static let aliases: [String: String] = [
        "enter": "return", "esc": "escape", "backspace": "delete", "del": "forwarddelete",
        "arrowleft": "left", "arrowright": "right", "arrowup": "up", "arrowdown": "down",
        "pgup": "pageup", "pgdn": "pagedown", "-": "minus", "=": "equal", ",": "comma", ".": "period",
        "/": "slash", ";": "semicolon", "'": "quote", "[": "leftbracket", "]": "rightbracket",
        "\\": "backslash", "`": "grave",
    ]

    static let keyCodes: [String: UInt16] = [
        "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06, "x": 0x07,
        "c": 0x08, "v": 0x09, "b": 0x0B, "q": 0x0C, "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10,
        "t": 0x11, "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17, "equal": 0x18,
        "9": 0x19, "7": 0x1A, "minus": 0x1B, "8": 0x1C, "0": 0x1D, "rightbracket": 0x1E, "o": 0x1F,
        "u": 0x20, "leftbracket": 0x21, "i": 0x22, "p": 0x23, "return": 0x24, "l": 0x25, "j": 0x26,
        "quote": 0x27, "k": 0x28, "semicolon": 0x29, "backslash": 0x2A, "comma": 0x2B, "slash": 0x2C,
        "n": 0x2D, "m": 0x2E, "period": 0x2F, "tab": 0x30, "space": 0x31, "grave": 0x32,
        "delete": 0x33, "escape": 0x35, "f5": 0x60, "f6": 0x61, "f7": 0x62, "f3": 0x63, "f8": 0x64,
        "f9": 0x65, "f11": 0x67, "f10": 0x6D, "f12": 0x6F, "home": 0x73, "pageup": 0x74,
        "forwarddelete": 0x75, "f4": 0x76, "end": 0x77, "f2": 0x78, "pagedown": 0x79, "f1": 0x7A,
        "left": 0x7B, "right": 0x7C, "down": 0x7D, "up": 0x7E,
    ]

    public static var keyNames: [String] { keyCodes.keys.sorted() }

    public static func parse(_ raw: String?) -> Result<ComputerUseChord, PaneRefusal> {
        let text = (raw ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        guard !text.isEmpty else {
            return .failure(PaneRefusal(
                "computer_key needs a 'keys' chord such as 'return', 'cmd+s' or 'shift+tab'."
            ))
        }
        let parts = text == "+" ? ["+"] : text.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard let last = parts.last, !last.isEmpty else {
            return .failure(PaneRefusal("'\(text)' ends in a '+' with no key after it."))
        }
        var modifiers: Set<Modifier> = []
        for part in parts.dropLast() {
            guard let modifier = modifierNames[part] else {
                return .failure(PaneRefusal(
                    "'\(part)' is not a modifier. Use cmd, shift, option or ctrl before the key, joined with '+'."
                ))
            }
            modifiers.insert(modifier)
        }
        let key = aliases[last] ?? last
        guard keyCodes[key] != nil else {
            return .failure(PaneRefusal(
                "'\(last)' is not a key computer_key knows. It knows letters, digits, return, tab, space, "
                    + "delete, forwarddelete, escape, the arrows (left, right, up, down), home, end, pageup, "
                    + "pagedown, f1 to f12 and the punctuation keys by name, such as comma or slash."
            ))
        }
        return .success(ComputerUseChord(key, modifiers))
    }
}
