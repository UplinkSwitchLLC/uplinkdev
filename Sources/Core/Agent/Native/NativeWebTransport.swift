import Foundation

public struct NativeWebResponse: Sendable, Hashable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data
    public var wasCut: Bool

    public init(status: Int, headers: [String: String] = [:], body: Data = Data(), wasCut: Bool = false) {
        self.status = status
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }) { first, _ in first }
        self.body = body
        self.wasCut = wasCut
    }

    public var contentType: String {
        (headers["content-type"] ?? "").split(separator: ";").first.map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        } ?? ""
    }
}

public protocol NativeWebTransport: Sendable {
    func get(_ url: URL, headers: [String: String], byteLimit: Int, timeout: Duration) async throws -> NativeWebResponse
}

public final class NativeURLSessionTransport: NSObject, NativeWebTransport, Sendable {
    public static let shared = NativeURLSessionTransport()

    private let session: URLSession

    override public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCredentialStorage = nil
        let delegate = RedirectRefusal()
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        super.init()
    }

    public func get(_ url: URL, headers: [String: String], byteLimit: Int, timeout: Duration) async throws -> NativeWebResponse {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = Double(timeout.components.seconds)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let session = session
        let prepared = request
        return try await withThrowingTaskGroup(of: NativeWebResponse?.self) { group in
            group.addTask { try await Self.read(prepared, in: session, byteLimit: byteLimit) }
            group.addTask {
                try await Task.sleep(for: timeout)
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let response = first else {
                throw NativeToolFailure("\(url.absoluteString) did not answer within \(timeout.components.seconds) seconds.")
            }
            return response
        }
    }

    private static func read(_ request: URLRequest, in session: URLSession, byteLimit: Int) async throws -> NativeWebResponse {
        let (bytes, response) = try await session.bytes(for: request)
        let http = response as? HTTPURLResponse
        var body = Data()
        var wasCut = false
        for try await byte in bytes {
            if body.count >= byteLimit {
                wasCut = true
                bytes.task.cancel()
                break
            }
            body.append(byte)
        }
        var fields: [String: String] = [:]
        for (key, value) in http?.allHeaderFields ?? [:] {
            if let key = key as? String, let value = value as? String { fields[key] = value }
        }
        return NativeWebResponse(status: http?.statusCode ?? 0, headers: fields, body: body, wasCut: wasCut)
    }

    private final class RedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            nil
        }
    }
}
