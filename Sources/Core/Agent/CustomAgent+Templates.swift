import Foundation

extension CustomAgent {
    public struct Template: Sendable, Hashable, Identifiable {
        public let slug: String
        public let label: String
        public let name: String
        public let executable: String
        public let arguments: [String]
        public let modelMechanism: ModelMechanism
        public let approveEverythingArguments: [String]

        public var id: String { slug }

        public func agent(id: CustomAgentID = .new()) -> CustomAgent {
            CustomAgent(
                id: id,
                name: name,
                executable: executable,
                arguments: arguments,
                modelMechanism: modelMechanism,
                approveEverythingArguments: approveEverythingArguments
            )
        }

        public func applied(to agent: CustomAgent) -> CustomAgent {
            var filled = agent
            filled.name = name
            filled.executable = executable
            filled.arguments = arguments
            filled.modelMechanism = modelMechanism
            filled.approveEverythingArguments = approveEverythingArguments
            return filled
        }
    }

    public static let templates: [Template] = [
        Template(
            slug: "gemini",
            label: "Gemini CLI",
            name: "Gemini",
            executable: "gemini",
            arguments: ["--experimental-acp"],
            modelMechanism: .flag("--model"),
            approveEverythingArguments: ["--yolo"]
        ),
        Template(
            slug: "kiro",
            label: "Kiro CLI",
            name: "Kiro",
            executable: "kiro-cli",
            arguments: ["acp"],
            modelMechanism: .none,
            approveEverythingArguments: []
        ),
    ]
}
