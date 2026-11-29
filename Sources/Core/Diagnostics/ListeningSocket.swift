import Foundation

public struct ListeningSocket: Sendable, Hashable {
    public var pid: Int32
    public var command: String
    public var address: String
    public var port: Int

    public init(pid: Int32, command: String, address: String, port: Int) {
        self.pid = pid
        self.command = command
        self.address = address
        self.port = port
    }

    public var browserAddress: String? {
        if ["*", "127.0.0.1", "::1", "0.0.0.0", "::", "localhost"].contains(address) { return "http://localhost:\(port)" }
        if address.hasPrefix("127.") { return "http://\(address):\(port)" }
        return nil
    }
}

public enum ListeningSockets {
    public static let executable = "/usr/sbin/lsof"
    public static let arguments = ["-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pcn", "+c", "0"]
    public static let timeout: Duration = .seconds(4)

    public static func parse(_ output: String) -> [ListeningSocket] {
        var sockets: [ListeningSocket] = []
        var seen = Set<ListeningSocket>()
        var pid: Int32?
        var command = ""
        for line in output.split(whereSeparator: \.isNewline) {
            guard let field = line.first else { continue }
            let value = String(line.dropFirst())
            switch field {
            case "p":
                pid = Int32(value).flatMap { $0 > 0 ? $0 : nil }
                command = ""
            case "c":
                command = value
            case "n":
                guard let pid, let (address, port) = endpoint(value) else { continue }
                let socket = ListeningSocket(pid: pid, command: command, address: address, port: port)
                if seen.insert(socket).inserted { sockets.append(socket) }
            default:
                continue
            }
        }
        return sockets
    }

    static func endpoint(_ name: String) -> (String, Int)? {
        guard !name.contains("->"), let colon = name.lastIndex(of: ":") else { return nil }
        guard let port = Int(name[name.index(after: colon)...]), (1...65_535).contains(port) else { return nil }
        var address = String(name[..<colon])
        if address.hasPrefix("["), address.hasSuffix("]") { address = String(address.dropFirst().dropLast()) }
        guard !address.isEmpty, !address.contains(where: \.isWhitespace) else { return nil }
        return (address, port)
    }

    public static func scan() async -> Result<[ListeningSocket], DiagnosticsTrouble> {
        let result: ShellResult
        do {
            result = try await Shell.run(executable, arguments, timeout: timeout)
        } catch ShellFailure.timedOut {
            return .failure(.listenersTimedOut)
        } catch {
            return .failure(.listenersUnreadable(error.readableMessage))
        }
        if result.ok { return .success(parse(result.stdout)) }
        if result.status == 1, result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .success([])
        }
        return .failure(.listenersUnreadable(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)))
    }
}
