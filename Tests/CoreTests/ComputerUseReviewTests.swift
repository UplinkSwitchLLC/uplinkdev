import Foundation
import Testing
@testable import Core

@Suite("Computer use, what the independent review found")
struct ComputerUseReviewTests {
    private func chord(_ text: String) throws -> ComputerUseChord {
        try ComputerUseChord.parse(text).get()
    }

    @Test("every chord is refused while a password field has focus", arguments: ["return", "tab", "cmd+v", "a", "left"])
    func secureFocusRefusesEveryChord(_ text: String) throws {
        let refusal = ComputerUsePolicy.chordRefusal(try chord(text), focus: .secure)
        #expect(refusal?.contains("password field") == true, "\(text)")
        #expect(refusal?.contains("Nothing was pressed") == true)
    }

    @Test("with focus unknown, chords that insert or reveal content are refused", arguments: [
        "cmd+v", "cmd+c", "cmd+x", "cmd+a", "a", "shift+cmd+v", "delete", "cmd+left",
    ])
    func unknownFocusRefusesContent(_ text: String) throws {
        let refusal = ComputerUsePolicy.chordRefusal(try chord(text), focus: .unknown)
        #expect(refusal?.contains("was not pressed") == true, "\(text)")
    }

    @Test("with focus unknown, plain navigation keys pass", arguments: [
        "left", "right", "up", "down", "tab", "shift+tab", "return", "escape", "pageup", "pagedown",
    ])
    func unknownFocusAllowsNavigation(_ text: String) throws {
        #expect(ComputerUsePolicy.chordRefusal(try chord(text), focus: .unknown) == nil, "\(text)")
    }

    @Test("a plain field takes any chord the deny list allows, and the deny list still wins")
    func plainFocus() throws {
        #expect(ComputerUsePolicy.chordRefusal(try chord("cmd+v"), focus: .plain) == nil)
        #expect(ComputerUsePolicy.chordRefusal(try chord("cmd+q"), focus: .plain) != nil)
        #expect(ComputerUsePolicy.chordRefusal(try chord("cmd+tab"), focus: .unknown)?.contains("switches apps") == true)
    }

    @Test("typing is refused into a password field and when focus is unknown")
    func typeFocus() {
        #expect(ComputerUsePolicy.typeRefusal(focus: .plain) == nil)
        #expect(ComputerUsePolicy.typeRefusal(focus: .secure) == ComputerUsePolicy.secureFieldRefusal)
        #expect(ComputerUsePolicy.typeRefusal(focus: .unknown)?.contains("Nothing was typed") == true)
        #expect(ComputerUseFocus(isSecure: nil) == .unknown)
        #expect(ComputerUseFocus(isSecure: true) == .secure)
    }

    private static let saveFrame = ComputerUseRect(x: 110.2, y: 60.4, width: 40, height: 20)

    private static let save = ComputerUseFingerprint(
        role: "AXButton", subrole: nil, label: "Save", identifier: "save-button", frame: saveFrame
    )

    @Test("the same element matches its fingerprint, to the whole point")
    func fingerprintSame() {
        let found = ComputerUseFingerprint(
            role: "AXButton", subrole: nil, label: " Save ", identifier: "save-button",
            frame: ComputerUseRect(x: 109.8, y: 59.6, width: 40.3, height: 20)
        )
        #expect(Self.save.matches(found))
    }

    @Test("an element of the same role that differs is refused", arguments: [
        ComputerUseFingerprint(role: "AXButton", label: "Delete", identifier: "save-button", frame: saveFrame),
        ComputerUseFingerprint(role: "AXButton", label: "Save", identifier: "save-button", frame: ComputerUseRect(x: 110, y: 90, width: 40, height: 20)),
        ComputerUseFingerprint(role: "AXButton", label: "Save", identifier: "delete-button", frame: saveFrame),
        ComputerUseFingerprint(role: "AXButton", subrole: "AXCloseButton", label: "Save", identifier: "save-button", frame: saveFrame),
    ])
    func fingerprintDiffers(_ found: ComputerUseFingerprint) {
        #expect(!Self.save.matches(found))
    }

    @Test("an element with no title is known by its role and frame")
    func fingerprintUntitled() {
        let frame = ComputerUseRect(x: 10, y: 10, width: 20, height: 20)
        let untitled = ComputerUseFingerprint(ComputerUseNode(role: "AXButton", title: "", frame: frame))
        #expect(untitled.matches(ComputerUseFingerprint(role: "AXButton", frame: frame)))
        #expect(!untitled.matches(ComputerUseFingerprint(role: "AXButton", frame: ComputerUseRect(x: 40, y: 10, width: 20, height: 20))))
        #expect(!untitled.matches(ComputerUseFingerprint(role: "AXCheckBox", frame: frame)))
    }

    @Test("the tree records each element's fingerprint from its node")
    func snapshotFingerprints() throws {
        let node = ComputerUseNode(role: "AXButton", title: "Save", identifier: "save-button", frame: Self.saveFrame)
        let snapshot = ComputerUseTreeSnapshot.build(
            ComputerUseNode(role: "AXWindow", children: [node]), window: ComputerUseWorld.chrome, generation: 1
        )
        let element = try snapshot.element("ax:2", in: ComputerUseWorld.chrome).get()
        #expect(element.fingerprint == Self.save)
    }

