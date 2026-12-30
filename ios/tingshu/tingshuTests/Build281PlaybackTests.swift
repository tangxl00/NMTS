import XCTest
@testable import tingshu

/// 同一章反复 Range 请求和镜像重建的行为回归；使用 nil repository，绝不请求媒体。
final class Build281PlaybackTests: XCTestCase {
    private static let primary = "https://upos-sz-mirrorcos.bilivideo.com/audio/test.m4s"
    private static let mirrors = (1...4).map {
        "https://upos-sz-mirror\($0).bilivideo.com/audio/test.m4s"
    }

    @MainActor
    private func fixture(clock: @escaping () -> Int64, source: String = SourceRegistry.BILI)
        -> (PlaybackManager, String) {
        let defaults = UserDefaults(suiteName: "Build281Playback-\(UUID().uuidString)")
        let skip = defaults.map { SkipSettingsStore(defaults: $0) } ?? SkipSettingsStore()
        let pm = PlaybackManager(playbackRepository: nil, skipStore: skip)
        pm.startupClockMsProvider = clock
        pm.resolveClockMsProvider = { 0 }
        let album = Album(albumId: 281001, title: "起播回归", author: nil, teller: nil,
                          coverUrl: nil, intro: nil, category: nil, categoryId: nil,
                          type: nil, typeId: nil, status: nil, chapterCount: nil,
                          updatedAt: nil, playCount: nil, available: true,
                          source: source, detailPath: nil)
        let chapter = Chapter(chapterId: 281, index: 0, title: "测试章", durationSec: 1_500)
        pm.prepareQueue(album: album, chapters: [chapter], start: .arrayPosition(0),
                        startPosMs: 45_000, silentWrite: true)
        let key = PlayUri.build(src: source, albumId: album.albumId, chapterIdx: chapter.index)
        pm.seedResolvedCacheForTesting(key: key, url: Self.primary,
                                      mirrors: Self.mirrors, resolvedAtMs: 0)
        return (pm, key)
    }

    @MainActor
    func testOnlyStalledBiliPrimaryGetsAnEarlyMirrorSwitch() {
        var now: Int64 = 0
        let (pm, key) = fixture(clock: { now })
        pm.play()
        _ = pm.prepareCachedServe(forKey: key)
        let original = pm.chapterLoadGenerationForTesting
        now = 3_000
        pm.handleFirstDataDeadline(uri: key, generation: original, forwardedBytes: 2)
        XCTAssertEqual(pm.prepareCachedServe(forKey: key), Self.mirrors[0])
        XCTAssertEqual(pm.currentPositionMs, 45_000)
        let backup = pm.chapterLoadGenerationForTesting
        XCTAssertNotEqual(backup, original)
        pm.handleChapterLoadFailure(ownerKey: key, statusCode: 403, sourceHost: "bilivideo.com",
                                    generation: original)
        XCTAssertEqual(pm.prepareCachedServe(forKey: key), Self.mirrors[0], "旧主线不能清除备用地址")
        XCTAssertEqual(pm.forbiddenSelfHealCountForTesting, 0)
        XCTAssertEqual(pm.chapterLoadGenerationForTesting, backup)
        pm.handleFirstDataDeadline(uri: key, generation: backup, forwardedBytes: 0)
        XCTAssertEqual(pm.mirrorAttemptsForTesting, 1)
        pm.retryCurrentChapter()
        _ = pm.prepareCachedServe(forKey: key)
        pm.handleFirstDataDeadline(uri: key, generation: original, forwardedBytes: 0)
        XCTAssertEqual(pm.mirrorAttemptsForTesting, 0, "同章重试不能被过期的计时器切走")
    }

    @MainActor
    func testEarlyMirrorSwitchRespectsPlaybackDataSourceAndBudget() {
        var now: Int64 = 0
        for source in [SourceRegistry.BILI, SourceRegistry.TINGYOU] {
            now = 0
            let (pm, key) = fixture(clock: { now }, source: source)
            let generation = pm.chapterLoadGenerationForTesting
            let deadline = { (bytes: Int64) in
                pm.handleFirstDataDeadline(uri: key, generation: generation, forwardedBytes: bytes)
                XCTAssertEqual(pm.chapterLoadGenerationForTesting, generation)
                XCTAssertEqual(pm.mirrorAttemptsForTesting, 0)
            }
            now = 3_000
            pm.play()
            deadline(0) // 尚无备选线路
            _ = pm.prepareCachedServe(forKey: key)
            deadline(3) // 音频已经开始传输
            if source == SourceRegistry.TINGYOU { deadline(0) }
            pm.pause()
            deadline(0)
            pm.play()
            now = PlaybackManager.chapterStartupTimeoutMs
            deadline(0)
        }
    }

