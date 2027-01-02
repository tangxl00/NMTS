import XCTest
@testable import tingshu

/// All responses are URLProtocol fixtures. These tests never request media or real content.
final class NMTSAuthorizationScopeTests: XCTestCase {
    private let base = URL(string: "https://nmts.example/nmts")!
    private let token = String(repeating: "a", count: 32)

    override func setUp() {
        super.setUp()
        RetryStubURLProtocol.reset()
    }

    override func tearDown() {
        RetryStubURLProtocol.reset()
        super.tearDown()
    }

    func testPersonalAccessIsCheckedBeforeCatalogWithoutAnyPlaybackProbe() async throws {
        let session = RetryStubURLProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        var routes: [String] = []
        RetryStubURLProtocol.handler = { request in
            let route = request.url?.lastPathComponent ?? ""
            routes.append(route)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + self.token)
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            if route == "access" { return (200, Data(#"{"access":"personal"}"#.utf8)) }
            XCTAssertEqual(route, "browse")
            return (200, Data(#"{"items":[],"hasMore":false}"#.utf8))
        }
        try await XimalayaAdapter.validateAccessCode(token, baseURL: base, session: session)
        XCTAssertEqual(routes, ["access", "browse"])
    }

    func testDirectoryOnlyCredentialIsRejectedWithoutBrowsingOrPlaying() async throws {
        let session = RetryStubURLProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        var routes: [String] = []
        RetryStubURLProtocol.handler = { request in
            routes.append(request.url?.lastPathComponent ?? "")
            return (403, Data(#"{"code":"ACCESS_SCOPE_DENIED","error":"untrusted upstream detail"}"#.utf8))
        }
        do {
            try await XimalayaAdapter.validateAccessCode(token, baseURL: base, session: session)
            XCTFail("目录专用码不能保存成个人授权码")
        } catch let error as NMTSCloud.ServiceError {
            XCTAssertEqual(error.code, .accessScopeDenied)
            XCTAssertTrue(error.localizedDescription.contains("仅用于目录检查"))
            XCTAssertFalse(error.localizedDescription.contains("untrusted"))
        }
        XCTAssertEqual(routes, ["access"])
    }

    func testOldOrMalformedAccessEndpointRequiresCloudUpdateAndDoesNotFallBack() async throws {
        let session = RetryStubURLProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        let cases: [(Int, String)] = [(404, "{}"), (405, "{}"), (501, "{}"),
            (200, #"{"items":[]}"#), (200, #"{"access":"metadata"}"#), (200, "<html>login</html>")]
        for (status, response) in cases {
            var count = 0
            RetryStubURLProtocol.handler = { request in
                count += 1
                XCTAssertEqual(request.url?.lastPathComponent, "access")
                return (status, Data(response.utf8))
            }
            do {
                try await XimalayaAdapter.validateAccessCode(token, baseURL: base, session: session)
                XCTFail("旧云端缺少个人授权校验时必须明确停止")
            } catch let error as NMTSCloud.ServiceError {
                XCTAssertEqual(error.code, .accessCheckUnsupported)
                XCTAssertTrue(error.localizedDescription.contains("云端需更新授权验证接口"))
            }
            XCTAssertEqual(count, 1)
        }
    }

    func testMissingOrdinaryPlaybackURLKeepsItsTypedServiceFailure() async throws {
        let session = RetryStubURLProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        RetryStubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.lastPathComponent, "play")
            return (502, Data(#"{"code":"PLAYBACK_URL_UNAVAILABLE","error":"secret upstream message"}"#.utf8))
        }
        do {
            _ = try await XimalayaAdapter.playUrl(albumId: 42, chapterId: 73, baseURL: base, token: token, session: session)
            XCTFail("没有普通播放地址时必须停止")
        } catch let error as NMTSCloud.ServiceError {
            XCTAssertEqual(error.status, 502)
            XCTAssertEqual(error.code, .playbackURLUnavailable)
            XCTAssertTrue(error.localizedDescription.contains("未获取到可用播放地址"))
            XCTAssertFalse(error.localizedDescription.contains("secret"))
            XCTAssertFalse(error.localizedDescription.contains("没有此内容的访问权限"))
        }
    }

    func testUnknownForbiddenResponseDoesNotInventPurchaseOrPersonalCodeFailure() async throws {
        let session = RetryStubURLProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        RetryStubURLProtocol.handler = { _ in
            (403, Data(#"{"code":"SERVER_PRIVATE_DETAIL","error":"cookie=do-not-render"}"#.utf8))
        }
        do {
            _ = try await XimalayaAdapter.playUrl(albumId: 42, chapterId: 73, baseURL: base, token: token, session: session)
            XCTFail("403必须保持错误，不能提供替代取流")
        } catch let error as NMTSCloud.ServiceError {
            XCTAssertNil(error.code)
            XCTAssertTrue(error.localizedDescription.contains("暂时无法确认原因"))
            for forbidden in ["cookie", "SERVER_PRIVATE_DETAIL", "未购买", "账号没有", "授权码无权"] {
                XCTAssertFalse(error.localizedDescription.contains(forbidden))
            }
        }
    }

    func testOnlyKnownCodesWithMatchingHTTPStatusReceiveSpecificMessages() async throws {
        let session = RetryStubURLProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        let cases: [(Int, String, NMTSCloud.FailureCode?)] = [
            (401, "ACCESS_REQUIRED", .accessRequired),
            (403, "UPSTREAM_ACCESS_DENIED", .upstreamAccessDenied),
            (503, "UPSTREAM_UNAVAILABLE", .upstreamUnavailable),
            (403, "ACCESS_REQUIRED", nil),
            (403, "accessCheckUnsupported", nil),
        ]
        for (status, raw, code) in cases {
            RetryStubURLProtocol.handler = { _ in
                (status, Data("{\"code\":\"\(raw)\",\"error\":\"private-text\"}".utf8))
            }
            do {
                _ = try await NMTSCloud.request("audio/v1/play", baseURL: base, token: token, session: session)
                XCTFail("错误响应不能变成播放成功")
            } catch let error as NMTSCloud.ServiceError {
                XCTAssertEqual(error.code, code)
                XCTAssertFalse(error.localizedDescription.contains("private-text"))
            }
        }
    }

    func testPlaybackManagerPreservesServiceDiagnosisWithoutInventingEntitlements() {
        let failures: [NMTSCloud.ServiceError] = [
            .init(status: 401, code: .accessRequired),
            .init(status: 403, code: .accessScopeDenied),
            .init(status: 403, code: .upstreamAccessDenied),
            .init(status: 502, code: .playbackURLUnavailable),
            .init(status: 403),
        ]
        for failure in failures {
            let message = PlaybackManager.describePlaybackError(failure, source: SourceRegistry.XIMALAYA_FM)
            XCTAssertEqual(message, failure.localizedDescription)
            XCTAssertFalse(message.contains("当前账号没有此内容的访问权限"))
            XCTAssertFalse(message.contains("AVFoundation"))
        }
    }

    func testPlaybackUsesReturnedHTTPSURLWithoutRequestingMedia() async throws {
        let session = RetryStubURLProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        let playbackURL = "https://audio.xmcdn.com/book/chapter.m4a?expires=123&sign=fixture"
        var calls = 0
        RetryStubURLProtocol.handler = { request in
            calls += 1
            XCTAssertEqual(request.url?.path, "/nmts/audio/v1/play")
            XCTAssertEqual(request.url?.query, "albumId=42&chapterId=73")
            return (200, Data("{\"url\":\"\(playbackURL)\"}".utf8))
        }
        let resolved = try await XimalayaAdapter.playUrl(albumId: 42, chapterId: 73,
            baseURL: base, token: token, session: session)
        XCTAssertEqual(resolved, playbackURL)
        XCTAssertEqual(calls, 1)
    }

    func testPlaybackRejectsUnsafeSuccessfulResponseInsteadOfTryingAnotherRoute() async throws {
        let session = RetryStubURLProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        for response in ["", "http://audio.xmcdn.com/chapter.m4a",
                         "https://user:secret@audio.xmcdn.com/chapter.m4a"] {
            var calls = 0
            RetryStubURLProtocol.handler = { request in
                calls += 1
                XCTAssertEqual(request.url?.lastPathComponent, "play")
                return (200, Data("{\"url\":\"\(response)\"}".utf8))
            }
            do {
                _ = try await XimalayaAdapter.playUrl(albumId: 42, chapterId: 73,
                    baseURL: base, token: token, session: session)
                XCTFail("无效播放地址不能转交播放器")
            } catch let error as NMTSCloud.ServiceError {
                XCTAssertEqual(error.code, .playbackURLUnavailable)
            }
            XCTAssertEqual(calls, 1)
        }
    }
}
