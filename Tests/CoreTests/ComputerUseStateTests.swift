import Foundation
import Testing
@testable import Core

@Suite("Computer use's switch, kill switch, limits, audit and targets", .scratchDirectory)
struct ComputerUseStateTests {
    @Test("the switch is off by default, per workspace, and on in one leaves the other off")
    func switchIsolation() async throws {
        let world = try await ComputerUseWorld.make("cu-switch", on: false)
        #expect(!ComputerUseSwitch.parse(nil))
        #expect(!ComputerUseSwitch.parse("true"))
        #expect(await !ComputerUseSwitch.isOn(world.workspace.id, in: world.store))
        try await ComputerUseSwitch.save(true, workspace: world.workspace.id, to: world.store)
        #expect(await ComputerUseSwitch.isOn(world.workspace.id, in: world.store))
        #expect(await !ComputerUseSwitch.isOn(world.neighbour.id, in: world.store))
        #expect(await ComputerUseSwitch.workspacesOn(in: world.store).map(\.id) == [world.workspace.id])
        try await ComputerUseSwitch.save(false, workspace: world.workspace.id, to: world.store)
        #expect(try await world.store.setting(ComputerUseSwitch.key(workspace: world.workspace.id)) == nil)
    }

    @Test("turning every one off writes off and never on")
    func everyOneOff() async throws {
        let world = try await ComputerUseWorld.make("cu-everyone")
        try await ComputerUseSwitch.save(true, workspace: world.neighbour.id, to: world.store)
        let outcome = await ComputerUseSwitch.turnEveryOneOff(in: world.store)
        #expect(outcome.turnedOff == 2)
        #expect(!outcome.failed)
        #expect(await ComputerUseSwitch.workspacesOn(in: world.store).isEmpty)
    }

    @Test("the allow list is per workspace, round trips, and an empty one is no row at all")
    func allowList() async throws {
        let world = try await ComputerUseWorld.make("cu-allow")
        #expect(await ComputerUseAllowList.load(world.workspace.id, in: world.store) == ["com.google.Chrome", "com.apple.Terminal"])
        #expect(await ComputerUseAllowList.load(world.neighbour.id, in: world.store).isEmpty)
        try await ComputerUseAllowList.save([], workspace: world.workspace.id, to: world.store)
        #expect(try await world.store.setting(ComputerUseAllowList.key(workspace: world.workspace.id)) == nil)
        #expect(ComputerUseAllowList.parse("not json").isEmpty)
        #expect(ComputerUseAllowList.parse("[\"a\", 3, \"\"]") == ["a"])
    }

    @Test("the kill switch stops every workspace and stays tripped until a switch is turned on by hand")
    func killSwitch() {
        var kill = ComputerUseKillSwitch()
        #expect(kill.allows(switchIsOn: true))
        #expect(!kill.allows(switchIsOn: false))
        kill.trip()
        kill.trip()
        #expect(kill.isTripped)
        #expect(kill.trips == 2)
        #expect(!kill.allows(switchIsOn: true))
        kill.turnedOnByHand()
        #expect(kill.allows(switchIsOn: true))
    }

    @Test("the rate limit, as a table of reads and actions over a minute")
    func rateLimit() {
        var limit = ComputerUseRateLimit()
        let start = Date(timeIntervalSince1970: 0)
        for second in 0..<ComputerUseRateLimit.actionsPerMinute {
            let admitted = limit.admit(.action, at: start.addingTimeInterval(Double(second)))
            #expect(admitted)
        }
        let table: [(ComputerUseCommand.Kind, Double, Bool)] = [(.action, 40, false), (.read, 40, true), (.action, 61, true)]
        for (kind, second, expected) in table {
            let admitted = limit.admit(kind, at: start.addingTimeInterval(second))
            #expect(admitted == expected, "\(kind) at \(second)")
        }
        #expect(ComputerUseRateLimit.refusal(.action).contains("30 actions a minute"))
    }

    @Test("the audit keeps the newest entries, per workspace, and a picture only as its size")
    func audit() {
        var audit = ComputerUseAudit()
        let one = WorkspaceID("one")
        let window = ComputerUseWorld.chrome
        for index in 0..<(ComputerUseAudit.capacity + 5) {
            audit.append(tool: "computer_key", window: nil, outcome: .done("\(index)"), workspace: index.isMultiple(of: 2) ? one : WorkspaceID("two"), at: Date())
        }
        audit.append(tool: "computer_screenshot", window: window, outcome: .pictured(bytes: 20_480), workspace: one, at: Date())
        #expect(audit.entries.count == ComputerUseAudit.capacity)
        let mine = audit.entries(for: one)
        #expect(mine.first?.tool == "computer_screenshot")
        #expect(mine.first?.window == "Google Chrome: Pricing")
        #expect(mine.first?.summary == "A picture of 20 KB was sent. It was not kept.")
        #expect(mine.allSatisfy { $0.workspace == one })
    }

