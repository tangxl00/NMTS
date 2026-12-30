import Foundation
import Network

/// A single chapter's HLS files. All mutable state is confined to queue.
final class ChapterLoopback: @unchecked Sendable {
    private typealias Serve = @Sendable (String) async throws -> Data

    private final class Client: @unchecked Sendable {
        let connection: NWConnection
        var task: Task<Void, Never>?

        init(_ connection: NWConnection) { self.connection = connection }

        deinit {
            task?.cancel()
            connection.cancel()
        }
    }

    private let queue = DispatchQueue(label: "tingshu.chapter.loopback")
    private let listener: NWListener
    private let prefix = "/\(UUID().uuidString)/"
    private var pending: CheckedContinuation<URL, Error>?
    private var clients: [ObjectIdentifier: Client] = [:]
    private var serve: Serve?
    private var onFailure: (@Sendable () -> Void)?
    private var stopped = false

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    deinit { listener.cancel() }

    func start(onFailure: @escaping @Sendable () -> Void = {},
               serve: @escaping @Sendable (String) async throws -> Data) async throws -> URL {
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { reply in
                queue.async { [self] in
                    guard !stopped, self.serve == nil else {
                        reply.resume(throwing: CancellationError())
                        return
                    }
                    self.serve = serve
                    self.onFailure = onFailure
                    pending = reply
                    listener.stateUpdateHandler = { [weak self] in self?.update($0) }
                    listener.newConnectionHandler = { [weak self] connection in
                        guard let self else { connection.cancel(); return }
                        self.accept(connection)
                    }
                    listener.start(queue: queue)
                    queue.asyncAfter(deadline: .now() + 3) { [weak self] in
                        if self?.pending != nil { self?.shutdown(URLError(.timedOut)) }
                    }
                }
            }
        }, onCancel: { self.stop() })
    }

    func stop() { queue.async { self.shutdown(CancellationError()) } }

    private func update(_ state: NWListener.State) {
        switch state {
        case .ready:
            guard let reply = pending else { return }
            guard let port = listener.port,
                  let url = URL(string: "http://127.0.0.1:\(port.rawValue)\(prefix)index.m3u8") else {
                shutdown(URLError(.cannotConnectToHost))
                return
            }
            pending = nil
            reply.resume(returning: url)
        case .failed(let error): shutdown(error, unexpected: true)
        case .cancelled: shutdown(CancellationError(), unexpected: true)
        default: break
        }
    }

    private func shutdown(_ error: Error, unexpected: Bool = false) {
        guard !stopped else { return }
        stopped = true
        listener.cancel()
        clients.removeAll()
        serve = nil
        if let pending { pending.resume(throwing: error) }
        else if unexpected { onFailure?() }
        pending = nil
        onFailure = nil
    }

    private func accept(_ connection: NWConnection) {
        guard !stopped, clients.count < 32 else { connection.cancel(); return }
        let client = Client(connection)
        clients[ObjectIdentifier(client)] = client
        connection.stateUpdateHandler = { [weak self, weak client] state in
            guard let client else { return }
            switch state {
            case .failed, .cancelled: self?.clients.removeValue(forKey: ObjectIdentifier(client))
            default: break
            }
        }
        connection.start(queue: queue)
        receive(client, Data())
        queue.asyncAfter(deadline: .now() + 30) { [weak self, weak client] in
            if let client { self?.clients.removeValue(forKey: ObjectIdentifier(client)) }
        }
    }

    private func receive(_ client: Client, _ previous: Data) {
        client.connection.receive(minimumIncompleteLength: 1, maximumLength: 8192 - previous.count) {
            [weak self, weak client] data, _, complete, error in
            guard let self, let client else { return }
            var buffer = previous
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)),
               let header = String(data: buffer[..<end.lowerBound], encoding: .utf8) {
                self.handle(client, header)
            } else if buffer.count >= 8192 || complete || error != nil {
                self.send(client, "400 Bad Request")
            } else {
                self.receive(client, buffer)
            }
        }
    }

    private func handle(_ client: Client, _ header: String) {
        let lines = header.components(separatedBy: "\r\n")
        let request = lines[0].split(separator: " ")
        guard request.count == 3, ["HTTP/1.0", "HTTP/1.1"].contains(String(request[2])) else {
            send(client, "400 Bad Request"); return
        }
        guard request[0] == "GET" || request[0] == "HEAD" else {
            send(client, "405 Method Not Allowed", headers: "Allow: GET, HEAD\r\n"); return
        }
        let name = String(request[1].dropFirst(prefix.count))
        guard request[1].hasPrefix(prefix), let type = Self.mimeType(name), let serve else {
            send(client, "404 Not Found"); return
        }
        let ranges = lines.dropFirst().filter { $0.lowercased().hasPrefix("range:") }
        let range = ranges.map { $0.dropFirst(6).trimmingCharacters(in: .whitespaces) }.joined(separator: ",")
        let head = request[0] == "HEAD"
        client.task = Task { [weak self, weak client] in
            let data = try? await serve(name)
            guard !Task.isCancelled else { return }
            self?.queue.async { [weak self, weak client] in
                guard let self, let client else { return }
                guard let data else { self.send(client, "502 Bad Gateway"); return }
                let size = data.count
                var headers = "Content-Type: \(type)\r\nAccept-Ranges: bytes\r\n"
                var part = 0..<size
                if !range.isEmpty {
                    guard let interval = Self.byteRange(range, size: size) else {
                        self.send(client, "416 Range Not Satisfiable", headers: "Content-Range: bytes */\(size)\r\n")
                        return
                    }
                    part = interval
                    headers += "Content-Range: bytes \(part.lowerBound)-\(part.upperBound - 1)/\(size)\r\n"
                }
                let start = data.startIndex + part.lowerBound
                self.send(client, range.isEmpty ? "200 OK" : "206 Partial Content", headers: headers,
                          length: part.count, body: head ? nil : data[start..<(start + part.count)])
            }
        }
    }

    private static func mimeType(_ name: String) -> String? {
        if name == "index.m3u8" { return "application/vnd.apple.mpegurl" }
        if name == "init.mp4" { return "audio/mp4" }
        guard name.hasSuffix(".m4s"), decimal(name.dropLast(4)) != nil else { return nil }
        return "audio/iso.segment"
    }

    private static func decimal(_ text: Substring) -> Int? {
        text.utf8.allSatisfy { (48...57).contains($0) } ? Int(text) : nil
    }

    private static func byteRange(_ value: String, size: Int) -> Range<Int>? {
        guard size > 0, value.lowercased().hasPrefix("bytes=") else { return nil }
        let bounds = value.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2 else { return nil }
        if bounds[0].isEmpty {
            guard let count = decimal(bounds[1]), count > 0 else { return nil }
            return max(0, size - count)..<size
        }
        guard let start = decimal(bounds[0]), start < size else { return nil }
        if bounds[1].isEmpty { return start..<size }
        guard let end = decimal(bounds[1]), end >= start else { return nil }
        return start..<(min(end, size - 1) + 1)
    }

    private func send(_ client: Client, _ status: String, headers: String = "", length: Int = 0, body: Data? = nil) {
        var response = Data("HTTP/1.1 \(status)\r\n\(headers)Content-Length: \(length)\r\nConnection: close\r\n\r\n".utf8)
        if let body { response.append(body) }
        client.connection.send(content: response, completion: .contentProcessed { [weak self, weak client] _ in
            if let client { self?.clients.removeValue(forKey: ObjectIdentifier(client)) }
        })
    }
}
