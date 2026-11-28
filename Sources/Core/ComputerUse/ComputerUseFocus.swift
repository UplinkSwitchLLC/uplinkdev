import Foundation

public enum ComputerUseFocus: Sendable, Equatable {
    case secure
    case plain
    case unknown

    public init(isSecure: Bool?) {
        switch isSecure {
        case .some(true): self = .secure
        case .some(false): self = .plain
        case .none: self = .unknown
        }
    }
}
