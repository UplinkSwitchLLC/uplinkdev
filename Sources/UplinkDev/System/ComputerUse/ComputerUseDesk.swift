import Foundation
import Core

struct ComputerUseDesk: Sendable {
    let windows: any ComputerUseWindowSource
    let capturer: any ComputerUseCapturer
    let accessibility: any ComputerUseAccessibility
    let events: any ComputerUseEvents
    let permissions: @Sendable () -> Set<ComputerUsePermission>

    static let live = ComputerUseDesk(
        windows: WindowServerList(),
        capturer: OneWindowCapturer(),
        accessibility: SystemAccessibility(),
        events: ProcessEvents(),
        permissions: ComputerUsePermissions.granted
    )

    @concurrent
    func perform(_ command: ComputerUseCommand) async -> ComputerUseAnswer {
        let missing = ComputerUsePermission.missing(command.needs, granted: permissions())
        if let refusal = ComputerUsePermission.refusal(missing: missing, tool: command.toolName) {
            return .refused(refusal)
        }
        guard !Task.isCancelled else { return .refused(ComputerUseKillSwitch.stoppedMidway) }

        switch command {
        case .listWindows:
            return .windows(windows.windows())

        case .screenshot(let window):
            do {
                return .pictured(try await capturer.capture(window), "")
            } catch {
                return .refused("Window \(window.number) could not be photographed: \(error.localizedDescription).")
            }

        case .tree(let window, let depth):
            guard let root = accessibility.tree(of: window, maxDepth: depth) else {
                return .refused(
                    "Accessibility did not give UplinkDev window \(window.number), so there is no tree to read. "
                        + "The app may not support Accessibility, or the window may have closed."
                )
            }
            return .tree(root)

        case .click(let window, let aim):
            if case .element(let element) = aim {
                switch accessibility.press(element, in: window) {
                case .pressed: return .told(ComputerUseWording.clicked(aim, pressed: true))
                case .gone: return .refused(ComputerUseTreeSnapshot.staleRefusal)
                case .cannotPress: break
                }
            }
            guard let point = aim.point, window.frame.contains(point) else {
                return .refused("That element cannot be pressed and has no place on screen to click. Nothing was done.")
            }
            events.click(at: point, process: window.process)
            return .told(ComputerUseWording.clicked(aim, pressed: false))

        case .type(let window, let text):
            switch accessibility.focusedIsSecure(in: window) {
            case .some(true): return .refused(ComputerUsePolicy.secureFieldRefusal)
            case .none:
                return .refused(
                    "Accessibility did not say what has focus in that app, so computer_type cannot tell it is not a "
                        + "password field. Nothing was typed. Click the field first."
                )
            case .some(false):
                events.type(text, process: window.process)
                return .told(ComputerUseWording.typed(text.count))
            }

        case .key(let window, let chord):
            events.key(chord, process: window.process)
            return .told(ComputerUseWording.pressed(chord))

        case .scroll(let window, let aim, let dx, let dy):
            guard let point = aim.point, window.frame.contains(point) else {
                return .refused("That element has no place on screen to scroll at. Nothing was done.")
            }
            events.scroll(at: point, dx: dx, dy: dy, process: window.process)
            return .told(ComputerUseWording.scrolled(aim, dx: dx, dy: dy))
        }
    }
}
