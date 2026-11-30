import Foundation
import Security
import Synchronization

public enum GatewaySecretError: Error, Equatable, Sendable {
    case keychain(Int32)

    public var readableMessage: String {
        switch self {
        case .keychain(let status):
            let said = SecCopyErrorMessageString(status, nil) as String? ?? "status \(status)"
            return "The keychain refused: \(said)"
        }
    }
}

public struct GatewaySecrets: Sendable {
    public static let service = "UplinkDev Gateway"

    public static func service(forBundleIdentifier identifier: String?) -> String {
        switch identifier {
        case Store.primaryBundleIdentifier: service
        case .some(let other) where !other.isEmpty: "\(service) (\(other))"
        default: "\(service) (unbundled)"
        }
    }

    public static var ownService: String {
        service(forBundleIdentifier: Bundle.main.bundleIdentifier)
    }

    public var read: @Sendable (_ reference: String) -> String?
    public var write: @Sendable (_ reference: String, _ secret: String) throws -> Void
    public var delete: @Sendable (_ reference: String) throws -> Void

    public init(
        read: @escaping @Sendable (String) -> String?,
        write: @escaping @Sendable (String, String) throws -> Void,
        delete: @escaping @Sendable (String) throws -> Void
    ) {
        self.read = read
        self.write = write
        self.delete = delete
    }

    public func has(_ reference: String?) -> Bool {
        guard let reference, !reference.isEmpty else { return false }
        return read(reference)?.isEmpty == false
    }

    public static func reference(for provider: GatewayProviderID) -> String {
        "provider.\(provider.rawValue)"
    }

    public static let isolationVariable = "UD_GATEWAY_SECRETS"

    private static let isolated = GatewaySecrets.inMemory()

    public static func isIsolated(_ environment: [String: String]) -> Bool {
        environment[isolationVariable] == "memory"
    }

    public static func keychain(
        service: String = GatewaySecrets.ownService,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> GatewaySecrets {
        if isIsolated(environment) { return isolated }
        return GatewaySecrets(
            read: { reference in
                var found: AnyObject?
                let status = SecItemCopyMatching(query(service, reference).merging([
                    kSecReturnData as String: true,
                    kSecMatchLimit as String: kSecMatchLimitOne,
                ]) { _, new in new } as CFDictionary, &found)
                guard status == errSecSuccess, let data = found as? Data else { return nil }
                return String(data: data, encoding: .utf8)
            },
            write: { reference, secret in
                let data = Data(secret.utf8)
                let update = SecItemUpdate(
                    query(service, reference) as CFDictionary,
                    [kSecValueData as String: data] as CFDictionary
                )
                if update == errSecSuccess { return }
                guard update == errSecItemNotFound else { throw GatewaySecretError.keychain(update) }
                let add = SecItemAdd(query(service, reference).merging([
                    kSecValueData as String: data,
                    kSecAttrLabel as String: "\(service): \(reference)",
                ]) { _, new in new } as CFDictionary, nil)
                guard add == errSecSuccess else { throw GatewaySecretError.keychain(add) }
            },
            delete: { reference in
                let status = SecItemDelete(query(service, reference) as CFDictionary)
                guard status == errSecSuccess || status == errSecItemNotFound else {
                    throw GatewaySecretError.keychain(status)
                }
            }
        )
    }

    private static func query(_ service: String, _ reference: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: reference,
        ]
    }

    public static func inMemory(_ initial: [String: String] = [:]) -> GatewaySecrets {
        let held = Mutex(initial)
        return GatewaySecrets(
            read: { reference in held.withLock { $0[reference] } },
            write: { reference, secret in held.withLock { $0[reference] = secret } },
            delete: { reference in held.withLock { $0[reference] = nil } }
        )
    }
}
