import Foundation

/// Only typed data from our HTTPS service. No executable rules or custom request endpoints.
final class RemoteSources: @unchecked Sendable {
    static let shared = RemoteSources()
    static var base: String { NMTSCloud.metadataURL("v1") + "/" }
    static let revisionKey = "nmtsCatalogRevisionV1"
    private let dataKey = "nmtsSourceCatalogV1"
    private static let allowedSourceIDs: Set<String> = [SourceRegistry.XIMALAYA_FM]
    private let lock = NSLock()
    private var value: Catalog?
    var current: Catalog? { lock.withLock { value } }

    struct Source: Decodable, Sendable {
        let id, name, driver: String
        let enabled: Bool
        let searchOrder, discoverOrder: Int
        let provider: String?
        let categories: [String: String]?
        let books: [PublicRSS.Book]?
    }

    struct Catalog: Decodable, Sendable {
        let schema, revision: Int
        let sources: [Source]
        func row(_ id: String) -> Source? { sources.first { $0.id == id } }
        func ordered(discover: Bool) -> [String] {
            var ids = sources.filter { $0.enabled && RemoteSources.allowedSourceIDs.contains($0.id) }.sorted {
                let a = discover ? $0.discoverOrder : $0.searchOrder
                let b = discover ? $1.discoverOrder : $1.searchOrder
                return a == b ? $0.id < $1.id : a < b
            }.map(\.id)
            // 旧版远端清单尚未收录 ximalaya_fm：按本机清单补到末尾，避免升级后被旧清单隐藏。
            if !sources.contains(where: { $0.id == SourceRegistry.XIMALAYA_FM }),
               SourceRegistry.discoverSources.contains(SourceRegistry.XIMALAYA_FM),
               !ids.contains(SourceRegistry.XIMALAYA_FM) {
                ids.append(SourceRegistry.XIMALAYA_FM)
            }
            return ids
        }
    }

    static func check(_ id: String) throws {
        guard allowedSourceIDs.contains(id) else { throw URLError(.unsupportedURL) }
        if let catalog = shared.current, SourceRegistry.discoverSources.contains(id) || id.hasPrefix("gw_") {
            if let row = catalog.row(id) {
                guard row.enabled else { throw URLError(.unsupportedURL) }
            } else if id != SourceRegistry.XIMALAYA_FM {
                // 旧版清单未收录：仅放行本机新增的 ximalaya_fm，其它未知源仍拒绝。
                throw URLError(.unsupportedURL)
            }
        }
    }

    static func valid(_ raw: String, host: String) -> Bool {
        guard let url = URL(string: raw) else { return false }
        return url.scheme == "https" && url.host == host && url.user == nil &&
            url.password == nil && (url.port ?? 443) == 443 && url.path.count > 1
    }

    static func decode(_ data: Data) throws -> Catalog {
        let error = URLError(.cannotParseResponse)
        guard data.count <= 320000,
              var json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var rows = json["sources"] as? [[String: Any]], rows.count <= 32 else { throw error }
        for index in rows.indices {
            if let books = rows[index]["books"] as? [[String: Any]], let id = rows[index]["id"] as? String {
                rows[index]["books"] = books.map { book in
                    var copy = book
                    copy["source"] = id
                    return copy
                }
            }
        }
        json["sources"] = rows
        let catalog = try JSONDecoder().decode(Catalog.self, from: JSONSerialization.data(withJSONObject: json))
        guard catalog.schema == 1, catalog.revision > 0, catalog.sources.contains(where: \.enabled),
              Set(catalog.sources.map(\.id)).count == rows.count else { throw error }
        for row in catalog.sources {
            guard !row.name.isEmpty, row.name.count <= 20, (0...999).contains(row.searchOrder),
                  (0...999).contains(row.discoverOrder) else { throw error }
            if row.driver == "native" {
                guard ["tingyou","bili","ytysxs","children","qingting","ximalaya_fm"].contains(row.id),
                      row.books == nil, row.categories == nil, row.provider == nil else { throw error }
                continue
            }
            guard row.driver == "gateway_v1", let provider = row.provider,
                  ["xm_rss", "lizhi_rss"].contains(provider),
                  row.id == provider || row.id.range(of: "^gw_[a-z0-9_]{1,28}$", options: .regularExpression) != nil,
                  let cats = row.categories, (1...20).contains(cats.count),
                  cats.allSatisfy({ !["probe","recommend"].contains($0.key) && !$0.value.isEmpty }),
                  let books = row.books, !books.isEmpty, Set(books.map(\.id)).count == books.count else { throw error }
            let host = provider == "xm_rss" ? "fdfs.xmcdn.com" : "cdn.lizhi.fm"
            guard books.allSatisfy({ $0.id > 0 && $0.count > 0 && !$0.title.isEmpty &&
                cats[$0.category] != nil && valid($0.cover, host: host) }) else { throw error }
        }
        return catalog
    }

    func load() {
        if let data = UserDefaults.standard.data(forKey: dataKey), let saved = try? Self.decode(data) {
            lock.withLock { value = saved }
            UserDefaults.standard.set(saved.revision, forKey: Self.revisionKey)
        }
    }

    @discardableResult
    func refresh() async -> Bool {
        do {
            let data = try await NMTSCloud.request("v1/sources", token: nil)
            let next = try Self.decode(data)
            return lock.withLock {
                let revision = value?.revision ?? 0
                if next.revision <= revision { return next.revision == revision }
                value = next
                UserDefaults.standard.set(data, forKey: dataKey)
                UserDefaults.standard.set(next.revision, forKey: Self.revisionKey)
                return true
            }
        } catch { return false }
    }

    struct TrackResponse: Decodable {
        struct Item: Decodable {
            let chapterId: Int64
            let title, url: String
            let durationSec: Int?
        }
        let tracks: [Item]
    }

    static func tracks(_ data: Data, provider: String) throws -> [PublicRSS.Track] {
        let list = try JSONDecoder().decode(TrackResponse.self, from: data).tracks
        guard (1...12000).contains(list.count), Set(list.map(\.chapterId)).count == list.count else {
            throw URLError(.cannotParseResponse)
        }
        let host = provider == "xm_rss" ? "jt.ximalaya.com" : "cdn.lizhi.fm"
        return try list.enumerated().map { index, row in
            guard valid(row.url, host: host), row.chapterId >= 0, !row.title.isEmpty else { throw URLError(.badURL) }
            return PublicRSS.Track(chapter: Chapter(chapterId: row.chapterId, index: index,
                title: row.title, durationSec: row.durationSec), url: row.url)
        }
    }
}
