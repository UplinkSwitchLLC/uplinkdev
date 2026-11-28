import Foundation

public enum ComputerUseTarget: Sendable, Equatable {
    case element(String)
    case pixel(x: Double, y: Double)

    public static let schema = JSONValue.object([
        "description": .string(
            "Either an element id from the last computer_tree, such as \"ax:12\", or a point in the last "
                + "computer_screenshot of the same window, in that picture's pixels, as {\"x\": 120, \"y\": 48}."
        ),
        "oneOf": .array([
            .object(["type": .string("string")]),
            .object([
                "type": .string("object"),
                "properties": .object([
                    "x": .object(["type": .string("number")]),
                    "y": .object(["type": .string("number")]),
                ]),
                "required": .array([.string("x"), .string("y")]),
            ]),
        ]),
    ])

    public static func parse(_ raw: JSONValue?, tool: String) -> Result<ComputerUseTarget, PaneRefusal> {
        switch raw {
        case .string(let text)?:
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            guard ComputerUseTreeSnapshot.number(in: trimmed) != nil else {
                return .failure(PaneRefusal(
                    "'\(trimmed)' is not an element id. \(tool) takes an id like ax:12 from computer_tree, "
                        + "or a point as {\"x\": 120, \"y\": 48} in the last picture's pixels."
                ))
            }
            return .success(.element(trimmed))
        case .object(let fields)?:
            guard let x = fields["x"]?.doubleValue, let y = fields["y"]?.doubleValue, x.isFinite, y.isFinite else {
                return .failure(PaneRefusal("A point needs a number for both 'x' and 'y', in the last picture's pixels."))
            }
            return .success(.pixel(x: x, y: y))
        default:
            return .failure(PaneRefusal(
                "\(tool) needs a 'target': an element id like ax:12 from computer_tree, "
                    + "or a point as {\"x\": 120, \"y\": 48} in the last picture's pixels. "
                    + "A bare screen position is not accepted."
            ))
        }
    }

    public func aim(
        in window: ComputerUseWindow, tree: ComputerUseTreeSnapshot?, shot: ComputerUseShot?
    ) -> Result<ComputerUseAim, PaneRefusal> {
        switch self {
        case .element(let raw):
            guard let tree else { return .failure(PaneRefusal(ComputerUseTreeSnapshot.unreadRefusal)) }
            return tree.element(raw, in: window).map(ComputerUseAim.element)
        case .pixel(let x, let y):
            guard let shot else { return .failure(PaneRefusal(ComputerUseShot.unseenRefusal)) }
            return shot.screenPoint(x: x, y: y, in: window).map(ComputerUseAim.point)
        }
    }
}
