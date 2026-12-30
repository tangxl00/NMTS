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

    func stop() {
        server.stop()
        media.session.stop()
    }
    deinit { stop() }

    #if targetEnvironment(simulator)
    var benchmarkResponse: String { media.snapshot }
    #endif

    static func open(url: URL, session: URLSession, fromBeginning: Bool,
                     onFirstData: @escaping @Sendable () -> Void,
                     onFailure: @escaping @Sendable (UUID, Int?) -> Void) async throws -> BiliChapterStream? {
        let reader = BiliChapterReader(source: session, onFirstData: onFirstData)
        // Two five-second fragments at 192 kb/s plus initialization fit in
        // 256 KiB. On a resume only fetch the index before seeking.
        let limit: Int64 = fromBeginning ? 256 * 1024 : 64 * 1024
        let (prefix, length) = try await read(0..<limit, url: url, session: reader, timeout: 4)
        guard let index = BiliSegmentIndex(prefix: prefix, totalLength: length) else { return nil }
        try Task.checkCancellation()
        let media = Media(index: index, prefix: prefix, length: length, url: url, session: reader)
        let server = try ChapterLoopback()
        let id = UUID()
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["MEASURE_CHAPTER_STARTUP"] == "1" {
            print("STARTUP_BENCH stage=segment state=indexed count=\(index.segments.count) first_bytes=\(index.segments.first?.bytes.count ?? 0)")
        }
        #endif
        let localURL = try await server.start(onFailure: { onFailure(id, nil) }) { name in
            do { return try await media.data(for: name) }
            catch {
                if !Task.isCancelled, !(error is CancellationError), (error as? URLError)?.code != .cancelled {
                    onFailure(id, (error as? Rejected)?.status)
                }
                throw error
            }
        }
        return BiliChapterStream(url: localURL, id: id, server: server, media: media)
    }

    private static func read(_ range: Range<Int64>, url: URL, session: BiliChapterReader,
                             timeout: TimeInterval) async throws -> (Data, Int64) {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        PlaybackManager.applyBiliCdnHeaders(to: &request, url: url)
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        return try await session.read(request, range: range)
    }

    private final class Media: @unchecked Sendable {
        let index: BiliSegmentIndex
        let prefix: Data
        let length: Int64
        let url: URL
        let session: BiliChapterReader
        #if targetEnvironment(simulator)
        private let lock = NSLock()
        private var bytes = 0
        private var responses = 1
        var snapshot: String {
            lock.withLock { "segmented=true http=206 length=\(length) responses=\(responses) bytes=\(bytes + prefix.count)" }
        }
        #endif

        init(index: BiliSegmentIndex, prefix: Data, length: Int64, url: URL, session: BiliChapterReader) {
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
            let missingStart = max(range.lowerBound, Int64(prefix.count))
            let (data, total) = try await BiliChapterStream.read(missingStart..<range.upperBound,
                                                                 url: url, session: session, timeout: 8)
            guard total == length else { throw URLError(.badServerResponse) }
            #if targetEnvironment(simulator)
            lock.withLock { responses += 1; bytes += data.count }
            #endif
            guard missingStart > range.lowerBound else { return data }
            var segment = prefix.subdata(in: Int(range.lowerBound)..<Int(missingStart))
            segment.append(data)
            return segment
        }
    }
}
