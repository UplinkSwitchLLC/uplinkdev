import Foundation
import Synchronization

public struct GatewayUpstreamRequest: Sendable {
    public var url: URL
    public var method: String
    public var headers: GatewayHTTPHeaders
    public var body: Data
    public var timeout: TimeInterval

    public init(url: URL, method: String = "POST", headers: GatewayHTTPHeaders, body: Data = Data(), timeout: TimeInterval = 600) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }
}

public struct GatewayUpstreamResponse: Sendable {
    public static let nothingToCancel: @Sendable () -> Void = {}

    public var status: Int
    public var headers: GatewayHTTPHeaders
    public var body: AsyncThrowingStream<Data, Error>
    public var cancel: @Sendable () -> Void

    public init(
        status: Int,
        headers: GatewayHTTPHeaders,
        body: AsyncThrowingStream<Data, Error>,
        cancel: @escaping @Sendable () -> Void = GatewayUpstreamResponse.nothingToCancel
    ) {
        self.status = status
        self.headers = headers
        self.body = body
        self.cancel = cancel
    }

    public func collected(limit: Int = 64 * 1024 * 1024) async throws -> Data {
        var out = Data()
        for try await chunk in body {
            out.append(chunk)
            if out.count > limit {
                cancel()
                throw GatewayBodyTooLarge(limit: limit)
            }
        }
        return out
    }
}

public struct GatewayBodyTooLarge: Error, Sendable, Hashable, CustomStringConvertible {
    public let limit: Int

    public var description: String { "the provider's answer is larger than \(limit) bytes" }
}

public protocol GatewayUpstream: Sendable {
    func send(_ request: GatewayUpstreamRequest) async throws -> GatewayUpstreamResponse
}

public final class URLSessionUpstream: NSObject, GatewayUpstream, URLSessionDataDelegate {
    private struct Pending {
        var head: CheckedContinuation<GatewayUpstreamResponse, Error>?
        var body: GatewayUpstreamBody
    }

    private let pending = Mutex<[Int: Pending]>([:])
    private let session = Mutex<URLSession?>(nil)

    public override init() {
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 600
        configuration.timeoutIntervalForResource = 6 * 3_600
        configuration.httpMaximumConnectionsPerHost = 32
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        session.withLock { $0 = URLSession(configuration: configuration, delegate: self, delegateQueue: queue) }
    }

    var inFlight: Int { pending.withLock { $0.count } }

    public func invalidate() {
        session.withLock { held in
            held?.invalidateAndCancel()
            held = nil
        }
    }

    public func send(_ request: GatewayUpstreamRequest) async throws -> GatewayUpstreamResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.timeoutInterval = request.timeout
        for field in request.headers.fields {
            urlRequest.setValue(field.value, forHTTPHeaderField: field.name)
        }
        if !request.body.isEmpty { urlRequest.httpBody = request.body }
        guard let task = session.withLock({ $0?.dataTask(with: urlRequest) }) else { throw URLError(.cancelled) }
        let identifier = task.taskIdentifier
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let body = GatewayUpstreamBody(
                    pause: { task.suspend() }, resume: { task.resume() }, cancel: { task.cancel() }
                )
                pending.withLock { $0[identifier] = Pending(head: continuation, body: body) }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    public func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        let waiting = pending.withLock { held -> (CheckedContinuation<GatewayUpstreamResponse, Error>, GatewayUpstreamBody)? in
            guard var entry = held[dataTask.taskIdentifier], let head = entry.head else { return nil }
            entry.head = nil
            held[dataTask.taskIdentifier] = entry
            return (head, entry.body)
        }
        if let (head, body) = waiting {
            let http = response as? HTTPURLResponse
            var headers = GatewayHTTPHeaders()
            for (name, value) in http?.allHeaderFields ?? [:] {
                headers.fields.append(.init(String(describing: name), String(describing: value)))
            }
            head.resume(returning: GatewayUpstreamResponse(
                status: http?.statusCode ?? 502, headers: headers, body: body.stream, cancel: { dataTask.cancel() }
            ))
        }
        completionHandler(.allow)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        pending.withLock { $0[dataTask.taskIdentifier]?.body }?.push(data)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let entry = pending.withLock({ $0.removeValue(forKey: task.taskIdentifier) }) else { return }
        if let head = entry.head {
            head.resume(throwing: error ?? URLError(.badServerResponse))
            entry.body.end()
        } else {
            entry.body.end(error)
        }
    }
}
