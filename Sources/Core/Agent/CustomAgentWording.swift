import Foundation

public enum CustomAgentWording {
    public static let sectionTitle = "Custom agents"
    public static let sectionFooter = "Any command line agent that speaks the Agent Client Protocol over stdio can run a chat. "
        + "A value written keychain:<reference> is read from the UplinkDev Gateway keychain item of that name when the agent starts."
    public static let emptyList = "No custom agents yet."
    public static let found = "Found"
    public static let notFound = "Not found"
    public static let testing = "Talking to the agent..."
    public static let notSaved = "The custom agents could not be stored."
    public static let addAgent = "Add Agent\u{2026}"
    public static let argumentsHint = "Separated by spaces, for example acp"
    public static let secretHint = "Stored in the keychain when saved"
    public static let gatewayHint = "Only needed to route this agent through the UplinkDev gateway"

    public static func secretNotStored(_ variable: String) -> String {
        "The keychain refused to store \(variable)."
    }

    public static func secretsNotForgotten(_ name: String) -> String {
        "The keychain kept the secrets of \(name)."
    }

    public static func arguments(from text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    public static func text(of arguments: [String]) -> String {
        arguments.joined(separator: " ")
    }

    public static func status(of agent: CustomAgent) -> String {
        agent.resolvedExecutable == nil ? notFound : found
    }

    public static func mechanismLabel(_ mechanism: CustomAgent.ModelMechanism) -> String {
        switch mechanism {
        case .none: "None, the agent picks"
        case .configOption: "Session option (set_config_option)"
        case .flag: "Command line flag"
        }
    }

    public static func problems(with agent: CustomAgent) -> [String] {
        var problems: [String] = []
        if agent.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            problems.append("Give the agent a name.")
        }
        if agent.executable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            problems.append("Name the executable, as a path or a command on the PATH.")
        }
        if case .flag(let flag) = agent.modelMechanism, flag.trimmingCharacters(in: .whitespaces).isEmpty {
            problems.append("Name the flag that chooses the model, for example --model.")
        }
        for name in agent.environment.keys.sorted() where !isVariableName(name) {
            problems.append("\(name.isEmpty ? "An empty name" : name) is not an environment variable name.")
        }
        for name in agent.environment.keys.sorted() {
            let value = agent.environment[name] ?? ""
            if value.hasPrefix(CustomAgent.keychainPrefix), value.count == CustomAgent.keychainPrefix.count {
                problems.append("\(name) names the keychain but no reference after keychain:.")
            }
        }
        for variable in [agent.gatewayVariable, agent.gatewayBaseURLVariable, agent.gatewayTokenVariable] {
            if let name = CustomAgent.named(variable), !isVariableName(name) {
                problems.append("\(name) is not an environment variable name.")
            }
        }
        if (CustomAgent.named(agent.gatewayBaseURLVariable) == nil) != (CustomAgent.named(agent.gatewayTokenVariable) == nil) {
            problems.append("The gateway needs both a base URL variable and a key variable, or neither.")
        }
        return problems
    }

    public static func duplicateName(_ name: String) -> String {
        "Another custom agent is already called \(name)."
    }

    public static func handshakeSucceeded(name: String, version: String) -> String {
        let named = name.isEmpty ? "The agent" : name
        return version.isEmpty ? "\(named) answered." : "\(named) \(version) answered."
    }

    public static func handshakeFailed(_ reason: String) -> String {
        "The agent did not answer: \(reason)"
    }

    public static func modelName(agent: CustomAgent, model: String) -> String {
        model.isEmpty ? agent.name : "\(agent.name): \(model)"
    }

    static func isVariableName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first,
              CharacterSet.letters.contains(first) || first == "_" else { return false }
        return name.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_") }
    }
}
