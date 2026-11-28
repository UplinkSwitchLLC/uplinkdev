import Foundation

public struct ACPAgentCapabilities: Sendable, Hashable {
    public enum ResumeMethod: String, Sendable, Hashable {
        case resume = "session/resume"
        case load = "session/load"
    }

    public let agentName: String
    public let agentVersion: String
    public let loadsSessions: Bool
    public let advertisesSessionCapabilities: Bool
    public let resumes: Bool
    public let closes: Bool
    public let takesHTTPServers: Bool
    public let takesSSEServers: Bool

    public init(
        agentName: String = "",
        agentVersion: String = "",
        loadsSessions: Bool = false,
        advertisesSessionCapabilities: Bool = false,
        resumes: Bool = false,
        closes: Bool = false,
        takesHTTPServers: Bool = false,
        takesSSEServers: Bool = false
    ) {
        self.agentName = agentName
        self.agentVersion = agentVersion
        self.loadsSessions = loadsSessions
        self.advertisesSessionCapabilities = advertisesSessionCapabilities
        self.resumes = resumes
        self.closes = closes
        self.takesHTTPServers = takesHTTPServers
        self.takesSSEServers = takesSSEServers
    }

    public var resumeMethod: ResumeMethod {
        !resumes && loadsSessions ? .load : .resume
    }

    public var closesSessions: Bool { closes || !advertisesSessionCapabilities }

    public static func decode(_ result: JSONValue) -> ACPAgentCapabilities {
        let agent = result["agentCapabilities"] ?? .null
        let session = agent["sessionCapabilities"]
        return ACPAgentCapabilities(
            agentName: result["agentInfo"]?["name"]?.stringValue ?? "",
            agentVersion: result["agentInfo"]?["version"]?.stringValue ?? "",
            loadsSessions: agent["loadSession"]?.boolValue ?? false,
            advertisesSessionCapabilities: session?.objectValue != nil,
            resumes: session?["resume"] != nil,
            closes: session?["close"] != nil,
            takesHTTPServers: agent["mcpCapabilities"]?["http"]?.boolValue ?? false,
            takesSSEServers: agent["mcpCapabilities"]?["sse"]?.boolValue ?? false
        )
    }
}
