import Foundation
import XCTest
@testable import tingshu

/// 仅在独立测速工作流启用的模拟器诊断：从用户点章到播放时钟前进，目录加载不计入。
/// 保留应用默认的网络会话、调度和错误处理；日志只输出固定标签和数值。
final class ChapterStartupBenchmark: XCTestCase {
    @MainActor
    func testPairedChapterStartup() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MEASURE_CHAPTER_STARTUP"] == "1",
                          "STARTUP_BENCH status=disabled")
        #if targetEnvironment(simulator)
        let router = SourceRouter(apiClient: APIClient(), biliAdapter: BiliAdapter())
        let repository = await router.playbackRepository
        let bvid = "BV1xt4y1D7yA"
        let bili = album(SourceRegistry.BILI, id: SourceRouter.biliAlbumId(from: bvid), path: bvid)
        let tingyou = album(SourceRegistry.TINGYOU, id: 1_774_038_097)
        var chapters: [String: Chapter] = [:]

        // 与详情页共用目录入口：B 站 playablePages 会预填同一个适配器的分 P 缓存。
        for (book, index) in [(bili, 0), (tingyou, 1)] {
            try Task.checkCancellation()
            do {
                let rows = try await router.chapters(src: book.source, albumId: book.albumId,
                                                     detailPath: book.detailPath)
                guard let chapter = rows.first(where: { $0.index == index && !$0.isPaid }) else {
                    print("STARTUP_BENCH stage=catalog source=\(book.source) status=missing")
                    continue
                }
                chapters[book.source] = chapter
                print("STARTUP_BENCH stage=catalog source=\(book.source) status=ready")
            } catch {
                try Task.checkCancellation()
                let status = error is BiliRiskError ? "denied" : category(error.localizedDescription)
                print("STARTUP_BENCH stage=catalog source=\(book.source) status=\(status)")
            }
        }

        var deltas: [Int64] = []
        for round in 1...4 {
            let order = round.isMultiple(of: 2) ? [tingyou, bili] : [bili, tingyou]
            var samples: [String: Int64] = [:]
            for book in order {
                guard let chapter = chapters[book.source] else { continue }
                try Task.checkCancellation()
                let prefix = "STARTUP_BENCH stage=sample round=\(round) source=\(book.source)"
                if let ms = try await sample(book, chapter: chapter, repository: repository, prefix: prefix,
                                             checkSeek: round == 4 && book.source == SourceRegistry.BILI) {
                    samples[book.source] = ms
                } else {
                    // 本次调用失败后停止该源，不追加测试层重试。
                    chapters.removeValue(forKey: book.source)
                }
            }
            guard let b = samples[bili.source], let t = samples[tingyou.source] else { break }
            deltas.append(b - t)
            print("STARTUP_BENCH stage=pair round=\(round) bili_ms=\(b) tingyou_ms=\(t) delta_ms=\(b - t)")
        }

        guard !deltas.isEmpty else {
            print("STARTUP_BENCH stage=summary status=no_pairs pairs=0")
            throw XCTSkip("STARTUP_BENCH status=no_pairs")
        }
        deltas.sort()
        let median = Double(deltas[(deltas.count - 1) / 2] + deltas[deltas.count / 2]) / 2
        let status = deltas.count == 4 ? "complete" : "partial"
        print("STARTUP_BENCH stage=summary status=\(status) pairs=\(deltas.count) median_delta_ms=\(median)")
        #else
        throw XCTSkip("STARTUP_BENCH status=simulator_only")
        #endif
    }

    #if targetEnvironment(simulator)
    @MainActor
    private func sample(_ book: Album, chapter: Chapter, repository: PlaybackRepository,
                        prefix: String, checkSeek: Bool) async throws -> Int64? {
        let key = PlayUri.build(src: book.source, albumId: book.albumId, chapterIdx: chapter.index)
        guard ChapterAudioCache.shared.cachedFileURL(forKey: key) == nil else {
            print("\(prefix) status=already_cached")
            return nil
        }
        // 单章队列不触发后续整章预取；每轮新播放器不复用上一轮的直链或缓冲。
        let pm = PlaybackManager(playbackRepository: repository)
        defer { pm.stopStartupBenchmark() }
        let clock = ContinuousClock()
        let start = clock.now
        let deadline = start.advanced(by: .seconds(25))
        // 失败等待单列，禁止把失败耗时或 25 秒截断值当作成功起播时间。
        func waitMs() -> Int64 {
            let elapsed = start.duration(to: clock.now).components
            return elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000
        }
        var checkpoints: [Int64] = [1_000, 3_000, 6_000, 10_000, 20_000]
        let baseline = pm.startupClockMsProvider()
        pm.playQueue(album: book, chapters: [chapter], startArrayPosition: 0)
        while true {
            if let message = pm.playbackError {
                print("\(prefix) status=\(category(message)) waited_ms=\(waitMs()) \(pm.startupBenchmarkSnapshot(since: baseline))")
                return nil
            }
            if let ms = pm.lastStartupMs, (0...25_000).contains(ms) {
                guard !pm.startupHistory.lastWasCached else {
                    print("\(prefix) status=already_cached")
                    return nil
                }
                let stages = pm.startupHistory.lastAddressMs.map {
                    " address_ms=\($0) after_address_ms=\(ms - $0)"
                } ?? ""
                print("\(prefix) status=playing ms=\(ms)\(stages)")
                if book.source == SourceRegistry.BILI {
                    print("\(prefix) status=started_media \(pm.startupBenchmarkSnapshot(since: baseline))")
                }
                if checkSeek { try await verifySeek(pm) }
                return ms
            }
            guard clock.now < deadline else {
                print("\(prefix) status=timeout waited_ms=\(waitMs()) \(pm.startupBenchmarkSnapshot(since: baseline))")
                return nil
            }
            if let threshold = checkpoints.first, waitMs() >= threshold {
                checkpoints.removeFirst()
                print("\(prefix) status=pending waited_ms=\(waitMs()) \(pm.startupBenchmarkSnapshot(since: baseline))")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// After the final paired measurement, verify that an uncached seek well
    /// beyond the opening buffer plays at the requested part of the chapter.
    @MainActor private func verifySeek(_ pm: PlaybackManager) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(12))
        let start = pm.startupClockMsProvider()
        pm.seek(to: 60_000)
        var first: Double?
        while clock.now < deadline && pm.playbackError == nil {
            if let position = pm.benchmarkPlayingPosition, (58...64).contains(position) {
                if let first, position > first + 0.1 {
                    print("STARTUP_BENCH stage=seek status=playing target_s=60 ms=\(pm.startupClockMsProvider() - start) \(pm.startupBenchmarkSnapshot(since: start))")
                    return
                }
                if first == nil { first = position }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        print("STARTUP_BENCH stage=seek status=failed \(pm.startupBenchmarkSnapshot(since: start))")
        XCTFail("Playback did not advance near the seek target")
    }

    private func category(_ message: String) -> String {
        let denied = ["HTTP 401", "HTTP 403", "HTTP 412", "HTTP 429", "风控", "code=-352", "code=-412", "code=-509"]
        if denied.contains(where: { message.contains($0) }) { return "denied" }
        if message.contains("超时") || message.contains("-1001") { return "timeout" }
        if message.contains("网络") || message.contains("NSURLErrorDomain") { return "network" }
        return "error"
    }

    private func album(_ source: String, id: Int64, path: String? = nil) -> Album {
        Album(albumId: id, title: source, author: nil, teller: nil, coverUrl: nil, intro: nil,
              category: nil, categoryId: nil, type: nil, typeId: nil, status: nil, chapterCount: 1,
              updatedAt: nil, playCount: nil, available: true, source: source, detailPath: path)
    }
    #endif
}
