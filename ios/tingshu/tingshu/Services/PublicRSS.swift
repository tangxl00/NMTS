import Foundation

/// 只允许已校验的远程目录或随包目录中的节目访问对应平台的公开订阅。旧书架 ID 不做隐式转换。
actor PublicRSS {
    static let shared = PublicRSS()

    struct Book: Decodable, Sendable {
        let source: String
        let id: Int64
        let title, cover, teller, category: String
        let count: Int
        let reverse: Bool

        var album: Album {
            Album(albumId: id, title: title, author: nil, teller: teller,
                  coverUrl: cover, intro: nil, category: nil, categoryId: nil,
                  type: nil, typeId: nil, status: nil, chapterCount: count,
                  updatedAt: nil, playCount: nil, available: true, source: source,
                  detailPath: nil)
        }

        var feed: URL? {
            switch source {
            case SourceRegistry.XM_RSS: return URL(string: "https://www.ximalaya.com/album/\(id).xml")
            case SourceRegistry.LIZHI_RSS: return URL(string: "https://rss.lizhi.fm/rss/\(id).xml")
            default: return nil
            }
        }
    }

    struct Track {
        let chapter: Chapter
        let url: String
    }

    private var catalog: [Book]?
    private var cache: [URL: (date: Date, tracks: [Track])] = [:]
    private var pending: [URL: Task<[Track], Error>] = [:]

    private func books(_ source: String) throws -> [Book] {
        try RemoteSources.check(source)
        if let config = RemoteSources.shared.current {
            guard let books = config.row(source)?.books else { throw URLError(.resourceUnavailable) }
            return books
        }
        if catalog == nil {
            guard let url = Bundle.main.url(forResource: "rss_catalog", withExtension: "json")
            else { throw URLError(.fileDoesNotExist) }
            catalog = try JSONDecoder().decode([Book].self, from: Data(contentsOf: url))
        }
        return (catalog ?? []).filter { $0.source == source }
    }

    func book(_ source: String, _ id: Int64) throws -> Book {
        guard let b = try books(source).first(where: { $0.id == id }) else {
            throw URLError(.resourceUnavailable)
        }
        return b
    }

    func browse(_ source: String, category: String = "recommend", keyword: String = "") async throws -> [Album] {
        let list = try books(source)
        if category == "probe" {
            guard let sample = list.min(by: { $0.count < $1.count }) else {
                throw URLError(.resourceUnavailable)
            }
            _ = try await tracks(source, sample.id, refresh: true)
            return [sample.album]
        }
        let words = keyword.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let query = words.joined()
        var exact = [Album]()
        var matches = [Album]()
        for book in list where category == "recommend" || book.category == category {
            if query.isEmpty {
                // 保留旧书架与按名检索，停止推荐有断集的专辑。
                if source == SourceRegistry.XM_RSS && book.id == 39391561 { continue }
                matches.append(book.album)
                continue
            }
            let title = book.title.lowercased().filter { !$0.isWhitespace }
            let teller = book.teller.lowercased().filter { !$0.isWhitespace }
            if title == query || teller == query {
                exact.append(book.album)
            } else if words.allSatisfy({ title.contains($0) || teller.contains($0) }) {
                matches.append(book.album)
            }
        }
        return exact + matches
    }

    func tracks(_ source: String, _ id: Int64, refresh: Bool = false) async throws -> [Track] {
        let b = try book(source, id)
        let config = RemoteSources.shared.current
        let provider = config?.row(source)?.provider
        let endpoint = RemoteSources.base + "content?op=tracks&source=\(source)&albumId=\(id)&revision=\(config?.revision ?? 0)"
        guard let url = provider == nil ? b.feed : URL(string: endpoint) else { throw URLError(.badURL) }
        if let task = pending[url] { return try await task.value }
        if !refresh, let hit = cache[url], Date().timeIntervalSince(hit.date) < 900 {
            return hit.tracks
        }
        let task = Task.detached {
            if let provider {
                do {
                    let data = try await Self.download(url)
                    return try RemoteSources.tracks(data, provider: provider)
                } catch let error as URLError where b.feed != nil &&
                    [.timedOut, .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .badServerResponse].contains(error.code) {
                    // Only transient failures may use the two built-in subscriptions.
                }
            }
            guard let direct = b.feed else { throw URLError(.resourceUnavailable) }
            let data = try await Self.download(direct)
            return try RSSParser.parse(data, source: source, reverse: b.reverse)
        }
        pending[url] = task
        defer { pending[url] = nil }
        let result = try await task.value
        if cache[url] == nil, cache.count >= 6,
           let oldest = cache.min(by: { $0.value.date < $1.value.date }) {
            cache[oldest.key] = nil
        }
        cache[url] = (Date(), result)
        return result
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func download(_ url: URL) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 9
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw URLError(status >= 500 ? .badServerResponse : .resourceUnavailable) }
        let limit = 8 * 1024 * 1024
        guard response.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }
}

final class RSSParser: NSObject, XMLParserDelegate {
    private struct Item {
        var title = ""
        var guid = ""
        var url = ""
        var duration = ""
    }

    private var path = [String]()
    private var item = Item()
    private var items = [Item]()

    static func parse(_ data: Data, source: String, reverse: Bool) throws -> [PublicRSS.Track] {
        guard let text = String(data: data, encoding: .utf8), !text.contains("<!DOCTYPE"),
              !text.utf8.contains(0) else { throw URLError(.cannotParseResponse) }
        let delegate = RSSParser()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), parser.parserError == nil else { throw URLError(.cannotParseResponse) }
        if reverse { delegate.items.reverse() }
        var seen = Set<Int64>()
        var tracks = [PublicRSS.Track]()
        let host = source == SourceRegistry.XM_RSS ? "jt.ximalaya.com" : "cdn.lizhi.fm"
        for row in delegate.items {
            let raw = row.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: raw), url.scheme == "https", url.host?.lowercased() == host,
                  url.user == nil, url.password == nil, (url.port ?? 443) == 443, !url.path.isEmpty else { continue }
            let guid = row.guid.trimmingCharacters(in: .whitespacesAndNewlines)
            let id = (guid.isEmpty ? url.path : guid).utf8.reduce(Int64(0)) {
                ($0 * 31 + Int64($1)) & 0x1fffffffffffff
            }
            guard seen.insert(id).inserted else { continue }
            let title = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let chapter = Chapter(chapterId: id, index: tracks.count,
                                  title: title.isEmpty ? "第\(tracks.count + 1)集" : title,
                                  durationSec: seconds(row.duration))
            tracks.append(.init(chapter: chapter, url: raw))
        }
        guard !tracks.isEmpty else { throw URLError(.resourceUnavailable) }
        return tracks
    }

    private static func seconds(_ value: String) -> Int? {
        let parts = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 3 else { return nil }
        var total = 0
        for part in parts {
            guard let n = Int(part), (0...9999999).contains(n) else { return nil }
            total = total * 60 + n
        }
        return total > 0 ? total : nil
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes attributeDict: [String: String] = [:]) {
        path.append(name)
        if path == ["rss", "channel", "item"] { item = Item() }
        if path.count == 4 && name == "enclosure" { item.url = attributeDict["url"] ?? "" }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard path.count == 4 else { return }
        switch path.last {
        case "title": item.title += string
        case "guid": item.guid += string
        case "itunes:duration": item.duration += string
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        self.parser(parser, foundCharacters: String(decoding: data, as: UTF8.self))
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if path == ["rss", "channel", "item"] { items.append(item) }
        path.removeLast()
    }
}
