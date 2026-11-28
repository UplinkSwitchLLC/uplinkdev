import Foundation

extension ComputerUsePolicy {
    public static let navigationKeys: Set<String> = [
        "left", "right", "up", "down", "tab", "return", "escape", "pageup", "pagedown", "home", "end",
    ]

    public static func typeRefusal(focus: ComputerUseFocus) -> String? {
        switch focus {
        case .plain: nil
        case .secure: secureFieldRefusal
        case .unknown:
            "Accessibility did not say what has focus in that app, so computer_type cannot tell it is not a "
                + "password field. Nothing was typed. Click the field first."
        }
    }

    public static func chordRefusal(_ chord: ComputerUseChord, focus: ComputerUseFocus) -> String? {
        if let refusal = chordRefusal(chord) { return refusal }
        switch focus {
        case .plain:
            return nil
        case .secure:
            return "The focused element is a password field, and computer_key presses nothing while one has focus, "
                + "not even \(chord). Nothing was pressed. Click somewhere else first, or ask the person."
        case .unknown:
            guard navigationKeys.contains(chord.key), chord.modifiers.isSubset(of: [.shift]) else {
                return "Accessibility did not say what has focus in that app, so computer_key cannot tell it is not a "
                    + "password field, and until it can it only presses keys that move around: the arrows, tab, "
                    + "return, escape, home, end, page up and page down. \(chord) was not pressed. Click the field first."
            }
            return nil
        }
    }
}
