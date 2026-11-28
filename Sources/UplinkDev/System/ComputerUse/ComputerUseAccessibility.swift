import ApplicationServices
import Core

enum ComputerUsePress: Equatable {
    case pressed
    case cannotPress
    case gone
}

protocol ComputerUseAccessibility: Sendable {
    func tree(of window: ComputerUseWindow, maxDepth: Int) -> ComputerUseNode?
    func press(_ element: ComputerUseElement, in window: ComputerUseWindow) -> ComputerUsePress
    func focus(in window: ComputerUseWindow) -> ComputerUseFocus
}

struct SystemAccessibility: ComputerUseAccessibility {
    private static let timeout: Float = 1

    func tree(of window: ComputerUseWindow, maxDepth: Int) -> ComputerUseNode? {
        guard let root = Self.element(of: window) else { return nil }
        var budget = ComputerUseNode.nodeLimit
        return Self.node(root, depth: maxDepth, budget: &budget)
    }

    func press(_ element: ComputerUseElement, in window: ComputerUseWindow) -> ComputerUsePress {
        guard let root = Self.element(of: window),
              let found = Self.follow(element.path, from: root),
              element.fingerprint.matches(Self.fingerprint(of: found))
        else { return .gone }
        guard Self.actions(of: found).contains(kAXPressAction) else { return .cannotPress }
        return AXUIElementPerformAction(found, kAXPressAction as CFString) == .success ? .pressed : .cannotPress
    }

    func focus(in window: ComputerUseWindow) -> ComputerUseFocus {
        let app = AXUIElementCreateApplication(window.process)
        AXUIElementSetMessagingTimeout(app, Self.timeout)
        guard let focused = Self.value(app, kAXFocusedUIElementAttribute),
              CFGetTypeID(focused) == AXUIElementGetTypeID()
        else { return .unknown }
        let element = unsafeDowncast(focused, to: AXUIElement.self)
        return ComputerUseFocus(isSecure: ComputerUsePolicy.isSecure(
            role: Self.string(element, kAXRoleAttribute), subrole: Self.string(element, kAXSubroleAttribute)
        ))
    }

    private static func fingerprint(of element: AXUIElement) -> ComputerUseFingerprint {
        ComputerUseFingerprint(
            role: string(element, kAXRoleAttribute) ?? "AXUnknown",
            subrole: string(element, kAXSubroleAttribute),
            label: string(element, kAXTitleAttribute) ?? string(element, kAXDescriptionAttribute),
            identifier: string(element, kAXIdentifierAttribute),
            frame: frame(of: element)
        )
    }

    private static func element(of window: ComputerUseWindow) -> AXUIElement? {
        let app = AXUIElementCreateApplication(window.process)
        AXUIElementSetMessagingTimeout(app, timeout)
        let windows = children(app, kAXWindowsAttribute)
        let matched = windows.first { candidate in
            guard let frame = frame(of: candidate) else { return false }
            return abs(frame.x - window.frame.x) < 2 && abs(frame.y - window.frame.y) < 2
                && abs(frame.width - window.frame.width) < 2 && abs(frame.height - window.frame.height) < 2
        }
        return matched ?? windows.first { !window.title.isEmpty && string($0, kAXTitleAttribute) == window.title }
    }

    private static func follow(_ path: [Int], from root: AXUIElement) -> AXUIElement? {
        var current = root
        for index in path {
            let next = children(current, kAXChildrenAttribute)
            guard next.indices.contains(index) else { return nil }
            current = next[index]
        }
        return current
    }

    private static func node(_ element: AXUIElement, depth: Int, budget: inout Int) -> ComputerUseNode {
        budget -= 1
        let role = string(element, kAXRoleAttribute) ?? "AXUnknown"
        let subrole = string(element, kAXSubroleAttribute)
        let secure = ComputerUsePolicy.isSecure(role: role, subrole: subrole)
        var node = ComputerUseNode(
            role: role,
            subrole: subrole,
            title: string(element, kAXTitleAttribute) ?? string(element, kAXDescriptionAttribute),
            detail: string(element, kAXDescriptionAttribute),
            identifier: string(element, kAXIdentifierAttribute),
            value: secure ? nil : text(element, kAXValueAttribute),
            frame: frame(of: element),
            isEnabled: (value(element, kAXEnabledAttribute) as? Bool) ?? true,
            canPress: actions(of: element).contains(kAXPressAction)
        )
        guard depth > 1 else { return node }
        for child in children(element, kAXChildrenAttribute) {
            guard budget > 0 else { break }
            node.children.append(Self.node(child, depth: depth - 1, budget: &budget))
        }
        return node
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    private static func text(_ element: AXUIElement, _ attribute: String) -> String? {
        switch value(element, attribute) {
        case let text as String: text
        case let number as NSNumber: number.stringValue
        default: nil
        }
    }

    private static func children(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
        guard let listed = value(element, attribute), CFGetTypeID(listed) == CFArrayGetTypeID() else { return [] }
        let array = unsafeDowncast(listed, to: CFArray.self)
        return (0..<CFArrayGetCount(array)).compactMap { index in
            guard let raw = CFArrayGetValueAtIndex(array, index) else { return nil }
            let item = Unmanaged<CFTypeRef>.fromOpaque(raw).takeUnretainedValue()
            guard CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
            return unsafeDowncast(item, to: AXUIElement.self)
        }
    }

    private static func actions(of element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success, let names else { return [] }
        return (names as? [String]) ?? []
    }

    private static func frame(of element: AXUIElement) -> ComputerUseRect? {
        guard let position = value(element, kAXPositionAttribute), let size = value(element, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var point = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(position, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeDowncast(size, to: AXValue.self), .cgSize, &extent)
        else { return nil }
        return ComputerUseRect(x: point.x, y: point.y, width: extent.width, height: extent.height)
    }
}
