import Foundation

extension CustomAgent {
    public func secretReference(for variable: String) -> String {
        "agent.\(id.rawValue).\(variable)"
    }

    public func storingSecret(_ secret: String, as variable: String, in secrets: GatewaySecrets) throws -> CustomAgent {
        let reference = secretReference(for: variable)
        try secrets.write(reference, secret)
        var stored = self
        stored.environment[variable] = Self.keychainPrefix + reference
        return stored
    }

    public func forgettingSecrets(in secrets: GatewaySecrets) throws {
        for value in environment.values where value.hasPrefix(Self.keychainPrefix + "agent.\(id.rawValue).") {
            try secrets.delete(String(value.dropFirst(Self.keychainPrefix.count)))
        }
    }
}
