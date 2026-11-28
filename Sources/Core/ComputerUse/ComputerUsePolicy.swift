import Foundation

public enum ComputerUsePolicy {
    public enum Verdict: Sendable, Equatable {
        case allowed
        case refused(String)
    }

    private static let ownWindows = "it is UplinkDev itself, and an agent must not press its own approval card or change its own settings"
    private static let terminal = "it is a terminal, where typed commands would run outside the agent's own tool guard"
    private static let editorTerminal = "it is an editor with a terminal built in, where typed commands would run outside the agent's own tool guard"
    private static let passwords = "it holds passwords"
    private static let scripting = "it runs scripts with this Mac's permissions"

    public static let deniedPrefixes: [String: String] = [
        "com.uplinkswitch.uplinkdev": ownWindows,
    ]

    public static let denied: [String: String] = [
        "com.apple.systempreferences": "it is System Settings, which changes what every app on this Mac may do",
        "com.apple.Settings": "it is System Settings, which changes what every app on this Mac may do",
        "com.apple.keychainaccess": "it is Keychain Access, which holds passwords and keys",
        "com.apple.Passwords": passwords,
        "com.1password.1password": passwords,
        "com.agilebits.onepassword7": passwords,
        "com.bitwarden.desktop": passwords,
        "com.lastpass.LastPass": passwords,
        "com.dashlane.dashlanephonefinal": passwords,
        "org.keepassxc.keepassxc": passwords,
        "com.apple.Terminal": terminal,
        "com.googlecode.iterm2": terminal,
        "dev.warp.Warp-Stable": terminal,
        "net.kovidgoyal.kitty": terminal,
        "com.mitchellh.ghostty": terminal,
        "org.alacritty": terminal,
        "co.zeit.hyper": terminal,
        "com.github.wez.wezterm": terminal,
        "com.microsoft.VSCode": editorTerminal,
        "com.todesktop.230313mzl4w4u92": editorTerminal,
        "dev.zed.Zed": editorTerminal,
        "com.apple.ScriptEditor2": scripting,
        "com.apple.Automator": scripting,
        "com.apple.shortcuts": scripting,
        "com.apple.loginwindow": "it is the login window",
        "com.apple.SecurityAgent": "it is the dialog macOS asks for a password in",
        "com.apple.dock": "it is the Dock, which opens and quits every app",
        "com.apple.controlcenter": "it is Control Centre, which changes this Mac's settings",
        "com.apple.notificationcenterui": "it is Notification Centre",
        "com.apple.Spotlight": "it is Spotlight, which opens any app or file",
    ]

    public static func denial(bundle: String) -> String? {
        if let reason = denied[bundle] { return reason }
        return deniedPrefixes.first { bundle == $0.key || bundle.hasPrefix($0.key + ".") }?.value
    }

    public static func verdict(for window: ComputerUseWindow, allowing apps: Set<String>, ownProcess: Int32) -> Verdict {
        let tool = "Computer use"
        guard window.process != ownProcess else {
            return .refused("\(tool) does not touch window \(window.number), because \(ownWindows).")
        }
        guard !window.bundle.isEmpty else {
            return .refused("\(tool) does not touch window \(window.number), because macOS does not say which app it belongs to.")
        }
        if let reason = denial(bundle: window.bundle) {
            return .refused("\(tool) never touches \(window.bundle), because \(reason). Ticking it does not change that.")
        }
        guard window.layer == 0 else {
            return .refused("\(tool) does not touch window \(window.number), because it is not an app's own window: a menu, a panel or a status item.")
        }
        guard apps.contains(window.bundle) else {
            return .refused(
                "\(tool) does not touch \(window.bundle), because the person has not ticked it for this workspace. "
                    + "They add it in the workspace's Computer Use settings."
            )
        }
        return .allowed
    }

    public static func reachable(
        _ windows: [ComputerUseWindow], allowing apps: Set<String>, ownProcess: Int32
    ) -> (reachable: [ComputerUseWindow], hidden: Int) {
        let reachable = windows.filter { verdict(for: $0, allowing: apps, ownProcess: ownProcess) == .allowed }
        return (reachable, windows.count - reachable.count)
    }

    public static func candidates(_ bundles: [String]) -> [String] {
        Array(Set(bundles.filter { !$0.isEmpty && denial(bundle: $0) == nil })).sorted()
    }

    public static let secureSubrole = "AXSecureTextField"

    public static func isSecure(role: String?, subrole: String?) -> Bool {
        subrole == secureSubrole || role == secureSubrole
    }

    public static let secureFieldRefusal = "The focused element is a password field, and computer_type never types into one. "
        + "Nothing was typed. Ask the person to type the password themselves."

    public static let maximumTypedCharacters = 2_000

    public static let deniedChords: [ComputerUseChord: String] = [
        ComputerUseChord("q", [.command]): "it quits the app, and whatever is unsaved in it",
        ComputerUseChord("q", [.command, .shift]): "it logs the person out",
        ComputerUseChord("q", [.command, .shift, .option]): "it logs the person out",
        ComputerUseChord("q", [.command, .control]): "it locks the screen",
        ComputerUseChord("space", [.command]): "it opens Spotlight, which reaches every app",
        ComputerUseChord("space", [.command, .option]): "it opens a Finder search, which reaches every app",
        ComputerUseChord("tab", [.command]): "it switches apps and brings another one forward",
        ComputerUseChord("tab", [.command, .shift]): "it switches apps and brings another one forward",
        ComputerUseChord("3", [.command, .shift]): "it takes a picture of the whole display",
        ComputerUseChord("4", [.command, .shift]): "it takes a picture of the display",
        ComputerUseChord("5", [.command, .shift]): "it records the display",
        ComputerUseChord("6", [.command, .shift]): "it takes a picture of the Touch Bar",
        ComputerUseChord("escape", [.command]): "it is the person's own key for stopping computer use",
        ComputerUseChord("escape", [.command, .option]): "it opens Force Quit",
        ComputerUseChord("d", [.command, .option]): "it hides or shows the Dock",
        ComputerUseChord("up", [.control]): "it opens Mission Control",
        ComputerUseChord("down", [.control]): "it shows every window of an app",
        ComputerUseChord("left", [.control]): "it moves to another Space",
        ComputerUseChord("right", [.control]): "it moves to another Space",
        ComputerUseChord("f11", []): "it shows the desktop",
    ]

    public static func chordRefusal(_ chord: ComputerUseChord) -> String? {
        deniedChords[chord].map { "computer_key does not press \(chord), because \($0). Nothing was pressed." }
    }

    public static let maximumScrollLines = 50

    public static let defaultTreeDepth = 10

    public static let maximumTreeDepth = 25
}
