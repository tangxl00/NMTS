import CommonCrypto
import Foundation

/// 喜马拉雅 FM 直连音源（source = ximalaya_fm）。
/// 接口与 Android XimalayaApi 一一对应；使用云端下发 Cookie 播 VIP/已购集。
enum XimalayaAdapter {
    static let pcUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"
    static let mobileUA = "ting_v3.0.3_c5(CFNetwork, iOS 16.2, iPhone13,4) ;xmly(lite)/3.0.3/ios_1"
    private static let acceptLanguage = "zh-Hans-US;q=1, en-GB;q=0.9, en-US;q=0.8, zh-Hant-US;q=0.7"
    private static let aesKey = Array("a0QnjTaA9YicRj7H".utf8)
    private static let rc4Key = Array("MZe3GV3txvMOKb1p".utf8)
    private static let pageSize = 30
    private static let maxPages = 200

    struct PaidError: LocalizedError, Sendable {
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: - Cookie（云端下发，见方案 §5）

    enum Session {
        /// 云端凭据端点（腾讯云 SCF）。Cookie 只存云端凭据管理/SSM，运行时经
        /// Bearer 鉴权拉取并缓存本地；仓库与安装包均不包含明文。
        static let endpoint = URL(string: "https://1519991450-0vywqjh2s7.ap-guangzhou.tencentscf.com/xmly-session")!
        /// 构建期由 GitHub Secrets 经 Info.plist 注入（XMLYSessionKey），与云端 XMLY_SESSION_TOKEN 同值。
        static var sessionKey: String {
            (Bundle.main.object(forInfoDictionaryKey: "XMLYSessionKey") as? String) ?? ""
        }
        static let storageKey = "xmlyCookieV1"
        static let savedAtKey = "xmlyCookieAtV1"
        private static var lastAttempt = Date.distantPast
        private static let throttle: TimeInterval = 5 * 60
        /// 本地缓存最长复用时间：过期后向云端换一次新 Cookie（云端 Cookie 轮换自动跟上）。
        private static let cacheTTL: TimeInterval = 12 * 60 * 60

        /// 粗校验：Cookie 头至少含 1&_token=（云端下发的 Cookie 没有独立的 1&_uid 键）。
        static func looksValid(_ raw: String) -> Bool { raw.contains("1&_token=") }

        static func cookie() -> String? {
            UserDefaults.standard.string(forKey: storageKey)
        }

        private static func save(_ raw: String) {
            UserDefaults.standard.set(raw, forKey: storageKey)
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: savedAtKey)
        }

        static func clear() {
            UserDefaults.standard.removeObject(forKey: storageKey)
            UserDefaults.standard.removeObject(forKey: savedAtKey)
        }

        private static func cacheFresh() -> Bool {
            let at = UserDefaults.standard.double(forKey: savedAtKey)
            guard at > 0 else { return false }
            return Date().timeIntervalSince1970 - at < cacheTTL
        }

        /// 播放前调用：本地缓存有效且未过期直接复用；缺失、无效或过期时向云端拉取（失败降级旧缓存）。
        static func ensure() async -> String? {
            if let cached = cookie(), looksValid(cached) {
                if cacheFresh() { return cached }
                let fresh = await refresh(force: true)
                return fresh ?? cached
            }
            return await refresh(force: true)
        }

        /// 拉取云端登录态。失败静默降级：返回本地缓存或 nil（仅影响付费集）。
        /// - Parameter force: true 时绕过 5 分钟节流（缓存过期或取流被判失效时立即重拉）。
        static func refresh(force: Bool = false) async -> String? {
            guard !sessionKey.isEmpty else { return cookie() }
            let now = Date()
            if !force && now.timeIntervalSince(lastAttempt) < throttle { return cookie() }
            lastAttempt = now
            var request = URLRequest(url: endpoint, timeoutInterval: 6)
            request.setValue("Bearer \(sessionKey)", forHTTPHeaderField: "Authorization")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let raw = object["cookie"] as? String, !raw.isEmpty,
                  looksValid(raw) else {
                return cookie()
            }
            save(raw)
            return raw
        }
    }

