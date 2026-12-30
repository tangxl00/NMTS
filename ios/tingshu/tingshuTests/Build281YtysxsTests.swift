import Foundation
import XCTest
@testable import tingshu

/// 可控的 HTML/JSON 元数据传输桩；不访问公网，也不请求音频。由 GitHub Actions 执行。
final class Build281YtysxsTests: XCTestCase {
    private static let detailURL = "https://www.ytysxs.com/50.html"

    func testColdDirectorySharesAllFivePlaylistsWithConcurrentCallers() async throws {
        let detailGate = Ytysxs281Gate()
        let playlistGate = Ytysxs281Gate()
        let fixture = Ytysxs281Fixture(plans: [
            Self.detailURL: [.init(body: Self.html([1, 2, 3, 4, 5]), gate: detailGate)],
            Self.playlistURL(1): [.init(body: Self.json("part1", count: 100), gate: playlistGate)],
            Self.playlistURL(2): [.init(body: Self.json("part2", count: 100), gate: playlistGate)],
            Self.playlistURL(3): [.init(body: Self.json("part3", count: 100), gate: playlistGate)],
            Self.playlistURL(4): [.init(body: Self.json("part4", count: 100), gate: playlistGate)],
            Self.playlistURL(5): [.init(body: Self.json("part5", count: 23), gate: playlistGate)],
        ])
        let context = makeAdapter(fixture)
        defer { try? FileManager.default.removeItem(at: context.directory) }
        let first = Task { try await context.adapter.chapters(albumId: 50) }
        await waitForRequest(Self.detailURL, fixture: fixture)
        let second = Task { try await context.adapter.chapters(albumId: 50) }
        let detail = Task { try await context.adapter.detail(albumId: 50) }
        await detailGate.release()
        await waitForRequest(Self.playlistURL(1), fixture: fixture)
        // 保持首批分片在途，让同时进入的目录与详情预取都经过共享请求分支。
        try await Task.sleep(nanoseconds: 30_000_000)
        await playlistGate.release()
        let firstTracks = try await first.value
        let secondTracks = try await second.value
        _ = try await detail.value
        XCTAssertEqual(firstTracks.count, 423)
        XCTAssertEqual(firstTracks.first?.title, "part1-1")
        XCTAssertEqual(firstTracks.last?.title, "part5-23")
        XCTAssertEqual(secondTracks.map(\.title), firstTracks.map(\.title))
        let snapshot = await fixture.snapshot()
        XCTAssertEqual(snapshot.counts[Self.detailURL], 1)
        for id in 1...5 {
            XCTAssertEqual(snapshot.counts[Self.playlistURL(id)], 1, "每个分片只请求一次")
        }
        XCTAssertLessThanOrEqual(snapshot.peakPlaylists, 3)
    }

