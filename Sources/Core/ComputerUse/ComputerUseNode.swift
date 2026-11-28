import Foundation

public struct ComputerUseNode: Sendable, Equatable {
    public var role: String
    public var subrole: String?
    public var title: String?
    public var detail: String?
    public var identifier: String?
    public var value: String?
    public var frame: ComputerUseRect?
    public var isEnabled: Bool
    public var canPress: Bool
    public var children: [ComputerUseNode]

    public init(
        role: String, subrole: String? = nil, title: String? = nil, detail: String? = nil,
        identifier: String? = nil, value: String? = nil,
        frame: ComputerUseRect? = nil, isEnabled: Bool = true, canPress: Bool = false,
        children: [ComputerUseNode] = []
    ) {
        self.role = role
        self.subrole = subrole
        self.title = title
        self.detail = detail
        self.identifier = identifier
        self.value = value
        self.frame = frame
        self.isEnabled = isEnabled
        self.canPress = canPress
        self.children = children
    }

    public static let nodeLimit = 500

    public static let textLimit = 200
}

public struct ComputerUseElement: Sendable, Hashable {
    public var path: [Int]
    public var role: String
    public var frame: ComputerUseRect?
    public var fingerprint: ComputerUseFingerprint

    public init(path: [Int], role: String, frame: ComputerUseRect?, fingerprint: ComputerUseFingerprint? = nil) {
        self.path = path
        self.role = role
        self.frame = frame
        self.fingerprint = fingerprint ?? ComputerUseFingerprint(role: role, frame: frame)
    }
}
