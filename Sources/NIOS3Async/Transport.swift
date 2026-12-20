import Foundation
import NIOCore

struct Reply: Sendable {
    let http: HTTPURLResponse
    let data: Data
    var status: Int { http.statusCode }
    func header(_ name: String) -> String? { http.value(forHTTPHeaderField: name) }
}

/// Each task has its own delegate. The session's serial delegate queue owns response state.
private final class Collector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let limit: Int
    private var buffer = ByteBuffer()
    private var completion: CheckedContinuation<Reply, Error>?
    private var overflow = false

    init(limit: Int, completion: CheckedContinuation<Reply, Error>) {
        self.limit = limit
        self.completion = completion
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        // Never forward signed headers or a body to a redirect target.
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let cap = (dataTask.response as? HTTPURLResponse).map { $0.statusCode >= 300 } == true ? 65536 : limit
        guard data.count <= cap - buffer.readableBytes else {
            overflow = true
            dataTask.cancel()
            return
        }
        buffer.writeBytes(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let completion else { return }
        self.completion = nil
        if overflow {
            completion.resume(throwing: S3Error.invalidResponse)
        } else if let error {
            completion.resume(throwing: error)
        } else if let http = task.response as? HTTPURLResponse {
            completion.resume(returning: Reply(http: http, data: Data(buffer.readableBytesView)))
        } else {
            completion.resume(throwing: S3Error.invalidResponse)
        }
    }
}

private final class TaskSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?

    func start(_ task: URLSessionDataTask) {
        lock.withLock {
            self.task = task
            task.resume()
            if Task.isCancelled { task.cancel() }
        }
    }

    func cancel() { lock.withLock { task?.cancel() } }
}

final class Transport: @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false
    private let session: URLSession
    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 1800
        session = URLSession(configuration: config)
    }

    deinit { close() }
    func close() {
        lock.withLock {
            guard !closed else { return }
            closed = true
            session.invalidateAndCancel()
        }
    }

    func send(_ request: URLRequest, limit: Int) async throws -> Reply {
        try Task.checkCancellation()
        let slot = TaskSlot()
        return try await withTaskCancellationHandler {
            do {
                return try await withCheckedThrowingContinuation { completion in
                    lock.withLock {
                        guard !closed else {
                            completion.resume(throwing: CancellationError())
                            return
                        }
                        let task = session.dataTask(with: request)
                        task.delegate = Collector(limit: limit, completion: completion)
                        slot.start(task)
                    }
                }
            } catch {
                try Task.checkCancellation()
                throw error
            }
        } onCancel: {
            slot.cancel()
        }
    }
}