    func testConnectionFailureCanRetryImmediatelyWithoutFiveMinuteErrorCache() async throws {
        let fixture = Ytysxs281Fixture(plans: [
            Self.detailURL: [.init(body: Self.html([1]))],
            Self.playlistURL(1): [
                .init(error: URLError(.networkConnectionLost)),
                .init(body: Self.json("recovered")),
            ],
        ])
        let context = makeAdapter(fixture)
        defer { try? FileManager.default.removeItem(at: context.directory) }
        do {
            _ = try await context.adapter.chapters(albumId: 50)
            XCTFail("连接中断应如实报错")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .networkConnectionLost)
        }
        let recovered = try await context.adapter.chapters(albumId: 50)
        XCTAssertEqual(recovered.map(\.title), ["recovered-1"])
        let snapshot = await fixture.snapshot()
        XCTAssertEqual(snapshot.counts[Self.playlistURL(1)], 2)
    }

    func testForegroundJoinsBackgroundPrefetchAndCanRetryItsConnectionFailure() async throws {
        let prefetchGate = Ytysxs281Gate()
        let fixture = Ytysxs281Fixture(plans: [
            Self.detailURL: [.init(body: Self.html([1]))],
            Self.playlistURL(1): [
                .init(error: URLError(.networkConnectionLost), gate: prefetchGate),
                .init(body: Self.json("recovered")),
            ],
        ])
        let context = makeAdapter(fixture)
        defer { try? FileManager.default.removeItem(at: context.directory) }
        _ = try await context.adapter.detail(albumId: 50)
        await waitForRequest(Self.playlistURL(1), fixture: fixture)
        let foreground = Task { try await context.adapter.chapters(albumId: 50) }
        try await Task.sleep(nanoseconds: 30_000_000)
        let inFlight = await fixture.snapshot()
        XCTAssertEqual(inFlight.counts[Self.playlistURL(1)], 1, "前台须复用后台预取")
        await prefetchGate.release()
        do {
            _ = try await foreground.value
            XCTFail("前后台共享的连接失败应透出")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .networkConnectionLost)
        }
        let recovered = try await context.adapter.chapters(albumId: 50)
        XCTAssertEqual(recovered.map(\.title), ["recovered-1"])
        let snapshot = await fixture.snapshot()
        XCTAssertEqual(snapshot.counts[Self.playlistURL(1)], 2)
    }

    func testInvalidPlaylistNeverBecomesACompleteDirectoryAndRefreshRetriesIt() async throws {
        let fixture = Ytysxs281Fixture(plans: [
            Self.detailURL: [.init(body: Self.html([1, 2]))],
            Self.playlistURL(1): [.init(body: Self.json("part1"))],
            Self.playlistURL(2): [
                .init(body: "<!doctype html><title>temporarily unavailable</title>"),
                .init(body: Self.json("part2")),
            ],
        ])
        let context = makeAdapter(fixture)
        defer { try? FileManager.default.removeItem(at: context.directory) }
        for _ in 0..<2 {
            do {
                _ = try await context.adapter.chapters(albumId: 50)
                XCTFail("任一分片无效必须失败，不能显示缺章的成功目录")
            } catch {
                XCTAssertTrue(error is YtysxsAdapter.YtysxsUnavailableError)
            }
        }
        XCTAssertNil(context.cache.load(bookId: 50, ttl: 3600))
        let beforeRefresh = await fixture.snapshot()
        XCTAssertEqual(beforeRefresh.counts[Self.playlistURL(2)], 1, "明确无数据可短缓存")
        let complete = try await context.adapter.chapters(albumId: 50, forceRefresh: true)
        XCTAssertEqual(complete.map(\.title), ["part1-1", "part2-1"])
        XCTAssertEqual(context.cache.load(bookId: 50, ttl: 3600)?.count, 2)
    }

    func testRepeatedForcedRefreshSharesNewDetailAndReplacesOldPlaylistURL() async throws {
        let refreshGate = Ytysxs281Gate()
        let fixture = Ytysxs281Fixture(plans: [
            Self.detailURL: [
                .init(body: Self.html([1])),
                .init(body: Self.html([2]), gate: refreshGate),
            ],
            Self.playlistURL(1): [.init(body: Self.json("old"))],
            Self.playlistURL(2): [.init(body: Self.json("new"))],
        ])
        let context = makeAdapter(fixture)
        defer { try? FileManager.default.removeItem(at: context.directory) }
        _ = try await context.adapter.chapters(albumId: 50)
        let first = Task { try await context.adapter.chapters(albumId: 50, forceRefresh: true) }
        await waitForRequest(Self.detailURL, count: 2, fixture: fixture)
        let second = Task { try await context.adapter.chapters(albumId: 50, forceRefresh: true) }
        try await Task.sleep(nanoseconds: 30_000_000)
        await refreshGate.release()
        let firstTracks = try await first.value
        let secondTracks = try await second.value
        XCTAssertEqual(firstTracks.map(\.title), ["new-1"])
        XCTAssertEqual(secondTracks.map(\.title), ["new-1"])
        let snapshot = await fixture.snapshot()
        XCTAssertEqual(snapshot.counts[Self.detailURL], 2, "重复刷新共用同一份新详情")
        XCTAssertEqual(snapshot.counts[Self.playlistURL(1)], 1)
        XCTAssertEqual(snapshot.counts[Self.playlistURL(2)], 1)
        XCTAssertEqual(context.cache.loadDetail(bookId: 50, ttl: 3600)?.playlists.first?.pid, 2)
    }

    func testInvalidationPreventsAnOldPlaylistResponseFromOverwritingRefreshedTracks() async throws {
        let oldGate = Ytysxs281Gate()
        let fixture = Ytysxs281Fixture(plans: [
            Self.detailURL: [.init(body: Self.html([1])), .init(body: Self.html([2]))],
            Self.playlistURL(1): [.init(body: Self.json("old"), gate: oldGate)],
            Self.playlistURL(2): [.init(body: Self.json("new"))],
        ])
        let context = makeAdapter(fixture)
        defer { try? FileManager.default.removeItem(at: context.directory) }
        let old = Task { try await context.adapter.chapters(albumId: 50) }
        await waitForRequest(Self.playlistURL(1), fixture: fixture)
        let fresh = try await context.adapter.chapters(albumId: 50, forceRefresh: true)
        await oldGate.release()
        do {
            _ = try await old.value
            XCTFail("刷新前的目录任务必须失效")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        let cached = try await context.adapter.chapters(albumId: 50)
        XCTAssertEqual(fresh.map(\.title), ["new-1"])
        XCTAssertEqual(cached.map(\.title), ["new-1"])
        XCTAssertEqual(context.cache.load(bookId: 50, ttl: 3600)?.map(\.title), ["new-1"])
    }

    func testInvalidationPreventsAnOldDetailResponseFromRestoringItsPlaylistReferences() async throws {
        let oldGate = Ytysxs281Gate()
        let fixture = Ytysxs281Fixture(plans: [
            Self.detailURL: [
                .init(body: Self.html([1]), gate: oldGate),
                .init(body: Self.html([2])),
            ],
            Self.playlistURL(1): [.init(body: Self.json("old"))],
            Self.playlistURL(2): [.init(body: Self.json("new"))],
        ])
        let context = makeAdapter(fixture)
        defer { try? FileManager.default.removeItem(at: context.directory) }
        let old = Task { try await context.adapter.detail(albumId: 50) }
        await waitForRequest(Self.detailURL, fixture: fixture)
        await context.adapter.invalidate(bookId: 50)
        let fresh = try await context.adapter.chapters(albumId: 50)
        await oldGate.release()
        do {
            _ = try await old.value
            XCTFail("刷新前的详情任务必须失效")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(fresh.map(\.title), ["new-1"])
        XCTAssertEqual(context.cache.loadDetail(bookId: 50, ttl: 3600)?.playlists.first?.pid, 2)
        let snapshot = await fixture.snapshot()
        XCTAssertNil(snapshot.counts[Self.playlistURL(1)])
    }

    private func makeAdapter(_ fixture: Ytysxs281Fixture) ->
        (adapter: YtysxsAdapter, cache: YtysxsDiskCache, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Ytysxs281-\(UUID().uuidString)", isDirectory: true)
        let cache = YtysxsDiskCache(directory: directory)
        let client = APIClient(session: URLSession(configuration: .ephemeral))
        let adapter = YtysxsAdapter(apiClient: client, diskCache: cache,
                                    htmlLoader: { try await fixture.load($0) })
        return (adapter, cache, directory)
    }

    private func waitForRequest(_ url: String, count: Int = 1, fixture: Ytysxs281Fixture,
                                file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<100 {
            let snapshot = await fixture.snapshot()
            if snapshot.counts[url, default: 0] >= count { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("未进入预期的元数据请求：\(url)", file: file, line: line)
    }

    private static func playlistURL(_ id: Int) -> String {
        "https://www.ytysxs.com/?audioigniter_playlist_id=\(id)"
    }

    private static func html(_ ids: [Int]) -> String {
        "<meta property=\"og:title\" content=\"Fixture\">" + ids.map {
            "<div data-tracks-url=\"\(playlistURL($0))\"></div>"
        }.joined()
    }

    private static func json(_ prefix: String, count: Int = 1) -> String {
        "[" + (1...count).map {
            #"{"title":"\#(prefix)-\#($0)","audio":"https://mp3.ytysxs.top/fixture/\#($0).mp3"}"#
        }.joined(separator: ",") + "]"
    }
}

private actor Ytysxs281Gate {
    private var released = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var timeoutTask: Task<Void, Never>?

    func wait() async {
        guard !released else { return }
        // 即使用例提前抛错，也要释放桩请求，不能让未完成 Task 阻塞 CI。
        if timeoutTask == nil {
            timeoutTask = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch { return }
                await self?.release()
            }
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        released = true
        timeoutTask?.cancel()
        timeoutTask = nil
        let continuations = waiting
        waiting.removeAll()
        for continuation in continuations { continuation.resume() }
    }
}

private actor Ytysxs281Fixture {
    struct Reply: Sendable {
        let body: String
        let error: URLError?
        let gate: Ytysxs281Gate?

        init(body: String = "", error: URLError? = nil, gate: Ytysxs281Gate? = nil) {
            self.body = body
            self.error = error
            self.gate = gate
        }
    }

    private let plans: [String: [Reply]]
    private var counts: [String: Int] = [:]
    private var activePlaylists = 0
    private var peakPlaylists = 0

    init(plans: [String: [Reply]]) { self.plans = plans }

    func load(_ url: String) async throws -> String {
        let index = counts[url, default: 0]
        counts[url] = index + 1
        guard let replies = plans[url], !replies.isEmpty else { throw URLError(.unsupportedURL) }
        let reply = replies[min(index, replies.count - 1)]
        let isPlaylist = url.contains("audioigniter_playlist_id=")
        if isPlaylist {
            activePlaylists += 1
            peakPlaylists = max(peakPlaylists, activePlaylists)
        }
        defer { if isPlaylist { activePlaylists -= 1 } }
        // 特意不响应取消：模拟取消后仍返回的旧响应，校验生产代码的代次守卫。
        if let gate = reply.gate { await gate.wait() }
        if let error = reply.error { throw error }
        return reply.body
    }

    func snapshot() -> (counts: [String: Int], peakPlaylists: Int) {
        (counts, peakPlaylists)
    }
}
