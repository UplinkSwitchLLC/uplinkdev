import Foundation
import Testing
@testable import Core

@Suite("What computer use may touch")
struct ComputerUsePolicyTests {
    private static let own: Int32 = 1

    private func window(_ bundle: String, process: Int32 = 500, layer: Int = 0) -> ComputerUseWindow {
        ComputerUseWindow(
            number: 7, process: process, bundle: bundle, app: "App", title: "T",
            frame: ComputerUseRect(x: 0, y: 0, width: 100, height: 100), layer: layer
        )
    }

    @Test("these are never reachable, whatever the owner ticks", arguments: [
        "com.uplinkswitch.uplinkdev", "com.uplinkswitch.uplinkdev.dev", "com.uplinkswitch.uplinkdev.dev.preview-42",
        "com.apple.systempreferences", "com.apple.keychainaccess", "com.apple.Passwords", "com.1password.1password",
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "com.microsoft.VSCode",
        "com.apple.loginwindow", "com.apple.dock", "com.apple.controlcenter", "com.apple.ScriptEditor2",
    ])
    func deniedBeatsTicked(_ bundle: String) {
        #expect(ComputerUsePolicy.denial(bundle: bundle) != nil)
        let verdict = ComputerUsePolicy.verdict(for: window(bundle), allowing: [bundle], ownProcess: Self.own)
        guard case .refused(let sentence) = verdict else {
            Issue.record("\(bundle) was allowed"); return
        }
        #expect(sentence.contains("never touches"))
        #expect(sentence.contains("Ticking it does not change that"))
    }

    @Test("a lookalike bundle id is not caught by the UplinkDev prefix")
    func prefixIsADotBoundary() {
        #expect(ComputerUsePolicy.denial(bundle: "com.uplinkswitch.uplinkdevtools") == nil)
    }

    @Test("verdicts, as a table", arguments: [
        ("com.google.Chrome", Int32(500), 0, true, "allowed"),
        ("com.google.Chrome", Int32(500), 0, false, "not ticked"),
        ("com.google.Chrome", own, 0, true, "own"),
        ("com.google.Chrome", Int32(500), 25, true, "layer"),
        ("", Int32(500), 0, true, "unknown"),
    ])
    func verdicts(_ bundle: String, _ process: Int32, _ layer: Int, _ ticked: Bool, _ expected: String) {
        let verdict = ComputerUsePolicy.verdict(
            for: window(bundle, process: process, layer: layer), allowing: ticked ? [bundle] : [], ownProcess: Self.own
        )
        switch (verdict, expected) {
        case (.allowed, "allowed"): break
        case (.refused(let sentence), "not ticked"): #expect(sentence.contains("has not ticked it"))
        case (.refused(let sentence), "own"): #expect(sentence.contains("UplinkDev itself"))
        case (.refused(let sentence), "layer"): #expect(sentence.contains("not an app's own window"))
        case (.refused(let sentence), "unknown"): #expect(sentence.contains("which app"))
        default: Issue.record("\(bundle) \(process) \(layer) gave \(verdict), expected \(expected)")
        }
    }

    @Test("an empty allow list reaches nothing")
    func emptyListReachesNothing() {
        let split = ComputerUsePolicy.reachable([window("com.google.Chrome"), window("com.apple.Safari")], allowing: [], ownProcess: Self.own)
        #expect(split.reachable.isEmpty)
        #expect(split.hidden == 2)
    }

    @Test("the candidates offered for ticking leave out the denied ones and repeat none")
    func candidates() {
        let offered = ComputerUsePolicy.candidates(["com.google.Chrome", "com.apple.Terminal", "com.google.Chrome", "", "com.apple.Safari"])
        #expect(offered == ["com.apple.Safari", "com.google.Chrome"])
    }

    @Test("a secure text field is recognised by its subrole or its role", arguments: [
        ("AXTextField", "AXSecureTextField", true),
        ("AXSecureTextField", nil, true),
        ("AXTextField", nil, false),
        ("AXTextArea", "AXSearchField", false),
    ] as [(String, String?, Bool)])
    func secureFields(_ role: String, _ subrole: String?, _ secure: Bool) {
        #expect(ComputerUsePolicy.isSecure(role: role, subrole: subrole) == secure)
    }

    @Test("chords that reach beyond the app are refused", arguments: [
        "cmd+q", "ctrl+cmd+q", "cmd+space", "cmd+tab", "shift+cmd+tab", "cmd+shift+3", "cmd+shift+4", "cmd+shift+5",
        "cmd+escape", "cmd+option+esc", "ctrl+up", "ctrl+left", "f11", "shift+cmd+q",
    ])
    func deniedChords(_ text: String) throws {
        let chord = try ComputerUseChord.parse(text).get()
        #expect(ComputerUsePolicy.chordRefusal(chord) != nil, "\(text)")
    }

    @Test("ordinary keys and shortcuts pass", arguments: [
        "return", "tab", "shift+tab", "cmd+s", "cmd+a", "shift+cmd+z", "escape", "down", "pagedown", "cmd+w", "f5", "option+left",
    ])
    func allowedChords(_ text: String) throws {
        let chord = try ComputerUseChord.parse(text).get()
        #expect(ComputerUsePolicy.chordRefusal(chord) == nil, "\(text)")
    }

    @Test("a chord is parsed into a key code and modifier flags")
    func chordParsing() throws {
        let save = try ComputerUseChord.parse(" CMD+S ").get()
        #expect(save == ComputerUseChord("s", [.command]))
        #expect(save.keyCode == 0x01)
        #expect(save.flags == 0x0010_0000)
        #expect(try ComputerUseChord.parse("enter").get().keyCode == 0x24)
        #expect(try ComputerUseChord.parse("ctrl+opt+shift+cmd+left").get().flags == 0x001E_0000)
        #expect(try ComputerUseChord.parse("shift+cmd+z").get().description == "shift+command+z")
    }

    @Test("a chord that names nothing is refused with what it knows", arguments: ["", "cmd+", "hyper+a", "cmd+banana"])
    func badChords(_ text: String) {
        guard case .failure(let refusal) = ComputerUseChord.parse(text) else {
            Issue.record("\(text) parsed"); return
        }
        #expect(!refusal.sentence.isEmpty)
    }

    @Test("every refusal of a window, chord or permission is free of dashes the house rules refuse")
    func wording() {
        let sentences = Array(ComputerUsePolicy.denied.values) + Array(ComputerUsePolicy.deniedChords.values)
            + [ComputerUsePermission.refusal(missing: ComputerUsePermission.allCases, tool: "computer_tree") ?? ""]
        for sentence in sentences {
            #expect(!sentence.contains("\u{2014}") && !sentence.contains("\u{2013}"))
        }
    }

    @Test("a command names the permissions it needs, and the missing ones are said in the order macOS lists them")
    func permissions() {
        let window = window("com.google.Chrome")
        #expect(ComputerUseCommand.listWindows.needs.isEmpty)
        #expect(ComputerUseCommand.screenshot(window).needs == [.screenRecording])
        #expect(ComputerUseCommand.key(window, ComputerUseChord("a")).needs == [.accessibility])
        let missing = ComputerUsePermission.missing([.accessibility, .screenRecording], granted: [.screenRecording])
        #expect(missing == [.accessibility])
        let refusal = ComputerUsePermission.refusal(missing: missing, tool: "computer_click")
        #expect(refusal?.contains("Privacy & Security, Accessibility") == true)
        #expect(refusal?.contains("does not ask macOS for it from a tool call") == true)
        #expect(ComputerUsePermission.refusal(missing: [], tool: "computer_click") == nil)
    }
}