    // MARK: - 章节内存缓存

    private actor ChapterCache {
        static let shared = ChapterCache()
        private var store: [Int64: (Date, [Chapter])] = [:]
        func get(_ id: Int64) -> [Chapter]? {
            guard let (at, items) = store[id],
                  Date().timeIntervalSince(at) < 600 else { return nil }
            return items
        }
        func put(_ id: Int64, _ items: [Chapter]) { store[id] = (Date(), items) }
    }

    // MARK: - 搜索

    static func search(keyword: String, page: Int = 1) async throws -> [Album] {
        let kw = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else { return [] }
        if let url = makeURL("https://www.ximalaya.com/revision/search", [
            "core": "album", "kw": kw, "page": "\(page)", "rows": "20"
        ]), let body = try? await getJSON(url, headers: pcHeaders()) {
            let docs = (digList(body, ["data", "result", "response", "docs"]) ?? [])
                .compactMap { $0 as? [String: Any] }
            let albums = docs.compactMap { album(fromDoc: $0) }
            if !albums.isEmpty { return albums }
        }
        return page == 1 ? ((try? await searchSuggest(kw)) ?? []) : []
    }

    private static func searchSuggest(_ kw: String) async throws -> [Album] {
        guard let url = makeURL("https://www.ximalaya.com/revision/suggest", ["kw": kw]),
              let body = try? await getJSON(url, headers: pcHeaders()) else { return [] }
        let result = digMap(body, ["data", "result"]) ?? [:]
        let list = (result["albumResultList"] as? [[String: Any]]) ?? []
        var seen = Set<Int64>()
        var out: [Album] = []
        for item in list {
            if let a = album(fromDoc: item), a.albumId > 0, seen.insert(a.albumId).inserted {
                out.append(a)
            }
        }
        return out
    }

    private static func album(fromDoc d: [String: Any]) -> Album? {
        guard let id = int64(d["id"] ?? d["albumId"]), id > 0 else { return nil }
        let title = cleanText(d["title"] as? String ?? d["albumTitle"] as? String ?? "")
        let coverRaw = (d["cover_path"] as? String) ?? (d["coverUrl"] as? String)
            ?? (d["imgPath"] as? String) ?? (d["cover"] as? String) ?? ""
        return Album(
            albumId: id,
            title: title.isEmpty ? "专辑\(id)" : title,
            author: nonEmpty(cleanText(d["nickname"] as? String ?? d["author"] as? String ?? "")),
            teller: nil,
            coverUrl: cover(coverRaw),
            intro: nil,
            category: nil, categoryId: nil, type: nil, typeId: nil,
            status: nil,
            chapterCount: int64(d["tracks"] ?? d["tracksCount"] ?? d["tracks_count"]).map { Int($0) },
            updatedAt: nil,
            playCount: int64(d["play"] ?? d["playCount"]),
            available: true,
            source: SourceRegistry.XIMALAYA_FM,
            detailPath: "\(id)")
    }

    // MARK: - 分类专辑

