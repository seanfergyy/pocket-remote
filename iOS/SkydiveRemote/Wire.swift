import Foundation

/// One small HTTP client for everything this app talks to. No cookies, cache,
/// saved sign-ins or redirects, nothing written to disk, and a reply that grows
/// past its limit is cut off while it is still arriving.
final class Wire: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Failure: Error { case closed, tooLarge, notHTTP }

    private struct Job {
        let limit: Int
        let done: CheckedContinuation<(Data, HTTPURLResponse), Error>
        var data = Data()
        var response: HTTPURLResponse?
        var failure: Failure?
    }
    private final class Handle: @unchecked Sendable {
        var task: URLSessionTask?
        var cancelled = false
    }

    private let lock = NSLock()
    private var jobs: [Int: Job] = [:]
    private var closed = false
    private var session: URLSession!

    /// `direct` skips any proxy, for a server on this same iPhone.
    init(timeout: TimeInterval, direct: Bool = false) {
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = 180
        config.waitsForConnectivity = false
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        if direct { config.connectionProxyDictionary = [:] }
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    /// Lets requests in progress finish. Later ones fail instead of crashing,
    /// because using a closed URLSession stops the whole app.
    func close() {
        lock.withLock {
            guard !closed else { return }
            closed = true
            session.finishTasksAndInvalidate()
        }
    }

    func send(_ request: URLRequest, limit: Int) async throws -> (Data, HTTPURLResponse) {
        let handle = Handle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                let problem: Error? = lock.withLock {
                    if closed { return Failure.closed }
                    if handle.cancelled { return CancellationError() }
                    let task = session.dataTask(with: request)
                    jobs[task.taskIdentifier] = Job(limit: limit, done: done)
                    handle.task = task
                    task.resume()
                    return nil
                }
                if let problem { done.resume(throwing: problem) }
            }
        } onCancel: {
            lock.withLock {
                handle.cancelled = true
                handle.task?.cancel()
            }
        }
    }

    // A redirect could carry a key to another server, so never follow one.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let fine = lock.withLock { () -> Bool in
            guard let job = jobs[dataTask.taskIdentifier] else { return false }
            guard let response = response as? HTTPURLResponse else {
                jobs[dataTask.taskIdentifier]?.failure = .notHTTP
                return false
            }
            guard response.expectedContentLength <= Int64(job.limit) else {
                jobs[dataTask.taskIdentifier]?.failure = .tooLarge
                return false
            }
            jobs[dataTask.taskIdentifier]?.response = response
            return true
        }
        completionHandler(fine ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let fine = lock.withLock { () -> Bool in
            guard let job = jobs[dataTask.taskIdentifier], job.failure == nil else { return false }
            guard job.data.count + data.count <= job.limit else {
                jobs[dataTask.taskIdentifier]?.failure = .tooLarge
                jobs[dataTask.taskIdentifier]?.data = Data()
                return false
            }
            jobs[dataTask.taskIdentifier]?.data.append(data)
            return true
        }
        if !fine { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let job = lock.withLock({ jobs.removeValue(forKey: task.taskIdentifier) }) else { return }
        if let failure = job.failure { job.done.resume(throwing: failure) }
        else if let error { job.done.resume(throwing: (error as? URLError)?.code == .cancelled ? CancellationError() : error) }
        else if let response = job.response { job.done.resume(returning: (job.data, response)) }
        else { job.done.resume(throwing: Failure.notHTTP) }
    }
}
