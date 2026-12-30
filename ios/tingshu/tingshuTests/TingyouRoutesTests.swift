import XCTest
@testable import tingshu

final class TingyouRoutesTests: XCTestCase {
    func testGatewayBudgetCoversRankThenDirectory() throws {
        let request = try TingyouWebAdapter.nativeRequest(path: "chapters/77", queries: [:])
        XCTAssertGreaterThanOrEqual(request.timeoutInterval, 12)
        XCTAssertGreaterThanOrEqual(APIClient.tingyouProbeTimeout, .seconds(Int64(request.timeoutInterval * 2)))
    }

    override func tearDown() {
        RetryStubURLProtocol.reset()
        super.tearDown()
    }

    func testCloudAfterTimeoutKeepsChapterIdentity() async throws {
        RetryStubURLProtocol.reset()
        var calls = 0
        RetryStubURLProtocol.callCounter = { calls += 1 }
        RetryStubURLProtocol.errorOnce = URLError(.timedOut)
        RetryStubURLProtocol.handler = { request in
            XCTAssertTrue(request.url?.path.hasSuffix("/v2/chapters/77") == true)
            XCTAssertNotNil(request.value(forHTTPHeaderField: "X-API-Key"))
            return (200, Data(#"{"id":77,"chapters":[{"id":98294,"index":1,"title":"001","duration":42}]}"#.utf8))
        }
        let api = APIClient(session: RetryStubURLProtocol.makeSession())
        for _ in 0..<2 {
            let result: ChaptersResponse = try await api.get("chapters/77")
            XCTAssertEqual(result.chapters.first?.id, 98294)
            XCTAssertEqual(result.chapters.first?.index, 1)
        }
        XCTAssertEqual(calls, 3)
    }

    func testInvalidChapterResponsesNeverCountAsSuccess() async throws {
        RetryStubURLProtocol.reset()
        RetryStubURLProtocol.handler = { request in
            if request.url?.path.contains("/v2/") == true {
                return (200, Data(#"{"id":78,"chapters":[{"id":5,"index":1}]}"#.utf8))
            }
            XCTAssertNil(request.value(forHTTPHeaderField: "X-API-Key"))
            return (200, Data(#"{"id":77,"chapters":[]}"#.utf8))
        }
        let api = APIClient(session: RetryStubURLProtocol.makeSession())
        do {
            let _: ChaptersResponse = try await api.get("chapters/77")
            XCTFail("empty or mismatched album accepted")
        } catch is TingyouNetworkFailure {
            XCTAssertTrue(true)
        }
    }
}
