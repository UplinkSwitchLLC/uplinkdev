import CoreGraphics
import Core

protocol ComputerUseEvents: Sendable {
    func click(at point: ComputerUsePoint, process: Int32)
    func key(_ chord: ComputerUseChord, process: Int32)
    func type(_ text: String, process: Int32)
    func scroll(at point: ComputerUsePoint, dx: Int, dy: Int, process: Int32)
}

struct ProcessEvents: ComputerUseEvents {
    private static let chunk = 16

    private var source: CGEventSource? { CGEventSource(stateID: .privateState) }

    func click(at point: ComputerUsePoint, process: Int32) {
        let location = CGPoint(x: point.x, y: point.y)
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: location, mouseButton: .left)
            event?.setIntegerValueField(.mouseEventClickState, value: 1)
            event?.postToPid(process)
        }
    }

    func key(_ chord: ComputerUseChord, process: Int32) {
        let flags = CGEventFlags(rawValue: chord.flags)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: chord.keyCode, keyDown: down)
            event?.flags = flags
            event?.postToPid(process)
        }
    }

    func type(_ text: String, process: Int32) {
        let units = Array(text.utf16)
        var start = 0
        while start < units.count {
            let end = min(start + Self.chunk, units.count)
            let piece = Array(units[start..<end])
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                event?.flags = []
                event?.keyboardSetUnicodeString(stringLength: piece.count, unicodeString: piece)
                event?.postToPid(process)
            }
            start = end
        }
    }

    func scroll(at point: ComputerUsePoint, dx: Int, dy: Int, process: Int32) {
        let event = CGEvent(
            scrollWheelEvent2Source: source, units: .line, wheelCount: 2,
            wheel1: Int32(-dy), wheel2: Int32(-dx), wheel3: 0
        )
        event?.location = CGPoint(x: point.x, y: point.y)
        event?.postToPid(process)
    }
}
