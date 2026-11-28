import Foundation

public struct ComputerUseTreeSnapshot: Sendable, Equatable {
    public let window: UInt32
    public let generation: Int
    public private(set) var isStale = false
    let elements: [Int: ComputerUseElement]
    let rendered: JSONValue
    let isCut: Bool

    public static let prefix = "ax:"

    public static func id(_ number: Int) -> String { prefix + String(number) }

    public static func build(_ root: ComputerUseNode, window: ComputerUseWindow, generation: Int) -> ComputerUseTreeSnapshot {
        var builder = Builder(origin: window.frame, isBrowser: ComputerUsePolicy.isBrowser(window.bundle))
        let rendered = builder.visit(root, path: [])
        return ComputerUseTreeSnapshot(
            window: window.number, generation: generation, elements: builder.elements,
            rendered: rendered ?? .object([:]), isCut: builder.isCut
        )
    }

    public mutating func markStale() {
        isStale = true
    }

    public var count: Int { elements.count }

    public static func number(in raw: String) -> Int? {
        guard raw.hasPrefix(prefix), let number = Int(raw.dropFirst(prefix.count)), number > 0 else { return nil }
        return number
    }

    public func element(_ raw: String, in window: ComputerUseWindow) -> Result<ComputerUseElement, PaneRefusal> {
        guard let number = Self.number(in: raw) else {
            return .failure(PaneRefusal(
                "'\(raw)' is not an element id. Ids look like ax:12 and come from the last computer_tree."
            ))
        }
        guard self.window == window.number else {
            return .failure(PaneRefusal(
                "The last tree was read from window \(self.window), not window \(window.number). "
                    + "Call computer_tree on window \(window.number) and use an id from that."
            ))
        }
        guard !isStale else { return .failure(PaneRefusal(Self.staleRefusal)) }
        guard let element = elements[number] else {
            return .failure(PaneRefusal(
                "There is no \(raw) in the last tree, which numbered \(elements.count) elements. Call computer_tree again."
            ))
        }
        return .success(element)
    }

    public static let staleRefusal = "The tree those ids came from is out of date: an action since may have changed the window. "
        + "Nothing was done. Call computer_tree again and use an id from the new one."

    public static let unreadRefusal = "There is no tree to take an id from in this workspace. Call computer_tree on the window first."

    private struct Builder {
        let origin: ComputerUseRect
        let isBrowser: Bool
        var elements: [Int: ComputerUseElement] = [:]
        var isCut = false

        mutating func visit(_ node: ComputerUseNode, path: [Int]) -> JSONValue? {
            guard elements.count < ComputerUseNode.nodeLimit else {
                isCut = true
                return nil
            }
            let number = elements.count + 1
            var fields: [String: JSONValue] = [
                "id": .string(ComputerUseTreeSnapshot.id(number)),
                "role": .string(node.role),
            ]
            elements[number] = ComputerUseElement(
                path: path, role: node.role, frame: node.frame, fingerprint: ComputerUseFingerprint(node)
            )
            if let frame = node.frame { fields["frame"] = frame.relative(to: origin).json }
            if let subrole = node.subrole, !subrole.isEmpty { fields["subrole"] = .string(subrole) }
            if let title = Self.text(node.title) { fields["title"] = .string(title) }
            if ComputerUsePolicy.isSecure(role: node.role, subrole: node.subrole) {
                fields["value"] = .string("(a password field: its value is never read)")
            } else if isBrowser, ComputerUsePolicy.looksSensitive(node), let value = node.value, !value.isEmpty {
                fields["value"] = .string("(hidden by UplinkDev: \(value.count) characters)")
            } else if let value = Self.text(node.value) {
                fields["value"] = .string(value)
            }
            if !node.isEnabled { fields["enabled"] = .bool(false) }
            if node.canPress { fields["pressable"] = .bool(true) }
            var children: [JSONValue] = []
            for (index, child) in node.children.enumerated() {
                guard let rendered = visit(child, path: path + [index]) else { break }
                children.append(rendered)
            }
            if !children.isEmpty { fields["children"] = .array(children) }
            return .object(fields)
        }

        private static func text(_ raw: String?) -> String? {
            guard let raw else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            guard trimmed.count > ComputerUseNode.textLimit else { return trimmed }
            return String(trimmed.prefix(ComputerUseNode.textLimit)) + "…"
        }
    }
}
