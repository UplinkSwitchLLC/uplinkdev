import Foundation

public struct WorkspaceReferenceContext: Sendable, Hashable {
    public var jiraSite: String?
    public var forge: ForgeRepository?

    public init(jiraSite: String? = nil, forge: ForgeRepository? = nil) {
        self.jiraSite = jiraSite
        self.forge = forge
    }
}

public enum WorkspaceReferenceParser {
    public static func parse(
        _ text: String, context: WorkspaceReferenceContext = WorkspaceReferenceContext()
    ) -> Result<WorkspaceReference, WorkspaceReferenceRefusal> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.empty) }
        guard trimmed.count <= WorkspaceReference.maximumURLLength else { return .failure(.tooLong) }
        if trimmed.contains("://") { return url(trimmed) }
        if let marker = trimmed.first, marker == "#" || marker == "!" {
            return number(String(trimmed.dropFirst()), marker: marker, given: trimmed, forge: context.forge)
        }
        if let parts = keyParts(trimmed) {
            guard let key = key(parts) else { return .failure(.notPositive) }
            return .success(WorkspaceReference(
                provider: .jira, kind: .issue, host: "", path: "", key: key
            ).resolved(jiraSite: context.jiraSite))
        }
        return .failure(.notAReference(trimmed))
    }

    public static func isReferenceShaped(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= WorkspaceReference.maximumURLLength else { return false }
        if trimmed.contains("://") { return true }
        if let marker = trimmed.first, marker == "#" || marker == "!" {
            let digits = trimmed.dropFirst()
            return !digits.isEmpty && digits.allSatisfy(isDigit)
        }
        return keyParts(trimmed) != nil
    }

    public static func isNumberShaped(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return isReferenceShaped(trimmed) && (trimmed.hasPrefix("#") || trimmed.hasPrefix("!"))
    }

    static func keyParts(_ text: Substring) -> (head: Substring, digits: Substring)? {
        guard let dash = text.lastIndex(of: "-") else { return nil }
        let head = text[..<dash]
        let digits = text[text.index(after: dash)...]
        guard let first = head.first, first.isASCII, first.isLetter,
              head.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }),
              !digits.isEmpty, digits.count <= 12, digits.allSatisfy(isDigit)
        else { return nil }
        return (head, digits)
    }

    static func keyParts(_ text: String) -> (head: Substring, digits: Substring)? {
        keyParts(Substring(text))
    }

    static func key(_ parts: (head: Substring, digits: Substring)) -> String? {
        guard let value = Int(parts.digits), value > 0 else { return nil }
        return parts.head.uppercased() + "-" + String(value)
    }

    private static func isDigit(_ character: Character) -> Bool {
        character.isASCII && character.isNumber
    }

    private static func positive(_ text: String) -> Int? {
        guard !text.isEmpty, text.count <= 12, text.allSatisfy(isDigit), let value = Int(text), value > 0 else {
            return nil
        }
        return value
    }

    private static func number(
        _ digits: String, marker: Character, given: String, forge: ForgeRepository?
    ) -> Result<WorkspaceReference, WorkspaceReferenceRefusal> {
        guard !digits.isEmpty, digits.allSatisfy(isDigit) else { return .failure(.notAReference(given)) }
        guard let value = positive(digits) else { return .failure(.notPositive) }
        guard let forge else { return .failure(.noProjectForge(given)) }
        let host = canonicalHost(forge.host)
        let path = (forge.owner + "/" + forge.name).lowercased()
        let base = "https://\(host)/\(path)"
        switch forge.kind {
        case .gitLab where marker == "!":
            return .success(WorkspaceReference(
                provider: .gitlab, kind: .mergeRequest, host: host, path: path, number: value,
                url: "\(base)/-/merge_requests/\(value)"
            ))
        case .gitLab:
            return .success(WorkspaceReference(
                provider: .gitlab, kind: .issue, host: host, path: path, number: value, url: "\(base)/-/issues/\(value)"
            ))
        case .gitHub:
            return .success(WorkspaceReference(
                provider: .github, kind: .pullRequest, host: host, path: path, number: value, url: "\(base)/pull/\(value)"
            ))
        case .bitbucket:
            return .success(WorkspaceReference(
                provider: .bitbucket, kind: .pullRequest, host: host, path: path, number: value,
                url: "\(base)/pull-requests/\(value)"
            ))
        }
    }

    private static func isPlainSegment(_ segment: String) -> Bool {
        segment != "." && segment != ".."
            && segment.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-._~+@:".contains($0)) }
    }

    static func canonicalHost(_ host: String) -> String {
        var host = host.lowercased()
        for prefix in ["www.", "ssh."] where host.hasPrefix(prefix) {
            host.removeFirst(prefix.count)
        }
        return host
    }

    private static func url(_ text: String) -> Result<WorkspaceReference, WorkspaceReferenceRefusal> {
        guard let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http"
        else { return .failure(.notWebAddress) }
        guard components.percentEncodedUser == nil, components.percentEncodedPassword == nil else {
            return .failure(.credentials)
        }
        guard let rawHost = components.host, !rawHost.isEmpty else { return .failure(.unknownRoute(host: "")) }
        let host = canonicalHost(rawHost)
        let authority = host + (components.port.map { ":\($0)" } ?? "")
        let parts = components.path.split(separator: "/").map(String.init)
        guard parts.allSatisfy(isPlainSegment) else { return .failure(.unknownRoute(host: host)) }
        let origin = "\(scheme)://\(authority)"

        if parts.count == 2, parts[0] == "browse", let found = keyParts(parts[1]) {
            guard let key = key(found) else { return .failure(.notPositive) }
            return .success(WorkspaceReference(
                provider: .jira, kind: .issue, host: authority, path: "", key: key, url: "\(origin)/browse/\(key)"
            ))
        }

        if host == "linear.app", parts.count >= 3, parts[1] == "issue", let found = keyParts(parts[2]) {
            guard let key = key(found) else { return .failure(.notPositive) }
            let organisation = parts[0].lowercased()
            return .success(WorkspaceReference(
                provider: .linear, kind: .issue, host: authority, path: organisation, key: key,
                url: "\(origin)/\(organisation)/issue/\(key)"
            ))
        }

        if let dash = parts.firstIndex(of: "-"), dash >= 2, parts.count >= dash + 3 {
            let marker = parts[dash + 1]
            let kind: WorkspaceReferenceKind? = switch marker {
            case "merge_requests": .mergeRequest
            case "issues", "work_items": .issue
            default: nil
            }
            if let kind {
                guard let value = positive(parts[dash + 2]) else { return .failure(.notPositive) }
                let path = parts[..<dash].joined(separator: "/").lowercased()
                return .success(WorkspaceReference(
                    provider: .gitlab, kind: kind, host: authority, path: path, number: value,
                    url: "\(origin)/\(path)/-/\(marker)/\(value)"
                ))
            }
        }

        if ForgeRepository.kind(ofHost: host) == .bitbucket, parts.count >= 4, parts[2] == "pull-requests" {
            guard let value = positive(parts[3]) else { return .failure(.notPositive) }
            let path = "\(parts[0])/\(parts[1])".lowercased()
            return .success(WorkspaceReference(
                provider: .bitbucket, kind: .pullRequest, host: authority, path: path, number: value,
                url: "\(origin)/\(path)/pull-requests/\(value)"
            ))
        }

        if host.contains("github"), parts.count >= 4, parts[2] == "pull" || parts[2] == "issues" {
            guard let value = positive(parts[3]) else { return .failure(.notPositive) }
            let path = "\(parts[0])/\(parts[1])".lowercased()
            let kind: WorkspaceReferenceKind = parts[2] == "pull" ? .pullRequest : .issue
            return .success(WorkspaceReference(
                provider: .github, kind: kind, host: authority, path: path, number: value,
                url: "\(origin)/\(path)/\(parts[2])/\(value)"
            ))
        }

        return .failure(.unknownRoute(host: host))
    }
}