    /// 分类 id 形如 "3" 或 "3|文学"（| 后为二级分类 metadataValue）。
    static func categoryAlbums(categoryId: String, page: Int) async throws -> (albums: [Album], hasMore: Bool) {
        let parts = categoryId.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let id = Int(parts.first?.trimmingCharacters(in: .whitespaces) ?? ""), id > 0 else {
            return ([], false)
        }
        var query = ["categoryId": "\(id)", "pageNum": "\(page)", "pageSize": "20", "sort": "1"]
        if parts.count > 1, !parts[1].isEmpty { query["metadataValues"] = parts[1] }
        guard let url = makeURL("https://www.ximalaya.com/revision/category/v2/albums", query) else {
            throw URLError(.badURL)
        }
        let body = try await getJSON(url, headers: pcHeaders())
        guard int64(body["ret"]) == 200 else { throw URLError(.badServerResponse) }
        let data = digMap(body, ["data"]) ?? [:]
        let raw = (data["albums"] as? [[String: Any]]) ?? []
        var seen = Set<Int64>()
        var out: [Album] = []
        for e in raw {
            guard let albumId = int64(e["albumId"]), albumId > 0, seen.insert(albumId).inserted else { continue }
            let title = cleanText(e["albumTitle"] as? String ?? "")
            out.append(Album(
                albumId: albumId,
                title: title.isEmpty ? "专辑\(albumId)" : title,
                author: nonEmpty(cleanText(e["albumUserNickName"] as? String ?? "")),
                teller: nil,
                coverUrl: cover(e["albumCoverPath"] as? String ?? ""),
                intro: nil,
                category: nil, categoryId: nil, type: nil, typeId: nil,
                status: nil,
                chapterCount: int64(e["albumTrackCount"]).map { Int($0) },
                updatedAt: nil,
                playCount: int64(e["albumPlayCount"]),
                available: true,
                source: SourceRegistry.XIMALAYA_FM,
                detailPath: "\(albumId)"))
        }
        let total = int64(data["total"]) ?? 0
        return (out, !out.isEmpty && Int64(page * 20) < total)
    }

    // MARK: - 官方热榜

    /// 热榜：v3/element 一次返回 6 个子榜（精选/人气/热播/飙升/畅销/上新）。
    static func rankBoards() async throws -> [XimalayaRankBoard] {
        guard let url = makeURL("https://www.ximalaya.com/revision/rank/v3/element",
                                ["rankingId": "100006", "pageNum": "1"]) else {
            throw URLError(.badURL)
        }
        let body = try await getJSON(url, headers: pcHeaders())
        guard int64(body["ret"]) == 200 else { throw URLError(.badServerResponse) }
        let raw = digList(body, ["data", "rankList"]) ?? []
        var boards: [XimalayaRankBoard] = []
        for item in raw.compactMap({ $0 as? [String: Any] }) {
            let title = cleanText(item["title"] as? String ?? "")
            let subtitle = cleanText(item["subtitle"] as? String ?? "")
            var seen = Set<Int64>()
            var albums: [Album] = []
            for e in ((item["albums"] as? [[String: Any]]) ?? []) {
                guard let id = int64(e["id"]), id > 0, seen.insert(id).inserted else { continue }
                let name = cleanText(e["albumTitle"] as? String ?? "")
                albums.append(Album(
                    albumId: id,
                    title: name.isEmpty ? "专辑\(id)" : name,
                    author: nonEmpty(cleanText(e["anchorName"] as? String ?? "")),
                    teller: nil,
                    coverUrl: cover(e["cover"] as? String ?? ""),
                    intro: nil,
                    category: nil, categoryId: nil, type: nil, typeId: nil,
                    status: nil,
                    chapterCount: int64(e["trackCount"]).map { Int($0) },
                    updatedAt: nil,
                    playCount: int64(e["playCount"]),
                    available: true,
                    source: SourceRegistry.XIMALAYA_FM,
                    detailPath: "\(id)"))
            }
            if !title.isEmpty && !albums.isEmpty {
                boards.append(XimalayaRankBoard(title: title, subtitle: subtitle, albums: albums))
            }
        }
        return boards
    }

    // MARK: - 专辑详情

