import Foundation

/// 只访问 NMTS 云端授权服务；上游音源、账号会话和播放解析均由云端管理。
enum XimalayaAdapter {
    private struct AlbumDTO: Decodable {
        let albumId: Int64
        let title: String
        let author: String?
        let teller: String?
        let coverUrl: String?
        let intro: String?
        let category: String?
        let categoryId: Int?
        let type: String?
        let typeId: Int?
        let status: Int?
        let chapterCount: Int?
        let updatedAt: Int64?
        let playCount: Int64?
        let available: Bool?
        let detailPath: String?
        var value: Album {
            Album(albumId: albumId, title: title, author: author, teller: teller,
                  coverUrl: coverUrl, intro: intro, category: category, categoryId: categoryId,
                  type: type, typeId: typeId, status: status, chapterCount: chapterCount,
                  updatedAt: updatedAt, playCount: playCount, available: available,
                  source: SourceRegistry.XIMALAYA_FM, detailPath: detailPath)
        }
    }
    private struct Page: Decodable { let items: [AlbumDTO]; let hasMore: Bool? }
    private struct Access: Decodable { let access: String }

    /// 成功响应还须符合真实目录结构，避免把 HTML 或错误 JSON 当成授权成功。
    static func validateAccessCode(_ candidate: String, baseURL: URL? = NMTSCloud.baseURL,
                                   session: URLSession = NMTSCloud.session) async throws {
        do {
            let identity = try await NMTSCloud.request("audio/v1/access", baseURL: baseURL, token: candidate, session: session)
            guard let access = try? JSONDecoder().decode(Access.self, from: identity), access.access == "personal" else {
                throw NMTSCloud.ServiceError(status: 501, code: .accessCheckUnsupported)
            }
        } catch let error as NMTSCloud.ServiceError where [404, 405, 501].contains(error.status) {
            throw NMTSCloud.ServiceError(status: error.status, code: .accessCheckUnsupported)
        }
        let data = try await NMTSCloud.request("audio/v1/browse",
            query: ["category": "3", "page": "1"], baseURL: baseURL, token: candidate, session: session)
        _ = try JSONDecoder().decode(Page.self, from: data)
    }
    private struct Detail: Decodable { let album: AlbumDTO? }
    private struct ChapterDTO: Decodable {
        let chapterId: Int64
        let index: Int
        let title: String
        let durationSec: Int?
        let isPaid: Bool?
        var value: Chapter {
            Chapter(chapterId: chapterId, index: index, title: title,
                    durationSec: durationSec, isPaid: isPaid ?? false)
        }
    }
    private struct Chapters: Decodable { let items: [ChapterDTO] }
    private struct Board: Decodable { let title: String; let subtitle: String?; let albums: [AlbumDTO] }
    private struct Rankings: Decodable { let boards: [Board] }
    private struct Playback: Decodable { let url: String }

    /// 升级时清除旧版本缓存的共享会话；新版不会再读取或保存它。
    static func clearLegacySession() {
        UserDefaults.standard.removeObject(forKey: "xmlyCookieV1")
        UserDefaults.standard.removeObject(forKey: "xmlyCookieAtV1")
    }

    private static func load<T: Decodable>(_ path: String, query: [String: String] = [:], as type: T.Type) async throws -> T {
        clearLegacySession()
        let data = try await NMTSCloud.request("audio/v1/" + path, query: query)
        return try JSONDecoder().decode(type, from: data)
    }

    static func search(keyword: String, page: Int = 1) async throws -> [Album] {
        let response = try await load("search", query: ["q": keyword, "page": String(max(1, page))], as: Page.self)
        return response.items.map(\.value)
    }

    static func categoryAlbums(categoryId: String, page: Int) async throws -> (albums: [Album], hasMore: Bool) {
        let response = try await load("browse", query: browseQuery(categoryId: categoryId, page: page), as: Page.self)
        return (response.items.map(\.value), response.hasMore ?? false)
    }

    static func browseQuery(categoryId: String, page: Int) throws -> [String: String] {
        let parts = categoryId.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        guard let raw = parts.first, let category = Int(raw), category > 0, page > 0 else {
            throw URLError(.badURL)
        }
        var query = ["category": String(category), "page": String(page)]
        if parts.count > 1 {
            let subcategory = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !subcategory.isEmpty { query["subcategory"] = subcategory }
        }
        return query
    }

    static func rankBoards() async throws -> [XimalayaRankBoard] {
        let response = try await load("ranks", as: Rankings.self)
        return response.boards.map { XimalayaRankBoard(title: $0.title, subtitle: $0.subtitle ?? "", albums: $0.albums.map(\.value)) }
    }

    static func albumDetail(albumId: Int64) async throws -> Album? {
        let response = try await load("album", query: ["albumId": String(albumId)], as: Detail.self)
        return response.album?.value
    }

    static func chapters(albumId: Int64, forceRefresh: Bool = false) async throws -> [Chapter] {
        let response = try await load("chapters", query: ["albumId": String(albumId)], as: Chapters.self)
        return response.items.map(\.value)
    }

    static func trackId(albumId: Int64, chapterIdx: Int, chapterId: Int64?) async throws -> Int64 {
        if let chapterId, chapterId > 0 { return chapterId }
        let list = try await chapters(albumId: albumId)
        guard let chapter = list.first(where: { $0.index == chapterIdx }) else { throw NMTSCloud.ServiceError(status: 404) }
        return chapter.chapterId
    }

    static func playbackQuery(albumId: Int64, chapterId: Int64) throws -> [String: String] {
        guard albumId > 0, chapterId > 0 else { throw URLError(.badURL) }
        return ["albumId": String(albumId), "chapterId": String(chapterId)]
    }

    static func playUrl(albumId: Int64, chapterId: Int64, baseURL: URL? = NMTSCloud.baseURL,
                        token: String? = NMTSAccessCodeStore.token, session: URLSession = NMTSCloud.session) async throws -> String {
        clearLegacySession()
        let data = try await NMTSCloud.request("audio/v1/play",
            query: playbackQuery(albumId: albumId, chapterId: chapterId),
            baseURL: baseURL, token: token, session: session)
        let response = try JSONDecoder().decode(Playback.self, from: data)
        guard let url = URL(string: response.url), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else {
            throw NMTSCloud.ServiceError(status: 502, code: .playbackURLUnavailable)
        }
        return url.absoluteString
    }
}
