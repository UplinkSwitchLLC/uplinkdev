import Foundation

public protocol NativeMCPConnection: Sendable {
    func tools() async throws -> [NativeMCPClient.Tool]
    func call(_ name: String, arguments: GatewayJSON) async throws -> NativeToolOutcome
    func stop() async
}

public struct NativeHubTool: Sendable {
    public let modelName: String
    public let server: String
    public let tool: NativeMCPClient.Tool
    public let connection: any NativeMCPConnection

    public init(server: String, tool: NativeMCPClient.Tool, connection: any NativeMCPConnection) {
        self.modelName = Self.modelName(server: server, tool: tool.name)
        self.server = server
        self.tool = tool
        self.connection = connection
    }

    public static let longestName = 64

    public static func modelName(server: String, tool: String) -> String {
        let safe = String(String.UnicodeScalarView(tool.unicodeScalars.map { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-") ? scalar : "_"
        }))
        return NativeToolKind.hubPrefix + server + "__" + safe
    }

    public var definition: GatewayTool {
        GatewayTool(name: modelName, description: tool.description, schema: tool.schema)
    }

    public var isOfferable: Bool { modelName.count <= Self.longestName }
}