    func testBoundedProbeAndSeekStopAtTheirEndButOpenRangeKeepsStreaming() {
        let remaining = PlaybackManager.remainingRangeBytes
        XCTAssertEqual(remaining(0, 2, 0, false), 2)
        XCTAssertEqual(remaining(0, 2, 1, false), 1)
        XCTAssertEqual(remaining(700, 8, 703, false), 5)
        XCTAssertEqual(remaining(700, 8, 708, false), 0)
        XCTAssertEqual(remaining(700, 8, 709, false), 0)
        XCTAssertNil(remaining(700, 8, 709, true))
    }

    func testInfoOnlyProbeHandlesSplitHeaderWithoutReadingTheChapter() {
        var probe = PlaybackManager.InfoProbe()
        probe.append(Data([0, 0, 0, 32, 0x66]))
        XCTAssertFalse(probe.complete)
        XCTAssertNil(probe.mime)
        probe.append(Data("typisom".utf8))
        XCTAssertTrue(probe.complete)
        XCTAssertEqual(probe.mime, "audio/mp4")
        probe.append(Data(repeating: 0, count: 1024))
        XCTAssertEqual(probe.bytes.count, 8)
        var other = PlaybackManager.InfoProbe()
        other.append(Data("not mp4!".utf8))
        XCTAssertTrue(other.complete)
        XCTAssertNil(other.mime)
    }

    func testStartupMediansExcludeCachesAndKeepLastFivePerSource() {
        var history = ChapterStartupHistory()
        history.record(source: SourceRegistry.BILI, elapsedMs: 15, cached: true)
        XCTAssertNil(history.summary(for: SourceRegistry.BILI))
        for t: Int64 in [9_000, 50, 100, 90, 1_000, 200] {
            history.record(source: SourceRegistry.BILI, elapsedMs: t, cached: false)
        }
        history.record(source: SourceRegistry.TINGYOU, elapsedMs: 200, cached: false)
        history.record(source: SourceRegistry.TINGYOU, elapsedMs: 400, cached: false)
        history.record(source: SourceRegistry.BILI, elapsedMs: 5, cached: true)
        XCTAssertTrue(history.lastWasCached)
        XCTAssertEqual(history.summary(for: SourceRegistry.BILI)?.count, 5)
        XCTAssertEqual(history.summary(for: SourceRegistry.BILI)?.medianMs, 100)
        XCTAssertEqual(history.summary(for: SourceRegistry.TINGYOU)?.medianMs, 300)
        XCTAssertNil(history.medianDifferenceMs)
        history.record(source: SourceRegistry.TINGYOU, elapsedMs: 550, cached: false, addressMs: 150)
        XCTAssertEqual(history.medianDifferenceMs, -300)
        XCTAssertEqual(history.lastAddressMs, 150)
        history.record(source: SourceRegistry.BILI, elapsedMs: 50, cached: true, addressMs: 20)
        XCTAssertNil(history.lastAddressMs)
        XCTAssertEqual(history.medianDifferenceMs, -300)
    }

    @MainActor
    func testRepeatedCachedRangesDoNotRefillConsumedMirrorsOrResetAttempts() {
        let (pm, key) = fixture(clock: { 0 })
        XCTAssertEqual(pm.prepareCachedServe(forKey: key), Self.primary)
        for attempt in 1...PlaybackManager.mirrorRetryLimit {
            XCTAssertEqual(pm.mirrorRetryDecision(for: URLError(.timedOut)),
                           .retry(next: Self.mirrors[attempt - 1], attempt: attempt))
            // 原缺陷：每次缓存命中把完整链装回并将 attempts 清零。
            XCTAssertEqual(pm.prepareCachedServe(forKey: key), Self.primary)
            XCTAssertEqual(pm.mirrorAttemptsForTesting, attempt)
            XCTAssertEqual(pm.mirrorCandidatesCountForTesting, Self.mirrors.count - attempt)
        }
        XCTAssertEqual(pm.mirrorRetryDecision(for: URLError(.timedOut)), .exhausted(attempts: 3))
        XCTAssertEqual(pm.mirrorCandidatesCountForTesting, 1, "即使还有候选也不得突破三次预算")
    }

