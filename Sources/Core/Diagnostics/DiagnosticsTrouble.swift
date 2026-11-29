import Foundation

public enum DiagnosticsTrouble: Error, Sendable, Equatable {
    case listenersTimedOut
    case listenersUnreadable(String)
    case processesUnreadable

    public var sentence: String {
        switch self {
        case .listenersTimedOut:
            "UplinkDev could not read which ports are listening: lsof did not answer within "
                + "\(ListeningSockets.timeout.components.seconds) seconds. Try again in a moment."
        case .listenersUnreadable(let detail):
            "UplinkDev could not read which ports are listening"
                + (detail.isEmpty ? "." : ": \(WorkspaceMessage.oneLine(detail))")
        case .processesUnreadable:
            "UplinkDev could not read the list of your processes from the kernel, so it cannot say which "
                + "workspace they belong to."
        }
    }
}
