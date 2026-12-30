import XCTest
@testable import tingshu

/// 使用可控的假响应，完全不请求站点或音频。
final class BiliResolutionTests: XCTestCase {
    private typealias Key = BiliAdapter.StreamKey
    private typealias Pool = BiliResolutionPool<Key, [String]>

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var now: UInt64 = 0
        func read() -> UInt64 { lock.withLock { now } }
        func set(_ time: UInt64) { lock.withLock { now = time } }
    }

    private actor Fixture {
        private(set) var calls = 0
        private var open = false
        private var pending: [CheckedContinuation<Void, Never>] = []

        func nav() -> String {
            calls += 1
            return "nav-\(calls)"
        }

        func stream() async -> [String] {
            calls += 1
            let number = calls
            if !open { await withCheckedContinuation { pending.append($0) } }
            return ["primary-\(number)", "backup-\(number)"]
        }

        func release() {
            open = true
            for waiter in pending { waiter.resume() }
            pending.removeAll()
        }
    }

    private func waitFor(_ predicate: () async -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(3)
        while !(await predicate()) {
            if ContinuousClock.now >= deadline { return XCTFail("假请求未按期进入等待状态") }
            await Task.yield()
        }
    }

    func testSpeechTierAndHighestQualityChooseDifferentAvailableTracks() {
        let tracks: [(Int64, String?)] = [(302_000, "flac"), (192_000, "mp4a.40.2"),
            (130_000, "mp4a.40.2"), (66_000, "mp4a.40.2"), (0, nil), (32_000, "mp4a.40.2")]
        func pick(_ choices: ArraySlice<(Int64, String?)>, quality: Bool = false) -> Int64? {
            choices.map { BiliAdapter.audioRank(bandwidth: $0.0, codec: $0.1, preferQuality: quality) }
                .max(by: { $0 < $1 })?.1
        }
        XCTAssertEqual(pick(tracks[...]), 66_000)
        XCTAssertEqual(pick(tracks[...], quality: true), 302_000)
        XCTAssertEqual(pick(tracks[...2]), 130_000)
        XCTAssertEqual(pick(tracks[...1]), 302_000)
    }

    func testNavReuseIsPerAPIAndHitsDoNotRefreshTTL() async throws {
        let clock = Clock()
        let ttl = BiliSearchApi.WBI_KEY_TTL_MS
        let pool = BiliResolutionPool<String, String>(ttlMs: ttl, clock: { clock.read() })
        let fixture = Fixture()
        let search = try await pool.value(for: "api-a") { await fixture.nav() }
        clock.set(ttl - 1)
        let play = try await pool.value(for: "api-a") { await fixture.nav() }
        let other = try await pool.value(for: "api-b") { await fixture.nav() }
        clock.set(ttl)
        let refreshed = try await pool.value(for: "api-a") { await fixture.nav() }
        XCTAssertEqual(search, play)
        XCTAssertNotEqual(search, other)
        XCTAssertNotEqual(refreshed, search)
        let calls = await fixture.calls
        XCTAssertEqual(calls, 3)
    }

    func testConcurrentRangesShareAllCandidatesButNewRequestsResolveAgain() async throws {
        let pool = Pool()
        let fixture = Fixture()
        let key = Key(bvid: "A", cid: 1)
        let first = Task { try await pool.value(for: key) { await fixture.stream() } }
        let second = Task { try await pool.value(for: key) { await fixture.stream() } }
        await waitFor { await pool.waiterCount(for: key) == 2 }
        await fixture.release()
        let one = try await first.value
        let two = try await second.value
        XCTAssertEqual(one, ["primary-1", "backup-1"])
        XCTAssertEqual(one, two)
        let fresh = try await pool.value(for: key) { await fixture.stream() }
        XCTAssertEqual(fresh, ["primary-2", "backup-2"])
    }

    func testCancelPrefetchKeepsPlaybackAndOtherChaptersIndependent() async throws {
        let pool = Pool()
        let fixture = Fixture()
        let key = Key(bvid: "A", cid: 1)
        let prefetch = Task { try await pool.value(for: key) { await fixture.stream() } }
        await waitFor { await fixture.calls == 1 }
        let play = Task { try await pool.value(for: key) { await fixture.stream() } }
        await waitFor { await pool.waiterCount(for: key) == 2 }
        prefetch.cancel()
        await waitFor { await pool.waiterCount(for: key) == 1 }
        let next = Task { try await pool.value(for: Key(bvid: "A", cid: 2)) { await fixture.stream() } }
        let other = Task { try await pool.value(for: Key(bvid: "B", cid: 1)) { await fixture.stream() } }
        await waitFor { await fixture.calls == 3 }
        await fixture.release()
        do {
            _ = try await prefetch.value
            XCTFail("取消的预取不得写入播放缓存")
        } catch is CancellationError {}
        let active = try await play.value
        let nextURLs = try await next.value
        let otherURLs = try await other.value
        XCTAssertEqual(active, ["primary-1", "backup-1"])
        XCTAssertNotEqual(nextURLs, otherURLs)
        XCTAssertNotEqual(active, nextURLs)
        XCTAssertNotEqual(active, otherURLs)
    }

    func testFailedAndAbandonedFlightsDoNotBlockRetry() async throws {
        let fixture = Fixture()
        let pool = BiliResolutionPool<String, [String]>(ttlMs: 600_000)
        do {
            _ = try await pool.value(for: "key") { throw URLError(.timedOut) }
            XCTFail("错误不得变为成功结果")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .timedOut)
        }
        let abandoned = Task { try await pool.value(for: "key") { await fixture.stream() } }
        await waitFor { await fixture.calls == 1 }
        abandoned.cancel()
        await waitFor { await pool.waiterCount(for: "key") == 0 }
        let retry = Task { try await pool.value(for: "key") { await fixture.stream() } }
        await waitFor { await fixture.calls == 2 }
        await fixture.release()
        do {
            _ = try await abandoned.value
            XCTFail("已取消的请求不得返回旧结果")
        } catch is CancellationError {}
        let received = try await retry.value
        let cached = try await pool.value(for: "key") { await fixture.stream() }
        XCTAssertEqual(received, ["primary-2", "backup-2"])
        XCTAssertEqual(cached, received)
    }
}