    @MainActor
    func testWatchdogRebuildUsesNextCachedMirrorAndPreservesResumeState() {
        var now: Int64 = 0
        let (pm, key) = fixture(clock: { now })
        _ = pm.prepareCachedServe(forKey: key)
        let initialLoads = pm.chapterLoadCountForTesting
        for attempt in 1...3 {
            now = Int64(attempt) * 20_000
            pm.handleStartupWatchdog(uri: key, extended: false, forwardedBytes: 0)
            XCTAssertEqual(pm.chapterLoadCountForTesting, initialLoads + attempt)
            XCTAssertEqual(pm.prepareCachedServe(forKey: key), Self.mirrors[attempt - 1])
            XCTAssertEqual(pm.mirrorAttemptsForTesting, attempt)
            XCTAssertEqual(pm.currentPositionMs, 45_000)
            XCTAssertTrue(pm.historyWriteSuppressed, "镜像重建不得解除静默续播定位")
        }
        now = 79_000
        pm.handleStartupWatchdog(uri: key, extended: false, forwardedBytes: 0)
        XCTAssertFalse(pm.isChapterLoading)
        XCTAssertTrue(pm.playbackError?.contains("已自动换镜像 3 次") == true)
        XCTAssertEqual(pm.chapterLoadCountForTesting, initialLoads + 3)
    }

    @MainActor
    func testContinuousSlowDataStillEndsAtTotalStartupDeadline() {
        var now: Int64 = 0
        let (pm, key) = fixture(clock: { now })
        let floor = PlaybackManager.streamProgressFloorBytes
        for window in 1...3 {
            now = Int64(window) * 20_000
            pm.handleStartupWatchdog(uri: key, extended: window > 1,
                                     forwardedBytes: Int64(window) * floor)
            XCTAssertTrue(pm.isChapterLoading)
            XCTAssertNil(pm.playbackError, "预算内有实质进展仍可缓冲")
        }
        now = PlaybackManager.chapterStartupTimeoutMs
        pm.handleStartupWatchdog(uri: key, extended: true, forwardedBytes: 4 * floor)
        XCTAssertFalse(pm.isChapterLoading, "原实现有数据便无限延期，永不离开加载中")
        XCTAssertFalse(pm.isPlaying)
        XCTAssertTrue(pm.playbackError?.contains("起播总等待") == true)
    }

    @MainActor
    func testMirrorRebuildCannotRestartDeadlineOrOverscheduleRemainingBudget() {
        var now: Int64 = 0
        let (pm, key) = fixture(clock: { now })
        now = 79_000
        pm.rebuildForMirrorRetry()
        XCTAssertEqual(pm.startupWatchdogDelayMs(), 1_000,
                       "临近上限换镜像时不得重新等待完整20秒")
        XCTAssertEqual(pm.currentPositionMs, 45_000)
        now = 80_000
        pm.handleStartupWatchdog(uri: key, extended: false,
                                 forwardedBytes: PlaybackManager.streamProgressFloorBytes)
        XCTAssertFalse(pm.isChapterLoading)
        XCTAssertTrue(pm.playbackError?.contains("起播总等待") == true)
    }

    @MainActor
    func testManualRetryStartsFreshBudgetAndCanRestoreCachedMirrors() {
        var now: Int64 = 0
        let (pm, key) = fixture(clock: { now })
        _ = pm.prepareCachedServe(forKey: key)
        _ = pm.mirrorRetryDecision(for: URLError(.timedOut))
        XCTAssertEqual(pm.mirrorAttemptsForTesting, 1)
        now = 79_000
        pm.retryCurrentChapter()
        XCTAssertEqual(pm.mirrorAttemptsForTesting, 0)
        XCTAssertEqual(pm.prepareCachedServe(forKey: key), Self.primary)
        XCTAssertEqual(pm.mirrorCandidatesCountForTesting, Self.mirrors.count)
        now = 80_000
        XCTAssertEqual(pm.startupWatchdogDelayMs(), 20_000)
        pm.handleStartupWatchdog(uri: key, extended: false,
                                 forwardedBytes: PlaybackManager.streamProgressFloorBytes)
        XCTAssertTrue(pm.isChapterLoading)
        XCTAssertNil(pm.playbackError)
        now = 159_000
        pm.handleStartupWatchdog(uri: key, extended: true,
                                 forwardedBytes: 2 * PlaybackManager.streamProgressFloorBytes)
        XCTAssertFalse(pm.isChapterLoading)
    }

