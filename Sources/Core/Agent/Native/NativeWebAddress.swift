import Darwin
import Foundation

public enum NativeWebAddress {
    public enum Address: Sendable, Hashable {
        case v4([UInt8])
        case v6([UInt8])
    }

    public typealias Resolver = @Sendable (String) async -> [Address]

    public static let system: Resolver = { host in
        await Task.detached { resolve(host) }.value
    }

    public static func resolve(_ host: String) -> [Address] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return [] }
        defer { freeaddrinfo(first) }
        var found: [Address] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let entry = cursor {
            if let socket = entry.pointee.ai_addr {
                switch Int32(socket.pointee.sa_family) {
                case AF_INET:
                    let bytes = socket.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { pointer in
                        withUnsafeBytes(of: pointer.pointee.sin_addr) { Array($0) }
                    }
                    found.append(.v4(bytes))
                case AF_INET6:
                    let bytes = socket.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { pointer in
                        withUnsafeBytes(of: pointer.pointee.sin6_addr) { Array($0) }
                    }
                    found.append(.v6(bytes))
                default:
                    break
                }
            }
            cursor = entry.pointee.ai_next
        }
        return found
    }

    public static func parse(_ text: String) -> Address? {
        var bare = text
        if let zone = bare.firstIndex(of: "%") { bare = String(bare[..<zone]) }
        var v4 = in_addr()
        if inet_pton(AF_INET, bare, &v4) == 1 { return .v4(withUnsafeBytes(of: v4) { Array($0) }) }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, bare, &v6) == 1 { return .v6(withUnsafeBytes(of: v6) { Array($0) }) }
        return nil
    }

    public static func connectionRefusal(_ remote: String?, host: String) -> String? {
        guard let remote, let address = parse(remote), !isPublic(address) else { return nil }
        return "\(host) answered from \(remote), a private, loopback, link-local or reserved address, so what it "
            + "sent was not read. Nothing from it is shown."
    }

    public static func isPublic(_ address: Address) -> Bool {
        switch address {
        case .v4(let bytes): return bytes.count == 4 && isPublicV4(bytes)
        case .v6(let bytes): return bytes.count == 16 && isPublicV6(bytes)
        }
    }

    static func isPublicV4(_ bytes: [UInt8]) -> Bool {
        let (a, b, c) = (bytes[0], bytes[1], bytes[2])
        switch a {
        case 0, 10, 127: return false
        case 100 where (64 ... 127).contains(b): return false
        case 169 where b == 254: return false
        case 172 where (16 ... 31).contains(b): return false
        case 192 where b == 168: return false
        case 192 where b == 0 && (c == 0 || c == 2): return false
        case 198 where b == 18 || b == 19: return false
        case 198 where b == 51 && c == 100: return false
        case 203 where b == 0 && c == 113: return false
        case 224...: return false
        default: return true
        }
    }

    static func isPublicV6(_ bytes: [UInt8]) -> Bool {
        let head = bytes.prefix(10)
        if head.allSatisfy({ $0 == 0 }) {
            if bytes[10] == 0xFF && bytes[11] == 0xFF { return isPublicV4(Array(bytes[12...])) }
            return false
        }
        if bytes[0] == 0xFF { return false }
        if bytes[0] & 0xFE == 0xFC { return false }
        if bytes[0] == 0xFE && bytes[1] & 0x80 == 0x80 { return false }
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0D && bytes[3] == 0xB8 { return false }
        if bytes[0] == 0x01 && bytes[1...7].allSatisfy({ $0 == 0 }) { return false }
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B {
            return isPublicV4(Array(bytes[12...]))
        }
        if bytes[0] == 0x20 && bytes[1] == 0x02 { return isPublicV4(Array(bytes[2 ... 5])) }
        return true
    }

    public static func refusal(for url: URL, resolver: Resolver) async -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return "Only http and https addresses are fetched, so \(url.absoluteString) was not."
        }
        guard url.user == nil, url.password == nil else {
            return "An address with a user name or password in it is not fetched."
        }
        guard var host = url.host(percentEncoded: false), !host.isEmpty else {
            return "\(url.absoluteString) has no host."
        }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        let addresses = await resolver(host)
        guard !addresses.isEmpty else { return "\(host) did not resolve to any address." }
        guard addresses.allSatisfy(isPublic) else {
            return "\(host) resolves to a private, loopback, link-local or reserved address, and web_fetch reaches "
                + "only the public internet. Nothing was fetched."
        }
        return nil
    }
}