    @Test("a point in the picture's pixels becomes a point on screen inside the window")
    func pointConversion() throws {
        let window = ComputerUseWorld.chrome
        let shot = ComputerUseShot(window: window.number, pixelWidth: 2_400, pixelHeight: 1_600)
        let point = try shot.screenPoint(x: 600, y: 400, in: window).get()
        #expect(point == ComputerUsePoint(x: 400, y: 250))
        let corner = try shot.screenPoint(x: 0, y: 0, in: window).get()
        #expect(corner == ComputerUsePoint(x: 100, y: 50))
    }

    @Test("a point outside the picture, or from another window's picture, is refused", arguments: [
        (2_400.0, 10.0, UInt32(41)), (-1.0, 10.0, UInt32(41)), (10.0, 1_600.0, UInt32(41)), (10.0, 10.0, UInt32(99)),
    ])
    func pointBounds(_ x: Double, _ y: Double, _ shotWindow: UInt32) {
        let shot = ComputerUseShot(window: shotWindow, pixelWidth: 2_400, pixelHeight: 1_600)
        guard case .failure = shot.screenPoint(x: x, y: y, in: ComputerUseWorld.chrome) else {
            Issue.record("(\(x), \(y)) was accepted"); return
        }
    }

    @Test("the picture's size is read from the PNG header, and anything else is not a picture")
    func pngHeader() {
        let shot = ComputerUseShot(png: FakeComputerDesk.png(width: 1_234, height: 567), window: 3)
        #expect(shot == ComputerUseShot(window: 3, pixelWidth: 1_234, pixelHeight: 567))
        #expect(ComputerUseShot(png: Data("GIF89a plus more bytes here".utf8), window: 3) == nil)
    }

    @Test("a target is an ax id or a point, never a bare position", arguments: [
        (JSONValue.string("ax:3"), true), (.object(["x": .integer(1), "y": .number(2.5)]), true),
        (.string("3"), false), (.string("ax:0"), false), (.object(["x": .integer(1)]), false), (.integer(5), false), (.null, false),
    ])
    func targets(_ raw: JSONValue, _ accepted: Bool) {
        let parsed = ComputerUseTarget.parse(raw, tool: "computer_click")
        #expect(((try? parsed.get()) != nil) == accepted, "\(raw)")
    }

    @Test("tree ids name the elements of the last tree, and go stale after an action")
    func treeIDs() throws {
        let window = ComputerUseWorld.chrome
        let root = ComputerUseNode(role: "AXWindow", children: [
            ComputerUseNode(role: "AXButton", title: "Save", frame: ComputerUseRect(x: 110, y: 60, width: 40, height: 20), canPress: true),
            ComputerUseNode(role: "AXGroup", children: [ComputerUseNode(role: "AXTextField", value: "hello")]),
        ])
        var snapshot = ComputerUseTreeSnapshot.build(root, window: window, generation: 1)
        #expect(snapshot.count == 4)
        let button = try snapshot.element("ax:2", in: window).get()
        #expect(button.path == [0])
        #expect(button.role == "AXButton")
        #expect(try snapshot.element("ax:4", in: window).get().path == [1, 0])
        #expect((try? snapshot.element("ax:9", in: window).get()) == nil)
        #expect((try? snapshot.element("ax:2", in: ComputerUseWorld.safari).get()) == nil)
        snapshot.markStale()
        guard case .failure(let stale) = snapshot.element("ax:2", in: window) else {
            Issue.record("a stale id was accepted"); return
        }
        #expect(stale.sentence == ComputerUseTreeSnapshot.staleRefusal)
    }

    @Test("a password field in the tree says so and never gives its value; long text is cut")
    func treeSecrets() {
        let root = ComputerUseNode(role: "AXWindow", children: [
            ComputerUseNode(role: "AXTextField", subrole: "AXSecureTextField", value: "hunter2"),
            ComputerUseNode(role: "AXStaticText", value: String(repeating: "a", count: 500)),
        ])
        let snapshot = ComputerUseTreeSnapshot.build(root, window: ComputerUseWorld.chrome, generation: 1)
        let text = ComputerUseUntrustedText.rendered(snapshot.rendered)
        #expect(!text.contains("hunter2"))
        #expect(text.contains("never read"))
        #expect(!text.contains(String(repeating: "a", count: 201)))
    }

    @Test("a tree past the element limit is cut, and says so")
    func treeLimit() {
        let leaves = (0..<(ComputerUseNode.nodeLimit + 50)).map { _ in ComputerUseNode(role: "AXCell") }
        let snapshot = ComputerUseTreeSnapshot.build(ComputerUseNode(role: "AXWindow", children: leaves), window: ComputerUseWorld.chrome, generation: 1)
        #expect(snapshot.count == ComputerUseNode.nodeLimit)
        #expect(snapshot.isCut)
    }
}
