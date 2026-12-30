import Foundation

/// One connection pool per chapter. URLSession retains the delegate, not this
/// owner, so abandoning a probe also invalidates the session.
final class BiliChapterReader: Sendable {
    private let session: URLSession
    private let delegate: Delegate

    init(source: URLSession, onFirstData: @escaping @Sendable () -> Void) {
        let receiver = Delegate(policy: source.delegate as? URLSessionTaskDelegate, onFirstData: onFirstData)
        delegate = receiver
        let configuration = source.configuration
        configuration.timeoutIntervalForResource = 12
        session = URLSession(configuration: configuration, delegate: receiver, delegateQueue: nil)
    }

    deinit { stop() }

    func stop() { delegate.stop(session) }

    func read(_ request: URLRequest, range: Range<Int64>) async throws -> (Data, Int64) {
        let id = UUID()
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reply in
                delegate.start(id, session: session, request: request, range: range, reply: reply)
            }
        } onCancel: {
            self.delegate.cancel(id)
        }
        try Task.checkCancellation()
        return result
    }

    private typealias Reply = CheckedContinuation<(Data, Int64), Error>

    private final class Read {
        let id: UUID
        let range: Range<Int64>
        let task: URLSessionDataTask
        let reply: Reply
        // Only the serial session delegate queue accesses the response body.
        var total: Int64?
        var body = Data()

        init(id: UUID, range: Range<Int64>, task: URLSessionDataTask, reply: Reply) {
            self.id = id
            self.range = range
            self.task = task
            self.reply = reply
        }
    }

    private final class Delegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let policy: URLSessionTaskDelegate?
        private let lock = NSLock()
        private var stopped = false
        private var reads: [Int: Read] = [:]

        // Only touched on the serial delegate queue. Suppress the initial
        // no-data deadline as soon as a slow but healthy probe starts flowing.
        private var onFirstData: (@Sendable () -> Void)?
        init(policy: URLSessionTaskDelegate?, onFirstData: @escaping @Sendable () -> Void) {
            self.policy = policy
            self.onFirstData = onFirstData
        }

        func start(_ id: UUID, session: URLSession, request: URLRequest, range: Range<Int64>, reply: Reply) {
            let task: URLSessionDataTask? = lock.withLock {
                guard !stopped, !Task.isCancelled else { return nil }
                let task = session.dataTask(with: request)
                reads[task.taskIdentifier] = Read(id: id, range: range, task: task, reply: reply)
                return task
            }
            guard let task else { reply.resume(throwing: CancellationError()); return }
            task.resume()
        }

        // Removing a read under the lock grants exclusive ownership of its reply.
        func cancel(_ id: UUID) {
            let read: Read? = lock.withLock {
                guard let key = reads.first(where: { $0.value.id == id })?.key else { return nil }
                return reads.removeValue(forKey: key)
            }
            read?.task.cancel()
            read?.reply.resume(throwing: CancellationError())
        }

        func stop(_ session: URLSession) {
            let pending: [Read]? = lock.withLock {
                guard !stopped else { return nil }
                stopped = true
                defer { reads.removeAll() }
                return Array(reads.values)
            }
            guard let pending else { return }
            session.invalidateAndCancel()
            for read in pending { read.reply.resume(throwing: CancellationError()) }
        }

        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            if policy?.urlSession?(session, didReceive: challenge, completionHandler: completionHandler) == nil {
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            let range = task.originalRequest?.value(forHTTPHeaderField: "Range")
            let follow: @Sendable (URLRequest?) -> Void = { redirected in
                // Task identifiers are local to each session. The proxy's range
                // table may contain an unrelated task with the same identifier.
                var next = redirected
                next?.setValue(range, forHTTPHeaderField: "Range")
                completionHandler(next)
            }
            if policy?.urlSession?(session, task: task, willPerformHTTPRedirection: response,
                                   newRequest: request, completionHandler: follow) == nil {
                completionHandler(nil)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            let key = dataTask.taskIdentifier
            guard let read = lock.withLock({ reads[key] }) else { completionHandler(.cancel); return }
            let range = read.range
            guard let http = response as? HTTPURLResponse, http.statusCode == 206,
                  let header = http.value(forHTTPHeaderField: "Content-Range")?.lowercased(),
                  let total = header.split(separator: "/").last.flatMap({ Int64($0) }),
                  total >= range.upperBound,
                  header == "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(total)" else {
                // 200, 416 and clipped probe responses require the ordinary
                // stream path. Never buffer an unbounded response here.
                let failed = lock.withLock { reads.removeValue(forKey: key) }
                completionHandler(.cancel)
                if let status = (response as? HTTPURLResponse)?.statusCode,
                   !(200...299).contains(status), status != 416 {
                    failed?.reply.resume(throwing: BiliChapterStream.Rejected(status: status))
                } else {
                    failed?.reply.resume(throwing: URLError(.badServerResponse))
                }
                return
            }
            read.total = total
            read.body.reserveCapacity(range.count)
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let key = dataTask.taskIdentifier
            guard let read = lock.withLock({ reads[key] }) else { return }
            guard data.count <= read.range.count - read.body.count else {
                let failed = lock.withLock { reads.removeValue(forKey: key) }
                dataTask.cancel()
                failed?.reply.resume(throwing: URLError(.badServerResponse))
                return
            }
            read.body.append(data)
            if read.body.count > 2 {
                onFirstData?()
                onFirstData = nil
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let read = lock.withLock({ reads.removeValue(forKey: task.taskIdentifier) }) else { return }
            if let error { read.reply.resume(throwing: error) }
            else if let total = read.total, read.body.count == read.range.count {
                read.reply.resume(returning: (read.body, total))
            } else {
                read.reply.resume(throwing: URLError(.networkConnectionLost))
            }
        }
    }
}
