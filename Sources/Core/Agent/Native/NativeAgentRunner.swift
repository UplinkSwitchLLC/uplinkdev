import Foundation

public struct NativeAgentRunnerUnbuilt: Error, CustomStringConvertible {
    public var description: String { "The UplinkDev Agent cannot run a turn in this build yet." }
}

public actor NativeAgentRunner: SessionRunner {
    public nonisolated let agentKind = AgentKind.native
    public nonisolated let workspacePath: String
    public nonisolated let sessionID: SessionID

    private let session: Session
    private let store: Store
    private let gateway: GatewayLaunch?
    private let sink = AgentPresentationFeed()

    public init(
        workspacePath: String,
        session: Session,
        store: Store,
        segmentID: SessionSegmentID,
        bridge: BridgeHandle? = nil,
        gitHub: GitHubLogin = .thisMac,
        gateway: GatewayLaunch? = nil
    ) {
        self.workspacePath = workspacePath
        self.sessionID = session.id
        self.session = session
        self.store = store
        self.gateway = gateway
    }

    public nonisolated var events: AsyncStream<AgentEvent> { sink.stream() }

    public var isProcessAlive: Bool { false }

    public var hasStoppedWriting: Bool { true }

    public func send(_ text: String, recording: Data?) async throws {
        throw NativeAgentRunnerUnbuilt()
    }

    public nonisolated func cancelNow() {}

    public nonisolated func terminateNow() {}

    public func answer(requestID: String, decision: PermissionDecision) async {}
}