    @MainActor
    func testBiliTotalDeadlineDoesNotChangeOtherSourceSlowBuffering() {
        var now: Int64 = 0
        let (pm, key) = fixture(clock: { now }, source: SourceRegistry.TINGYOU)
        now = PlaybackManager.chapterStartupTimeoutMs
        pm.handleStartupWatchdog(uri: key, extended: true,
                                 forwardedBytes: PlaybackManager.streamProgressFloorBytes)
        XCTAssertTrue(pm.isChapterLoading)
        XCTAssertNil(pm.playbackError)
        XCTAssertEqual(pm.startupWatchdogDelayMs(), 20_000)
    }

    @MainActor
    func testPausedStartupNeverResumesWhenWatchdogChangesMirror() {
        var now: Int64 = 0
        let (pm, key) = fixture(clock: { now })
        pm.play()
        XCTAssertTrue(pm.playbackRequested, "加载尚未就绪时也须记住用户播放意图")
        pm.pause()
        XCTAssertFalse(pm.playbackRequested)
        _ = pm.prepareCachedServe(forKey: key)
        now = 20_000
        pm.handleStartupWatchdog(uri: key, extended: false, forwardedBytes: 0)
        XCTAssertEqual(pm.prepareCachedServe(forKey: key), Self.mirrors[0])
        XCTAssertFalse(pm.playbackRequested, "看门狗内部换线不得覆盖用户暂停")
        XCTAssertFalse(pm.isPlaying)
    }

    @MainActor
    func testSilentPreloadMirrorRebuildPreservesPausedIntent() {
        let (pm, _) = fixture(clock: { 0 })
        XCTAssertFalse(pm.playbackRequested)
        pm.rebuildForMirrorRetry()
        XCTAssertFalse(pm.playbackRequested)
        XCTAssertFalse(pm.isPlaying)
        XCTAssertTrue(pm.historyWriteSuppressed)
        XCTAssertEqual(pm.currentPositionMs, 45_000)
    }

    @MainActor
    func testTimedOutStartupIgnoresLateFailureRebuildAndResolutionUntilManualRetry() {
        var now: Int64 = 0
        let (pm, key) = fixture(clock: { now })
        let oldGeneration = pm.chapterLoadGenerationForTesting
        _ = pm.prepareCachedServe(forKey: key)
        now = 80_000
        pm.handleStartupWatchdog(uri: key, extended: true, forwardedBytes: 65_536)
        let loads = pm.chapterLoadCountForTesting
        let message = pm.playbackError
        XCTAssertNotNil(message)
        XCTAssertEqual(pm.mirrorRetryDecision(for: URLError(.timedOut)), .notRetryable)
        pm.rebuildForMirrorRetry()
        pm.requestForbiddenSelfHeal(ownerKey: key, sourceHost: "upos-sz-mirrorcos.bilivideo.com")
        XCTAssertNil(pm.acceptResolvedPlayback(playUrls: [Self.mirrors[0]],
                                              ownerKey: key, generation: oldGeneration))
        XCTAssertEqual(pm.chapterLoadCountForTesting, loads)
        XCTAssertEqual(pm.playbackError, message)
        XCTAssertFalse(pm.isChapterLoading)
        XCTAssertFalse(pm.playbackRequested)
        pm.retryCurrentChapter()
        XCTAssertEqual(pm.chapterLoadCountForTesting, loads + 1)
        XCTAssertTrue(pm.isChapterLoading)
        XCTAssertTrue(pm.playbackRequested)
        XCTAssertNil(pm.playbackError)
    }

