import Foundation
import Testing
@testable import Core

@Suite("The visual check tools", .tags(.security), .scratchDirectory)
struct VisualCheckToolTests {
    private let route: JSONValue = .object(["url": .string("http://localhost:3000/pricing")])

    @Test("a route is captured through the browser pane: pointed at the address, then photographed")
    func routeCapture() async throws {
        let world = try await VisualCheckWorld.make("vct-route")
        let result = await world.call(VisualCheckToolName.capture, ["name": .string("pricing"), "phase": .string("before"), "route": route])
        #expect(!result.isError, "\(result.text)")
        #expect(await world.browser.commands == [.go(nil, "http://localhost:3000/pricing"), .screenshot(nil)])
        #expect(result.text.contains(world.workspace.path + "/.uplinkdev/scratch/visual/"))
        #expect(result.text.contains("Capture after to compare."))

        await world.browser.set(png: VisualPictures.png(block: (x: 2, y: 2, size: 3)))
        let after = await world.call(VisualCheckToolName.capture, ["name": .string("Pricing"), "phase": .string("after")])
        #expect(!after.isError, "\(after.text)")
        #expect(await world.browser.commands.count == 4)

        let compared = await world.call(VisualCheckToolName.compare, ["name": .string("pricing")])
        #expect(!compared.isError)
        #expect(compared.image != nil)
        #expect(compared.text.hasPrefix("9 pixels changed"))
        #expect(compared.text.contains("Diff: "))
    }

    @Test("a route is refused, and nothing kept, when the pane is not open to agents")
    func routeRefused() async throws {
        let world = try await VisualCheckWorld.make("vct-closed")
        await world.browser.set(open: false)
        let result = await world.call(VisualCheckToolName.capture, ["name": .string("pricing"), "phase": .string("before"), "route": route])
        #expect(result.isError)
        #expect(result.text == BrowserPaneAccess.refusal(number: 1, tool: BrowserPaneToolName.go))
        #expect(await world.shelf.checks(in: world.workspace, store: world.store).isEmpty)
    }

    @Test("a window is refused with computer use's own sentence when it is off, and nothing is touched")
    func windowOff() async throws {
        let world = try await VisualCheckWorld.make("vct-off", computerOn: false)
        let result = await world.call(VisualCheckToolName.capture, [
            "name": .string("chrome"), "phase": .string("before"), "window": .object(["title": .string("Pricing")]),
        ])
        #expect(result.isError)
        #expect(result.text == ComputerUseWording.offRefusal(tool: ComputerUseSwitch.settingTitle))
        #expect(await world.computer.desk.commands.isEmpty)
    }

    @Test("a window is captured through computer use, by title, and its app is remembered")
    func windowCapture() async throws {
        let world = try await VisualCheckWorld.make("vct-window")
        await world.computer.desk.set(png: VisualPictures.png())
        let result = await world.call(VisualCheckToolName.capture, [
            "name": .string("chrome"), "phase": .string("before"), "window": .object(["title": .string("pricing")]),
        ])
        #expect(!result.isError, "\(result.text)")
        #expect(await world.computer.desk.acted == [.screenshot(ComputerUseWorld.chrome)])
        let check = try #require(await world.shelf.check(named: "chrome", in: world.workspace, store: world.store))
        #expect(check.subject == .window(bundle: "com.google.Chrome", titleMatch: "pricing"))

        let denied = await world.call(VisualCheckToolName.capture, [
            "name": .string("shell"), "phase": .string("before"), "window": .object(["title": .string("zsh")]),
        ])
        #expect(denied.isError)
        #expect(denied.text.contains("No window that computer use may reach"))
    }

    @Test("compare without both sides says which is missing")
    func compareMissing() async throws {
        let world = try await VisualCheckWorld.make("vct-missing")
        _ = await world.call(VisualCheckToolName.capture, ["name": .string("pricing"), "phase": .string("before"), "route": route])
        let result = await world.call(VisualCheckToolName.compare, ["name": .string("pricing")])
        #expect(result.isError)
        #expect(result.text.hasPrefix(VisualCheckVerdict.missing([.after]).sentence))
        let none = await world.call(VisualCheckToolName.compare, ["name": .string("nothing")])
        #expect(none.text == VisualCheckWording.noCheck("nothing"))
    }

    @Test("a second picture of another subject under the same name is refused")
    func otherSubject() async throws {
        let world = try await VisualCheckWorld.make("vct-subject")
        _ = await world.call(VisualCheckToolName.capture, ["name": .string("pricing"), "phase": .string("before"), "route": route])
        let result = await world.call(VisualCheckToolName.capture, [
            "name": .string("pricing"), "phase": .string("after"), "route": .object(["url": .string("http://localhost:3000/other")]),
        ])
        #expect(result.isError)
        #expect(result.text.contains("Give the check another name") || result.text.contains("give the check another name"))
        let neither = await world.call(VisualCheckToolName.capture, ["name": .string("fresh"), "phase": .string("before")])
        #expect(neither.text == VisualCheckWording.needsSubject("fresh"))
    }

    @Test("a workspace cannot read, compare or add to another workspace's checks, and the owner reaches none")
    func isolation() async throws {
        let world = try await VisualCheckWorld.make("vct-isolation")
        _ = await world.call(VisualCheckToolName.capture, ["name": .string("pricing"), "phase": .string("before"), "route": route])
        _ = await world.call(VisualCheckToolName.capture, ["name": .string("pricing"), "phase": .string("after")])

        let listed = await world.call(VisualCheckToolName.list, ["workspace": .string(world.workspace.id.rawValue)], as: world.neighbourIdentity)
        #expect(listed.text.contains("\"checks\" : [\n\n  ]") || !listed.text.contains("pricing"))
        let compared = await world.call(VisualCheckToolName.compare, ["name": .string("pricing")], as: world.neighbourIdentity)
        #expect(compared.text == VisualCheckWording.noCheck("pricing"))
        let reused = await world.call(VisualCheckToolName.capture, ["name": .string("pricing"), "phase": .string("after")], as: world.neighbourIdentity)
        #expect(reused.text == VisualCheckWording.needsSubject("pricing"))

        for tool in VisualCheckToolName.all {
            let owner = await world.call(tool, ["name": .string("pricing"), "phase": .string("before"), "route": route], as: .owner)
            #expect(owner.isError, "\(tool)")
        }
        let mine = await world.call(VisualCheckToolName.list)
        #expect(mine.text.contains("pricing"))
        #expect(mine.text.contains("uncommitted_changes"))
    }

    @Test("the tools are workspace only and none answers for itself")
    func roles() async throws {
        let world = try await VisualCheckWorld.make("vct-roles")
        for handler in world.tools {
            #expect(handler.roles == [.workspace])
            #expect(!BridgeToolApproval.selfApproved.contains(handler.tool.name))
        }
    }
}