    static func albumDetail(albumId: Int64) async throws -> Album? {
        guard let url = makeURL("https://www.ximalaya.com/revision/album/v1/simple", ["albumId": "\(albumId)"]) else {
            throw URLError(.badURL)
        }
        let body = try await getJSON(url, headers: pcHeaders(albumId: albumId))
        guard int64(body["ret"]) == 200 else {
            throw NSError(domain: "Ximalaya", code: -2, userInfo: [
                NSLocalizedDescriptionKey: "喜马拉雅专辑信息获取失败（ret=\(body["ret"] ?? "")）"
            ])
        }
        let m = digMap(body, ["data", "albumPageMainInfo"]) ?? [:]
        guard !m.isEmpty else { return nil }
        let short = cleanText(m["shortIntro"] as? String ?? "")
        let rich = cleanText(m["richIntro"] as? String ?? "")
        return Album(
            albumId: int64(m["albumId"] ?? m["id"]) ?? albumId,
            title: cleanText(m["albumTitle"] as? String ?? ""),
            author: nonEmpty(cleanText(m["anchorName"] as? String ?? "")),
            teller: nil,
            coverUrl: cover(m["cover"] as? String ?? ""),
            intro: nonEmpty(short) ?? nonEmpty(rich),
            category: nil, categoryId: nil, type: nil, typeId: nil,
            status: int64(m["isFinished"]).map { Int($0) },
            chapterCount: int64(m["tracksCount"] ?? m["tracks"]).map { Int($0) },
            updatedAt: nil,
            playCount: int64(m["playCount"]),
            available: true,
            source: SourceRegistry.XIMALAYA_FM,
            detailPath: "\(albumId)")
    }

    // MARK: - 章节列表

    static func chapters(albumId: Int64, forceRefresh: Bool = false) async throws -> [Chapter] {
        if !forceRefresh, let cached = await ChapterCache.shared.get(albumId) { return cached }
        var rows: [[String: Any]] = []
        var seen = Set<Int64>()
        for page in 1...maxPages {
            guard let url = makeURL("https://www.ximalaya.com/revision/play/v1/show", [
                "id": "\(albumId)", "num": "\(page)", "size": "\(pageSize)", "ptype": "0"
            ]) else { throw URLError(.badURL) }
            let body = try await getJSON(url, headers: pcHeaders(albumId: albumId))
            guard int64(body["ret"]) == 200 else {
                throw NSError(domain: "Ximalaya", code: -3, userInfo: [
                    NSLocalizedDescriptionKey: "喜马拉雅章节加载失败（ret=\(body["ret"] ?? "")）"
                ])
            }
            let raw = (digMap(body, ["data"])?["tracksAudioPlay"] as? [[String: Any]]) ?? []
            let before = rows.count
            for r in raw {
                guard let tid = int64(r["trackId"]), tid > 0 else { continue }
                if seen.insert(tid).inserted { rows.append(r) }
            }
            if raw.count < pageSize || rows.count == before { break }
        }
        rows.sort { a, b in
            let ia = int64(a["index"]) ?? 0, ib = int64(b["index"]) ?? 0
            if ia != ib { return ia < ib }
            return (int64(a["trackId"]) ?? 0) < (int64(b["trackId"]) ?? 0)
        }
        let items = rows.enumerated().map { idx, r -> Chapter in
            let t = cleanText(r["trackName"] as? String ?? "")
            return Chapter(
                chapterId: int64(r["trackId"]) ?? 0,
                index: idx,
                title: t.isEmpty ? "第\(idx + 1)集" : t,
                durationSec: int64(r["duration"]).map { Int($0) },
                isPaid: false)
        }
        await ChapterCache.shared.put(albumId, items)
        return items
    }

    /// 取章节对应的 trackId：优先用传入的 chapterId，否则按 0 基下标回查章节。
    static func trackId(albumId: Int64, chapterIdx: Int, chapterId: Int64?) async throws -> Int64 {
        if let chapterId = chapterId, chapterId > 0 { return chapterId }
        let list = try await chapters(albumId: albumId)
        guard chapterIdx >= 0, chapterIdx < list.count else { throw URLError(.resourceUnavailable) }
        return list[chapterIdx].chapterId
    }

    // MARK: - 播放地址