    @MainActor
    func testManualRetryAfterWatchdogSwitchedMirrorSkipsThatCurrentCachedURL() {
        var now: Int64 = 0
        let (pm, key) = fixture(clock: { now })
        _ = pm.prepareCachedServe(forKey: key)
        now = 20_000
        pm.handleStartupWatchdog(uri: key, extended: false, forwardedBytes: 0)
        XCTAssertEqual(pm.prepareCachedServe(forKey: key), Self.mirrors[0])
        pm.retryCurrentChapter()
        XCTAssertEqual(pm.prepareCachedServe(forKey: key), Self.mirrors[0])
        XCTAssertEqual(pm.mirrorAttemptsForTesting, 0, "用户重试开启新一轮预算")
        XCTAssertEqual(pm.mirrorRetryDecision(for: URLError(.timedOut)),
                       .retry(next: Self.mirrors[1], attempt: 1),
                       "当前缓存地址为b，下一镜像必须是c，不能再试b")
    }

    @MainActor
    func testDuplicateResolutionInOneLoadDoesNotResetConsumedMirrors() {
        let (pm, key) = fixture(clock: { 0 })
        let generation = pm.chapterLoadGenerationForTesting
        let urls = [Self.primary] + Self.mirrors
        XCTAssertEqual(pm.acceptResolvedPlayback(playUrls: urls, ownerKey: key, generation: generation),
                       Self.primary)
        XCTAssertEqual(pm.mirrorRetryDecision(for: URLError(.timedOut)),
                       .retry(next: Self.mirrors[0], attempt: 1))
        XCTAssertEqual(pm.acceptResolvedPlayback(playUrls: urls, ownerKey: key, generation: generation),
                       Self.primary)
        XCTAssertEqual(pm.mirrorRetryDecision(for: URLError(.timedOut)),
                       .retry(next: Self.mirrors[1], attempt: 2))
    }

    @MainActor
    func testLateResolutionFromPreviousLoadCannotOverwriteManualRetry() {
        let (pm, key) = fixture(clock: { 0 })
        let oldGeneration = pm.chapterLoadGenerationForTesting
        pm.retryCurrentChapter()
        let generation = pm.chapterLoadGenerationForTesting
        XCTAssertEqual(pm.acceptResolvedPlayback(playUrls: [Self.primary] + Self.mirrors,
                                                 ownerKey: key, generation: generation), Self.primary)
        _ = pm.mirrorRetryDecision(for: URLError(.timedOut))
        XCTAssertNil(pm.acceptResolvedPlayback(playUrls: [Self.mirrors[3], Self.primary],
                                              ownerKey: key, generation: oldGeneration))
        XCTAssertEqual(pm.prepareCachedServe(forKey: key), Self.primary)
        XCTAssertEqual(pm.mirrorRetryDecision(for: URLError(.timedOut)),
                       .retry(next: Self.mirrors[1], attempt: 2))
    }

    @MainActor
    func testLateResolutionForPreviousChapterCannotResetCurrentChapterMirrors() throws {
        let (pm, keyA) = fixture(clock: { 0 })
        let oldGeneration = pm.chapterLoadGenerationForTesting
        let album = try XCTUnwrap(pm.currentAlbum)
        let chapters = [
            Chapter(chapterId: 281, index: 0, title: "A", durationSec: 1_500),
            Chapter(chapterId: 282, index: 1, title: "B", durationSec: 1_500),
        ]
        pm.prepareQueue(album: album, chapters: chapters, start: .arrayPosition(1), silentWrite: true)
        let keyB = PlayUri.build(src: album.source, albumId: album.albumId, chapterIdx: 1)
        let generation = pm.chapterLoadGenerationForTesting
        XCTAssertEqual(pm.acceptResolvedPlayback(playUrls: [Self.primary] + Self.mirrors,
                                                 ownerKey: keyB, generation: generation), Self.primary)
        _ = pm.mirrorRetryDecision(for: URLError(.timedOut))
        XCTAssertNil(pm.acceptResolvedPlayback(playUrls: [Self.mirrors[3], Self.primary],
                                              ownerKey: keyA, generation: oldGeneration))
        XCTAssertEqual(pm.currentChapterIdx, 1)
        XCTAssertEqual(pm.mirrorRetryDecision(for: URLError(.timedOut)),
                       .retry(next: Self.mirrors[1], attempt: 2))
    }
}
