import Foundation
import Combine
import CryptoKit

@MainActor
final class IPADownloadManager: ObservableObject {
    enum Phase: Equatable {
        case idle
        case downloading(Int, Int)
        case ready(URL)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var progress: Double = 0

    private let directory: URL?
    private let fetch: IPAFileTransfer.Fetch?
    private var current: Task<URL, Error>?
    private var generation = UUID()

    init(directory: URL? = nil, fetch: IPAFileTransfer.Fetch? = nil) {
        self.directory = directory
        self.fetch = fetch
    }

    func download(routes: [URL], direct: URL, expectedSize: Int, sha256: String) async {
        guard current == nil, !Task.isCancelled else { return }
        guard !routes.isEmpty else { phase = .failed("没有可用的下载链接"); return }
        let token = UUID()
        generation = token
        progress = 0
        phase = .downloading(1, routes.count)
        let work = Task { [weak self, directory, fetch] in
            try await IPAFileTransfer.shared.run(
                routes: routes, direct: direct, size: expectedSize, sha256: sha256,
                directory: directory, fetch: fetch
            ) { [weak self] index, count in
                guard let self, self.generation == token else { return }
                self.phase = .downloading(index + 1, routes.count)
                self.progress = min(1, Double(count) / Double(expectedSize))
            }
        }
        current = work
        defer { if generation == token { current = nil } }
        do {
            let url = try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                work.cancel()
            }
            guard generation == token else { return }
            try Task.checkCancellation()
            progress = 1
            phase = .ready(url)
        } catch {
            guard generation == token else { return }
            if Task.isCancelled || error is CancellationError {
                phase = .idle
            } else {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func reset() {
        generation = UUID()
        current?.cancel()
        current = nil
        phase = .idle
        progress = 0
    }
}

/// 分段文件在应用的 Caches 内按可信摘要隔离。普通页和强制页不能同时写同一文件。
actor IPAFileTransfer {
    static let shared = IPAFileTransfer()
    static let chunkSize = 256 * 1024
    /// 每条线路独立调节窗口，连续失败最多重试两次。重试成功后先稳定一段再加大。
    struct ChunkWindow {
        private(set) var bytes = IPAFileTransfer.chunkSize
        private(set) var retries = 0

        mutating func retry() -> Bool {
            guard retries < 2 else { return false }
            bytes = max(64 * 1024, bytes / 2)
            retries += 1
            return true
        }

        mutating func received(in elapsed: TimeInterval) {
            if elapsed >= 4 {
                bytes = max(64 * 1024, bytes / 2)
            } else if elapsed <= 1.5 && retries == 0 {
                bytes = min(1024 * 1024, bytes * 2)
            }
            retries = 0
        }
    }

    typealias Fetch = @Sendable (URLRequest) async throws -> (URL, URLResponse)
    typealias Progress = @MainActor @Sendable (Int, Int) -> Void
    private var writing = Set<URL>()

    // Sharing an IPA does not mean it was installed. Check the running bundle
    // on launch, within the same actor that owns downloads and their folders.
    func cleanupInstalled(version: String, build: String?, directory: URL? = nil) {
        let fm = FileManager.default
        guard version.range(of: #"^[0-9]{1,5}(?:\.[0-9]{1,5}){1,2}\z"#, options: .regularExpression) != nil,
              let base = directory ?? fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let root = directory != nil ? base.appendingPathComponent("IPAUpdates", isDirectory: true)
            : NMTSStorage.cacheDirectory("IPAUpdates")
        func children(_ dir: URL) -> [URL] {
            guard let attrs = try? dir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  attrs.isDirectory == true, attrs.isSymbolicLink == false else { return [] }
            return (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        }
        for folder in children(root) {
            guard !writing.contains(folder),
                  folder.lastPathComponent.range(of: #"^[0-9a-f]{64}\z"#, options: .regularExpression) != nil else { continue }
            for file in children(folder) {
                let name = file.lastPathComponent
                // download.part has no version. Never infer one from its directory.
                guard name.range(of: #"^NMTS-unsigned-[0-9]{1,5}(?:\.[0-9]{1,5}){1,2}(?:-[0-9]+)?\.ipa\z"#,
                                 options: .regularExpression) != nil,
                      let package = UpdateInfo.parseIPAVersion(name),
                      let attrs = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      attrs.isRegularFile == true, attrs.isSymbolicLink == false else { continue }
                let order = UpdateInfo.compare(package.version, version)
                if order > 0 { continue }
                if order == 0, let raw = package.build {
                    guard let target = Int(raw), let installed = Int(build ?? ""), target <= installed else { continue }
                }
                try? fm.removeItem(at: file)
            }
        }
    }

    enum Failure: LocalizedError, Equatable {
        case invalid, busy, integrity, unavailable, range, transient

        var errorDescription: String? {
            switch self {
            case .invalid: return "无法确认安装包信息，请重新检查更新。"
            case .busy: return "正在下载此版本，请稍后重试。"
            case .integrity: return "安装包校验失败，请切换下载源重试。"
            case .unavailable, .range, .transient: return "下载中断，已保留可用进度。请重试或切换下载源。"
            }
        }
    }

    /// URLSession 将每一段先写入独立临时文件。未确认区间的内容绝不拼到断点上。
    private static func session(full: Bool) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 7
        config.timeoutIntervalForResource = full ? 120 : 12
        return URLSession(configuration: config)
    }

    func run(routes: [URL], direct: URL, size: Int, sha256: String,
             directory: URL?, fetch: Fetch?, progress: @escaping Progress) async throws -> URL {
        try Task.checkCancellation()
        let digest = (sha256.hasPrefix("sha256:") ? String(sha256.dropFirst(7)) : sha256).lowercased()
        let allowed = Set(DownloadMirrors.candidates(for: direct.absoluteString))
        guard (4...536_870_912).contains(size), !routes.isEmpty, routes.count <= allowed.count,
              IPADownloadRoutes.isRelease(direct.absoluteString),
              routes.allSatisfy({ allowed.contains($0.absoluteString) }),
              digest.utf8.count == 64, digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw Failure.invalid }

        let fm = FileManager.default
        let base = try directory ?? fm.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let root = directory != nil ? base.appendingPathComponent("IPAUpdates", isDirectory: true)
            : NMTSStorage.cacheDirectory("IPAUpdates")
        let folder = root
            .appendingPathComponent(digest, isDirectory: true)
        guard writing.insert(folder).inserted else { throw Failure.busy }
        defer { writing.remove(folder) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        let partial = folder.appendingPathComponent("download.part")
        let final = folder.appendingPathComponent(direct.lastPathComponent)
        if fm.fileExists(atPath: final.path) {
            if try verified(final, size: size, digest: digest) { return final }
            try fm.removeItem(at: final)
        }
        var offset = 0
        if fm.fileExists(atPath: partial.path) { offset = try length(partial) }
        if offset == size, try verified(partial, size: size, digest: digest) {
            try fm.moveItem(at: partial, to: final)
            return final
        }
        if offset >= size || (offset > 0 && !hasZIPHeader(partial)) {
            try fm.removeItem(at: partial)
            offset = 0
        }

        let segments = Self.session(full: false)
        let full = Self.session(full: true)
        defer { segments.invalidateAndCancel(); full.invalidateAndCancel() }
        let load: Fetch = fetch ?? { request in
            let session = request.value(forHTTPHeaderField: "Range") == nil ? full : segments
            return try await session.download(for: request, delegate: IPATransferLimit(size: size))
        }
        var retryWhole = [Int]()
        var invalidPackage = false
        for (index, url) in routes.enumerated() {
            try Task.checkCancellation()
            let resumed = offset > 0
            var window = ChunkWindow()
            await progress(index, offset)
            while offset < size {
                try Task.checkCancellation()
                let end = min(offset + window.bytes, size) - 1
                let started = ProcessInfo.processInfo.systemUptime
                let request = Self.request(url, range: offset...end)
                do {
                    let (temp, response) = try await load(request)
                    defer { try? fm.removeItem(at: temp) }
                    try Task.checkCancellation()
                    let status = try check(response, size: size, range: offset...end)
                    if status == 200 {
                        // 服务器忽略 Range。只接受独立、完整且通过校验的 200，保留原断点至校验完成。
                        guard try verified(temp, size: size, digest: digest) else { throw Failure.integrity }
                        try fm.moveItem(at: temp, to: final)
                        try? fm.removeItem(at: partial)
                        return final
                    }
                    let received = try length(temp)
                    if received < end - offset + 1 { throw Failure.transient }
                    guard received == end - offset + 1 else { throw Failure.range }
                    let chunk = try Data(contentsOf: temp)
                    guard chunk.count == end - offset + 1 else { throw Failure.range }
                    if offset == 0 {
                        guard chunk.starts(with: Self.zip) else { throw Failure.integrity }
                        try chunk.write(to: partial, options: .atomic)
                    } else {
                        let handle = try FileHandle(forWritingTo: partial)
                        defer { try? handle.close() }
                        guard try handle.seekToEnd() == UInt64(offset) else { throw Failure.invalid }
                        do { try handle.write(contentsOf: chunk) }
                        catch { try? handle.truncate(atOffset: UInt64(offset)); throw error }
                    }
                    window.received(in: ProcessInfo.processInfo.systemUptime - started)
                    offset = end + 1
                    await progress(index, offset)
                } catch {
                    try Task.checkCancellation()
                    if error is CancellationError || error is CocoaError { throw error }
                    let code = (error as? URLError)?.code
                    let transient = code == .timedOut || code == .networkConnectionLost ||
                        (error as? Failure) == .transient
                    if transient && window.retry() {
                        try await Task.sleep(for: .milliseconds(150 * window.retries))
                        continue
                    }
                    if let failure = error as? Failure {
                        switch failure {
                        case .integrity: invalidPackage = true
                        case .range: retryWhole.append(index)
                        default: break
                        }
                    }
                    if code == .timedOut { retryWhole.append(index) }
                    break
                }
            }
            if offset == size {
                if try verified(partial, size: size, digest: digest) {
                    try fm.moveItem(at: partial, to: final)
                    return final
                }
                // 混合线路或旧断点可能有坏段；可让完成末段的线路独立补一次全包。
                try fm.removeItem(at: partial)
                invalidPackage = true
                offset = 0
                if resumed { retryWhole.append(index) }
            }
        }

        // 416、错误的 206 等优先换线保住断点，最后再对相应线路有限次尝试无 Range 请求。
        for index in retryWhole {
            try Task.checkCancellation()
            await progress(index, offset)
            do {
                let (temp, response) = try await load(Self.request(routes[index], range: nil))
                defer { try? fm.removeItem(at: temp) }
                try Task.checkCancellation()
                guard try check(response, size: size, range: nil) == 200,
                      try verified(temp, size: size, digest: digest) else { throw Failure.integrity }
                try fm.moveItem(at: temp, to: final)
                try? fm.removeItem(at: partial)
                return final
            } catch {
                try Task.checkCancellation()
                if let failure = error as? Failure, case .integrity = failure { invalidPackage = true }
                if error is CocoaError { throw error }
            }
        }
        throw invalidPackage ? Failure.integrity : Failure.unavailable
    }

    private static func request(_ url: URL, range: ClosedRange<Int>?) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 7)
        if let range { request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range") }
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        return request
    }

    private func check(_ response: URLResponse, size: Int, range: ClosedRange<Int>?) throws -> Int {
        guard let http = response as? HTTPURLResponse, http.url?.scheme == "https",
              (http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity"
        else { throw Failure.unavailable }
        switch http.statusCode {
        case 200:
            guard http.value(forHTTPHeaderField: "Content-Range") == nil,
                  http.expectedContentLength < 0 || http.expectedContentLength == Int64(size)
            else { throw Failure.range }
        case 206:
            guard let range,
                  http.value(forHTTPHeaderField: "Content-Range")?.lowercased() ==
                      "bytes \(range.lowerBound)-\(range.upperBound)/\(size)"
            else { throw Failure.range }
            let length = http.expectedContentLength
            if length >= 0 && length < Int64(range.count) { throw Failure.transient }
            guard length < 0 || length == Int64(range.count) else { throw Failure.range }
        case 408, 500, 502, 503, 504: throw Failure.transient
        case 416: throw Failure.range
        default: throw Failure.unavailable
        }
        return http.statusCode
    }

    private static let zip: [UInt8] = [0x50, 0x4b, 0x03, 0x04]

    private func length(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.size] as? NSNumber)?.intValue ?? 0
    }

    private func hasZIPHeader(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 4)) == Data(Self.zip)
    }

    private func verified(_ url: URL, size: Int, digest: String) throws -> Bool {
        guard try length(url) == size, hasZIPHeader(url) else { return false }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: Self.chunkSize), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined() == digest
    }
}

/// 持续低速、异常超长或降级到非 HTTPS 时停止该路。用户取消由上层 Task 单独判断。
final class IPATransferLimit: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let size: Int64
    private let start = ProcessInfo.processInfo.systemUptime

    init(size: Int) { self.size = Int64(size) }

    static func tooSlow(bytes: Int64, elapsed: TimeInterval) -> Bool {
        elapsed >= 8 && Double(bytes) < elapsed * 32_768
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        if totalBytesWritten > size || totalBytesExpectedToWrite > size ||
            Self.tooSlow(bytes: totalBytesWritten, elapsed: elapsed) {
            downloadTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url?.scheme == "https" ? request : nil)
    }
}