    @Test("typing is chunked a few characters at a time without splitting a grapheme")
    func chunks() {
        #expect(ComputerUseTyping.chunks("").isEmpty)
        #expect(ComputerUseTyping.chunks("abcdefghij") == ["abcdefgh", "ij"])
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}"
        let flagged = "e\u{301}" + family + "\u{1F1EC}\u{1F1E7}" + "xyz"
        let pieces = ComputerUseTyping.chunks(flagged)
        #expect(pieces.joined() == flagged)
        #expect(pieces.reduce(0) { $0 + $1.count } == flagged.count)
        #expect(pieces.allSatisfy { $0.count <= ComputerUseTyping.charactersPerChunk })
        #expect(pieces.allSatisfy { $0.utf16.count <= ComputerUseTyping.unitsPerChunk || $0.count == 1 })
        #expect(pieces.contains { $0.contains(family) })
        let long = String(repeating: "a", count: ComputerUsePolicy.maximumTypedCharacters)
        #expect(ComputerUseTyping.chunks(long).count == ComputerUsePolicy.maximumTypedCharacters / ComputerUseTyping.charactersPerChunk)
    }

    @Test("a typing call longer than the cap is refused before anything is typed")
    func typingCap() async throws {
        let world = try await ComputerUseWorld.make("cu-cap")
        let text = String(repeating: "a", count: ComputerUsePolicy.maximumTypedCharacters + 1)
        let result = await world.call(ComputerUseToolName.type, ["window": .integer(41), "text": .string(text)])
        #expect(result.isError)
        #expect(await world.desk.acted.isEmpty)
    }

    @Test("stopping a long typing call says how many characters were typed before it stopped")
    func typingStoppedMidway() async throws {
        let world = try await ComputerUseWorld.make("cu-type-midway")
        await world.desk.set(hold: .seconds(30))
        await world.desk.set(answer: .refused(ComputerUseTyping.stopped(typed: 16, of: 400)))
        async let typed = world.call(ComputerUseToolName.type, ["window": .integer(41), "text": .string("hello")])
        var waited = 0
        while await world.control.runningWorkspaces.isEmpty, waited < 500 {
            try await Task.sleep(for: .milliseconds(10))
            waited += 1
        }
        await world.control.trip()
        let result = await typed
        #expect(result.text.hasPrefix(ComputerUseKillSwitch.stoppedMidway))
        #expect(result.text.contains("16 of the 400 characters"))
        #expect(ComputerUseKillSwitch.stoppedMidway(after: .told("done")) == ComputerUseKillSwitch.stoppedMidway)
    }

    @Test("the common browsers are known, and only a ticked browser carries the warning")
    func browserWarning() {
        for bundle in ["com.apple.Safari", "com.google.Chrome", "com.google.Chrome.canary", "company.thebrowser.Browser",
                       "com.microsoft.edgemac", "com.brave.Browser", "org.mozilla.firefox", "com.kagi.kagimacOS",
                       "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "org.chromium.Chromium"] {
            #expect(ComputerUsePolicy.isBrowser(bundle), "\(bundle)")
        }
        #expect(!ComputerUsePolicy.isBrowser("com.example.Notes"))
        #expect(ComputerUseAllowList.warning(for: "com.google.Chrome", isTicked: true) == ComputerUseAllowList.browserWarning)
        #expect(ComputerUseAllowList.warning(for: "com.google.Chrome", isTicked: false) == nil)
        #expect(ComputerUseAllowList.warning(for: "com.example.Notes", isTicked: true) == nil)
        #expect(ComputerUseAllowList.browserWarning.contains("every site"))
        #expect(!ComputerUseAllowList.browserWarning.contains("\u{2014}") && !ComputerUseAllowList.browserWarning.contains("\u{2013}"))
    }

    private static let form = ComputerUseNode(role: "AXWindow", children: [
        ComputerUseNode(role: "AXTextField", title: "Card number", value: "4242424242424242"),
        ComputerUseNode(role: "AXTextField", detail: "Enter the verification code", value: "918273"),
        ComputerUseNode(role: "AXTextField", title: "One-Time Passcode", value: "554433"),
        ComputerUseNode(role: "AXTextField", title: "Email", value: "owner@example.com"),
        ComputerUseNode(role: "AXStaticText", title: "Password", value: "Password"),
    ])

    @Test("a browser's tree hides the value of fields labelled for secrets, and gives their length")
    func browserCourtesyFilter() {
        let text = ComputerUseUntrustedText.rendered(
            ComputerUseTreeSnapshot.build(Self.form, window: ComputerUseWorld.chrome, generation: 1).rendered
        )
        #expect(!text.contains("4242424242424242"))
        #expect(!text.contains("918273"))
        #expect(!text.contains("554433"))
        #expect(text.contains("hidden by UplinkDev: 16 characters"))
        #expect(text.contains("owner@example.com"))
    }

    @Test("another app's tree is not filtered by label")
    func otherAppsUnfiltered() {
        let text = ComputerUseUntrustedText.rendered(
            ComputerUseTreeSnapshot.build(Self.form, window: ComputerUseWorld.terminal, generation: 1).rendered
        )
        #expect(text.contains("4242424242424242"))
    }
}