    /// 取流闸门：全局串行（同一时刻最多 1 个取流请求）+ 同集 5 分钟短缓存。
    private actor PlayGate {
        static let shared = PlayGate()
        private var busy = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var cache: [Int64: (Date, String)] = [:]
        private let cacheTTL: TimeInterval = 5 * 60

        func cached(_ id: Int64) -> String? {
            guard let (at, url) = cache[id], Date().timeIntervalSince(at) < cacheTTL else { return nil }
            return url
        }

        func store(_ id: Int64, _ url: String) { cache[id] = (Date(), url) }

        func lock() async {
            if !busy {
                busy = true
                return
            }
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                waiters.append(c)
            }
        }

        func unlock() {
            if waiters.isEmpty {
                busy = false
            } else {
                waiters.removeFirst().resume()
            }
        }
    }

    static func playUrl(chapterId: Int64) async throws -> String {
        let gate = PlayGate.shared
        if let hit = await gate.cached(chapterId) { return hit }
        await gate.lock()
        if let hit = await gate.cached(chapterId) {
            await gate.unlock()
            return hit
        }
        do {
            let url = try await resolvePlayUrl(chapterId)
            await gate.store(chapterId, url)
            await gate.unlock()
            return url
        } catch {
            await gate.unlock()
            throw error
        }
    }

    private static func resolvePlayUrl(_ chapterId: Int64) async throws -> String {
        let cookie = await Session.ensure()
        let head = try? await trackHead(chapterId, cookie: cookie)
        if let link = firstLink(head) {
            try checkAudioHost(link)
            return link
        }
        let paid = (head?["is_paid"] as? Bool) == true || (head?["isPaid"] as? Bool) == true
        guard let cookie = cookie, !cookie.isEmpty else {
            if paid {
                throw PaidError(message: "喜马拉雅云端登录态暂不可用，付费内容请稍后重试或切换其它音源")
            }
            throw URLError(.badServerResponse)
        }
        return try await paidPlayUrl(chapterId, cookie: cookie)
    }

    private static func trackHead(_ trackId: Int64, cookie: String?) async throws -> [String: Any]? {
        guard let url = URL(string: "https://m.ximalaya.com/tracks/\(trackId).json") else { return nil }
        var headers = ["User-Agent": mobileUA, "Referer": "https://m.ximalaya.com/"]
        if let cookie = cookie { headers["Cookie"] = cookie }
        return try? await getJSON(url, headers: headers)
    }

    private static func firstLink(_ head: [String: Any]?) -> String? {
        guard let head = head else { return nil }
        let candidates: [String?] = [head["play_path_64"] as? String, head["play_path_32"] as? String, head["play_path"] as? String]
        for candidate in candidates {
            if let s = candidate, let value = nonEmpty(s) { return https(value) }
        }
        return nil
    }

    private static func paidPlayUrl(_ trackId: Int64, cookie: String) async throws -> String {
        var (data, http) = try await requestPaidTrack(trackId, cookie: cookie)
        if http?.statusCode == 401 || http?.statusCode == 403 {
            // 本地缓存的 Cookie 可能已被喜马拉雅作废：强刷云端凭据，换新后重试一次。
            if let fresh = await Session.refresh(force: true), !fresh.isEmpty {
                (data, http) = try await requestPaidTrack(trackId, cookie: fresh)
            }
            if http?.statusCode == 401 || http?.statusCode == 403 {
                Session.clear()
                throw PaidError(message: "喜马拉雅云端登录态已失效，请稍后重试或切换其它音源")
            }
        }
        guard let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        let ret = int64(body["ret"])
        guard ret == 0, let fileId = body["fileId"] as? String, !fileId.isEmpty,
              let ep = body["ep"] as? String, !ep.isEmpty else {
            if ret == 726 {
                throw PaidError(message: "该集暂无播放权益（或云端登录态已失效），请切换其它音源")
            }
            if ret == 130 || ret == 76 {
                throw NSError(domain: "Ximalaya", code: -4, userInfo: [
                    NSLocalizedDescriptionKey: "喜马拉雅未找到该单集（ret=\(ret ?? 0)）"
                ])
            }
            throw NSError(domain: "Ximalaya", code: -5, userInfo: [
                NSLocalizedDescriptionKey: "喜马拉雅取流失败（ret=\(ret ?? 0)）"
            ])
        }
        let domain = https(body["domain"] as? String ?? "")
        let path = try decryptPath(fileId)
        let sig = try decryptEp(ep)
        let duration = int64(body["duration"]) ?? 0
        let playURL = "\(domain)/download/1.0.0/\(path)?buy_key=\(sig[0])&sign=\(sig[1])&timestamp=\(sig[3])&token=\(sig[2])&duration=\(duration)"
        try checkAudioHost(playURL)
        return playURL
    }

    private static func requestPaidTrack(_ trackId: Int64, cookie: String) async throws -> (Data, HTTPURLResponse?) {
        let ms = Int64(Date().timeIntervalSince1970 * 1000)
        guard let url = URL(string: "https://mpaywsa.ximalaya.com/mobile/track/pay/\(trackId)/ts-\(ms)?device=iPhone&trackQualityLevel=1") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        req.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
        req.setValue(acceptLanguage, forHTTPHeaderField: "Accept-Language")
        let (data, resp) = try await URLSession.shared.data(for: req)
        return (data, resp as? HTTPURLResponse)
    }

    // MARK: - 解密（AES-128-ECB/PKCS7 + RC4）

    private static func decryptPath(_ fileId: String) throws -> String {
        guard let cipher = Data(base64Encoded: fileId.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw PaidError(message: "喜马拉雅音频路径解析失败")
        }
        let plainData = try aesECBDecrypt(key: aesKey, cipher: cipher)
        var plain = String(decoding: plainData, as: UTF8.self)
        if plain.hasPrefix("{"), let obj = try? JSONSerialization.jsonObject(with: Data(plain.utf8)) as? [String: Any] {
            plain = (obj["path"] as? String) ?? (obj["data"] as? String) ?? ""
        }
        guard !plain.isEmpty else { throw PaidError(message: "喜马拉雅音频路径解析失败") }
        return plain
    }

    private static func decryptEp(_ ep: String) throws -> [String] {
        var s = ep.trimmingCharacters(in: .whitespacesAndNewlines)
        let pad = (4 - s.count % 4) % 4
        if pad > 0 { s += String(repeating: "=", count: pad) }
        guard let data = Data(base64Encoded: s) else {
            throw PaidError(message: "喜马拉雅签名参数解析失败")
        }
        let plain = rc4(key: rc4Key, data: [UInt8](data))
        let parts = String(decoding: plain, as: UTF8.self).split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 4 else {
            throw PaidError(message: "喜马拉雅签名参数解析失败")
        }
        return parts
    }

    private static func aesECBDecrypt(key: [UInt8], cipher: Data) throws -> Data {
        var out = [UInt8](repeating: 0, count: cipher.count + kCCBlockSizeAES128)
        var outLen = 0
        let status = cipher.withUnsafeBytes { cipherBytes -> CCCryptorStatus in
            key.withUnsafeBufferPointer { keyBuf in
                CCCrypt(CCOperation(kCCDecrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionPKCS7Padding | kCCOptionECBMode),
                        keyBuf.baseAddress, keyBuf.count,
                        nil,
                        cipherBytes.baseAddress, cipher.count,
                        &out, out.count, &outLen)
            }
        }
        guard status == kCCSuccess else {
            throw PaidError(message: "喜马拉雅音频路径解析失败")
        }
        return Data(out.prefix(outLen))
    }

    private static func rc4(key: [UInt8], data: [UInt8]) -> [UInt8] {
        var s = Array(0..<256)
        var j = 0
        for i in 0..<256 {
            j = (j + Int(s[i]) + Int(key[i % key.count])) & 255
            s.swapAt(i, j)
        }
        var i = 0
        j = 0
        var out = [UInt8](repeating: 0, count: data.count)
        for n in 0..<data.count {
            i = (i + 1) & 255
            j = (j + Int(s[i])) & 255
            s.swapAt(i, j)
            // 拆出下标计算，避免复杂表达式触发 Swift 类型检查超时。
            let si = Int(s[i])
            let sj = Int(s[j])
            let k = (si + sj) & 255
            out[n] = data[n] ^ UInt8(s[k] & 255)
        }
        return out
    }

    // MARK: - HTTP / 工具

    private static func pcHeaders(albumId: Int64? = nil) -> [String: String] {
        var h = ["User-Agent": pcUA, "Accept": "application/json, text/plain, */*"]
        h["Referer"] = albumId.map { "https://www.ximalaya.com/album/\($0)" } ?? "https://www.ximalaya.com/"
        if let c = Session.cookie() { h["Cookie"] = c }
        return h
    }

    private static func getJSON(_ url: URL, headers: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: url, timeoutInterval: 15)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<400).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        return obj
    }

    private static func makeURL(_ base: String, _ query: [String: String]) -> URL? {
        guard var comp = URLComponents(string: base) else { return nil }
        comp.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        return comp.url
    }

    private static func digMap(_ root: [String: Any], _ keys: [String]) -> [String: Any]? {
        var cur: Any = root
        for k in keys {
            guard let m = cur as? [String: Any], let next = m[k] else { return nil }
            cur = next
        }
        return cur as? [String: Any]
    }

    private static func digList(_ root: [String: Any], _ keys: [String]) -> [Any]? {
        var cur: Any = root
        for k in keys {
            guard let m = cur as? [String: Any], let next = m[k] else { return nil }
            cur = next
        }
        return cur as? [Any]
    }

    private static func int64(_ v: Any?) -> Int64? {
        if let n = v as? NSNumber { return n.int64Value }
        if let s = v as? String { return Int64(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func checkAudioHost(_ raw: String) throws {
        guard let url = URL(string: raw), url.scheme == "https",
              url.user == nil, url.password == nil,
              let host = url.host, host.hasSuffix(".xmcdn.com") else {
            throw PaidError(message: "喜马拉雅返回了不安全的音频地址")
        }
    }

    private static func https(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("http://") { return "https://" + String(s.dropFirst(7)) }
        if s.hasPrefix("//") { return "https:" + s }
        return s
    }

    private static func cover(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        s = s.components(separatedBy: "!").first ?? s
        if s.hasPrefix("http://") { s = "https://" + String(s.dropFirst(7)) }
        if s.hasPrefix("//") { s = "https:" + s }
        if !s.hasPrefix("https://") && !s.hasPrefix("http://") {
            s = "https://imagev2.xmcdn.com/" + String(s.drop(while: { $0 == "/" }))
        }
        return s
    }

    private static func cleanText(_ raw: String) -> String {
        var s = raw
            .replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "</p>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&#39;", with: "'")
        s = s.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func nonEmpty(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// 发现页分类（关键词口径；与 Android DiscoverCatalog 对齐）。
    static let categories: [(id: String, name: String, keyword: String)] = [
        ("novel", "有声小说", "有声小说"),
        ("pingshu", "评书", "评书"),
        ("kids", "儿童故事", "儿童故事"),
        ("history", "历史", "历史"),
        ("mystery", "悬疑", "悬疑"),
        ("radio", "广播剧", "广播剧"),
        ("talk", "相声", "相声"),
        ("english", "英语", "英语"),
    ]

    static func keyword(forCategory id: String) -> String {
        categories.first { $0.id == id }?.keyword ?? "有声书"
    }
}
