import Foundation

public struct ComputerUseFingerprint: Sendable, Hashable {
    public let role: String
    public let subrole: String?
    public let label: String?
    public let identifier: String?
    public let frame: [Int]?

    public init(
        role: String, subrole: String? = nil, label: String? = nil, identifier: String? = nil, frame: ComputerUseRect?
    ) {
        self.role = role
        self.subrole = Self.trimmed(subrole)
        self.label = Self.trimmed(label)
        self.identifier = Self.trimmed(identifier)
        self.frame = frame.map { rect in
            [rect.x, rect.y, rect.width, rect.height].map { Int($0.rounded()) }
        }
    }

    public init(_ node: ComputerUseNode) {
        self.init(
            role: node.role, subrole: node.subrole, label: node.title ?? node.detail,
            identifier: node.identifier, frame: node.frame
        )
    }

    public func matches(_ found: ComputerUseFingerprint) -> Bool {
        self == found
    }

    private static func trimmed(_ raw: String?) -> String? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
