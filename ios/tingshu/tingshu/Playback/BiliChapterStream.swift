import Foundation

/// Reuse the CDN's fragmented MP4 bytes. Only the playlist is synthesized;
/// the signed upstream URL never appears in the playlist or local requests.
final class BiliChapterStream: Sendable {
    struct Rejected: Error { let status: Int }
    let url: URL
    let id: UUID
    private let server: ChapterLoopback
    private let media: Media

    private init(url: URL, id: UUID, server: ChapterLoopback, media: Media) {
        self.url = url
        self.id = id
        self.server = server
        self.media = media
    }

    func stop() { server.stop() }
    deinit { stop() }

    #if targetEnvironment(simulator)
    var benchmarkResponse: String { media.snapshot }
    #endif

    static func open(url: URL, session: URLSession,
                     onFailure: @escaping @Sendable (UUID, Int?) -> Void) async throws -> BiliChapterStream? {
        let (prefix, length) = try await read(0..<65536, url: url, session: session, timeout: 4)
        guard let index = BiliSegmentIndex(prefix: prefix, totalLength: length) else { return nil }
        try Task.checkCancellation()
        let media = Media(index: index, prefix: prefix, length: length, url: url, session: session)
        let server = try ChapterLoopback()
        let id = UUID()
        let localURL = try await server.start { name in
            do { return try await media.data(for: name) }
            catch {
                if !Task.isCancelled { onFailure(id, (error as? Rejected)?.status) }
                throw error
            }
        }
        return BiliChapterStream(url: localURL, id: id, server: server, media: media)
    }

    /// Reject unbounded 200 responses before reading their bodies. The existing
    /// proxy session retains its TLS policy and redirect handling.
    private static func read(_ range: Range<Int64>, url: URL, session: URLSession,
                             timeout: TimeInterval) async throws -> (Data, Int64) {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        PlaybackManager.applyBiliCdnHeaders(to: &request, url: url)
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        let (stream, response) = try await session.bytes(for: request)
        defer { stream.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if !(200...299).contains(http.statusCode) { throw Rejected(status: http.statusCode) }
        guard http.statusCode == 206,
              let header = http.value(forHTTPHeaderField: "Content-Range")?.lowercased(),
              let total = header.split(separator: "/").last.flatMap({ Int64($0) }),
              total >= range.upperBound,
              header == "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(total)" else {
            throw URLError(.badServerResponse)
        }
        var data = Data()
        data.reserveCapacity(range.count)
        for try await byte in stream {
            data.append(byte)
            if data.count == range.count { return (data, total) }
        }
        throw URLError(.networkConnectionLost)
    }

    private final class Media: @unchecked Sendable {
        let index: BiliSegmentIndex
        let prefix: Data
        let length: Int64
        let url: URL
        let session: URLSession
        #if targetEnvironment(simulator)
        private let lock = NSLock()
        private var bytes = 0
        private var responses = 1
        var snapshot: String {
            lock.withLock { "segmented=true http=206 length=\(length) responses=\(responses) bytes=\(bytes + prefix.count)" }
        }
        #endif

        init(index: BiliSegmentIndex, prefix: Data, length: Int64, url: URL, session: URLSession) {
            self.index = index
            self.prefix = prefix
            self.length = length
            self.url = url
            self.session = session
        }

        func data(for name: String) async throws -> Data {
            if name == "index.m3u8" { return index.playlist }
            if name == "init.mp4" { return prefix.prefix(index.initialization.count) }
            guard name.hasSuffix(".m4s"), let i = Int(name.dropLast(4)), index.segments.indices.contains(i) else {
                throw URLError(.badURL)
            }
            let range = index.segments[i].bytes
            if range.upperBound <= prefix.count { return prefix.subdata(in: Int(range.lowerBound)..<Int(range.upperBound)) }
            let (data, total) = try await BiliChapterStream.read(range, url: url, session: session, timeout: 8)
            guard total == length else { throw URLError(.badServerResponse) }
            #if targetEnvironment(simulator)
            lock.withLock { responses += 1; bytes += data.count }
            #endif
            return data
        }
    }
}
