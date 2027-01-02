import XCTest
@testable import tingshu

final class NMTSCloudContractTests: XCTestCase {
    func testInstalledBundleContainsTheConfiguredHTTPSService() throws {
        let configured = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "NMTSCloudBaseURL") as? String)
        XCTAssertNotNil(NMTSCloud.parseBaseURL(configured))
        XCTAssertNotNil(NMTSCloud.baseURL, "CI 传入的地址必须真正进入 App Info.plist")
        XCTAssertFalse(configured.contains("$("))
    }

    func testAccessCodeValidationRejectsUnauthorizedAndMalformedSuccess() async throws {
        RetryStubURLProtocol.reset()
        let session = RetryStubURLProtocol.makeSession()
        defer { session.invalidateAndCancel(); RetryStubURLProtocol.reset() }
        let base = URL(string: "https://nmts.example/nmts")!
        let fixture = String(repeating: "a", count: 32)
        RetryStubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/nmts/audio/v1/access")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + fixture)
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            return (401, Data())
        }
        do {
            try await XimalayaAdapter.validateAccessCode(fixture, baseURL: base, session: session)
            XCTFail("无效授权必须拒绝")
        } catch let error as NMTSCloud.ServiceError {
            XCTAssertEqual(error.status, 401)
        }
        RetryStubURLProtocol.handler = { request in
            if request.url?.lastPathComponent == "access" { return (200, Data(#"{"access":"personal"}"#.utf8)) }
            return (200, Data("<html>login</html>".utf8))
        }
        do {
            try await XimalayaAdapter.validateAccessCode(fixture, baseURL: base, session: session)
            XCTFail("登录页不能被视为授权成功")
        } catch is DecodingError {}
        RetryStubURLProtocol.handler = { request in
            if request.url?.lastPathComponent == "access" { return (200, Data(#"{"access":"personal"}"#.utf8)) }
            return (200, Data(#"{"items":[],"hasMore":false}"#.utf8))
        }
        try await XimalayaAdapter.validateAccessCode(fixture, baseURL: base, session: session)
    }

    func testConfirmedEmptyCategoriesAreHiddenWithoutLosingRecoverableDefinitions() {
        XCTAssertEqual(XimalayaCatalog.discoveryCategories.map(\.id), [3, 12, 6, 9, 15])
        let visible = XimalayaCatalog.groups.flatMap(\.categories)
        XCTAssertEqual(Set(visible.map(\.id)), Set([3, 2, 12, 4, 6, 9, 8, 13, 5, 15]))
        XCTAssertTrue(XimalayaCatalog.groups.allSatisfy { !$0.categories.isEmpty })
        XCTAssertTrue(visible.allSatisfy { $0.subs.count == 8 })
        XCTAssertEqual(XimalayaCatalog.allGroups.flatMap(\.categories).count, 28)
        XCTAssertEqual(XimalayaCatalog.find(48)?.name, "段子")
    }

    func testBrowseSeparatesNumericCategoryAndSubcategory() throws {
        XCTAssertEqual(try XimalayaAdapter.browseQuery(categoryId: "3|文学", page: 2),
                       ["category": "3", "subcategory": "文学", "page": "2"])
        XCTAssertEqual(try XimalayaAdapter.browseQuery(categoryId: "3", page: 1),
                       ["category": "3", "page": "1"])
        XCTAssertThrowsError(try XimalayaAdapter.browseQuery(categoryId: "novel", page: 1))
        XCTAssertThrowsError(try XimalayaAdapter.browseQuery(categoryId: "0", page: 1))
    }

    func testPlaybackCarriesAlbumAndChapterIdentity() throws {
        XCTAssertEqual(try XimalayaAdapter.playbackQuery(albumId: 23, chapterId: 91),
                       ["albumId": "23", "chapterId": "91"])
        XCTAssertThrowsError(try XimalayaAdapter.playbackQuery(albumId: 0, chapterId: 91))
        XCTAssertThrowsError(try XimalayaAdapter.playbackQuery(albumId: 23, chapterId: 0))
    }

    func testLegacyCatalogOnlyFallsBackToXimalaya() throws {
        let legacy = Data(#"{"schema":1,"revision":1,"sources":[{"id":"bili","name":"旧音源","driver":"native","enabled":true,"searchOrder":0,"discoverOrder":0}]}"#.utf8)
        let catalog = try RemoteSources.decode(legacy)
        XCTAssertEqual(catalog.ordered(discover: true), [SourceRegistry.XIMALAYA_FM])
        XCTAssertEqual(catalog.ordered(discover: false), [SourceRegistry.XIMALAYA_FM])
        XCTAssertThrowsError(try RemoteSources.check(SourceRegistry.WUYU_QINGTING))
        XCTAssertThrowsError(try RemoteSources.check("gw_unlisted"))
    }

    func testAccessCodeFormatRejectsHeaderInjection() {
        XCTAssertTrue(NMTSAccessCodeStore.isValid(String(repeating: "a", count: 24)))
        XCTAssertFalse(NMTSAccessCodeStore.isValid("short"))
        XCTAssertFalse(NMTSAccessCodeStore.isValid(String(repeating: "a", count: 24) + "\r\n"))
        XCTAssertFalse(NMTSAccessCodeStore.isValid("Bearer " + String(repeating: "a", count: 24)))
    }

    func testAuthorizationInputReportsMalformedPasteInsteadOfSilentlyIgnoringIt() throws {
        let fixture = String(repeating: "a", count: 32)
        XCTAssertEqual(try NMTSAccessCodeStore.validatedInput(" \n" + fixture + "\n "), fixture)
        for raw in ["", " \n", "short", "手机授权码：" + fixture, "“" + fixture + "”", fixture + " more"] {
            XCTAssertThrowsError(try NMTSAccessCodeStore.validatedInput(raw)) { error in
                XCTAssertTrue(error is NMTSAccessCodeStore.InputError)
                XCTAssertFalse(error.localizedDescription.contains(fixture))
            }
        }
        XCTAssertTrue(NMTSAccessCodeStore.InputError.malformed.localizedDescription.contains("授权码格式不完整"))
    }

    func testMalformedAuthorizationNeverReachesTheNetwork() async throws {
        RetryStubURLProtocol.reset()
        let session = RetryStubURLProtocol.makeSession()
        defer { session.invalidateAndCancel(); RetryStubURLProtocol.reset() }
        RetryStubURLProtocol.handler = { _ in
            XCTFail("格式无效的授权码不能发送到云端")
            return (200, Data(#"{"items":[],"hasMore":false}"#.utf8))
        }
        do {
            try await XimalayaAdapter.validateAccessCode("short",
                baseURL: URL(string: "https://nmts.example/nmts")!, session: session)
            XCTFail("格式无效的授权码必须被拒绝")
        } catch let error as NMTSCloud.ServiceError {
            XCTAssertEqual(error.status, 401)
        }
    }

    func testAuthorizationDiagnosticsSeparateNetworkAndKeychainFailures() {
        XCTAssertTrue(NMTSCloud.networkFailureMessage(URLError(.notConnectedToInternet)).contains("联网"))
        XCTAssertTrue(NMTSCloud.networkFailureMessage(URLError(.timedOut)).contains("超时"))
        XCTAssertTrue(NMTSAccessCodeStore.KeychainError(status: -34018).localizedDescription.contains("钥匙串"))
    }
}
