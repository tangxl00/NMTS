import XCTest
@testable import tingshu

final class IPADownloadRoutesTests: XCTestCase {
    private let raw = "https://github.com/tangxl00/tingshu/releases/download/v2.7.5/TingYou-unsigned-2.7.5-138.ipa"

    private var urls: [URL] {
        DownloadMirrors.candidates(for: raw).compactMap { URL(string: $0) }
    }

    func testBothPromptsOfferTheSameFourRoutes() throws {
        let ordinary = UpdateInfo(latestVersion: "2.7.5", changelog: "", htmlUrl: "", apkUrl: nil,
                                  ipaUrl: raw, iosVersion: "2.7.5", publishedAt: nil)
        let mandatory = ForcedUpdate(version: "2.7.5", minimum: "2.7.5",
                                     directURL: try XCTUnwrap(URL(string: raw)), remaining: 0)
        XCTAssertEqual(mandatory.ipaCandidates, ordinary.ipaCandidates)
        XCTAssertEqual(urls.compactMap(\.host), ["gh-proxy.com", "ghproxy.net", "github.com", "gh-proxy.org"])
        XCTAssertTrue(IPADownloadRoutes.isRelease(raw))
        XCTAssertFalse(IPADownloadRoutes.isRelease(raw.replacingOccurrences(of: "tangxl00", with: "other")))
        XCTAssertFalse(IPADownloadRoutes.isRelease(raw + "?next=1"))
        XCTAssertFalse(IPADownloadRoutes.isRelease("https://ghproxy.net/" + raw))
    }

    func testProbeRequiresBoundedPartialResponseAndIPASignature() throws {
        let url = try XCTUnwrap(urls.first)
        let request = IPADownloadRoutes.request(url)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=0-16383")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Encoding"), "identity")
        XCTAssertLessThanOrEqual(request.timeoutInterval, 3)
        func valid(_ code: Int, range: String = "bytes 0-16383/4000000",
                   encoding: String = "identity") throws -> Bool {
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Range": range, "Content-Length": "16384", "Content-Encoding": encoding]))
            return IPADownloadRoutes.accepts(response)
        }
        XCTAssertTrue(try valid(206))
        XCTAssertFalse(try valid(200))
        XCTAssertFalse(try valid(403))
        XCTAssertFalse(try valid(206, range: "bytes 1-16384/4000000"))
        XCTAssertFalse(try valid(206, range: "bytes 0-16383/*"))
        XCTAssertFalse(try valid(206, range: "bytes 0-16383/32"))
        XCTAssertFalse(try valid(206, encoding: "gzip"))
        var data = Data(repeating: 0, count: IPADownloadRoutes.sampleSize)
        XCTAssertFalse(IPADownloadRoutes.validSample(data))
        data.replaceSubrange(0..<4, with: [0x50, 0x4b, 0x03, 0x04] as [UInt8])
        XCTAssertTrue(IPADownloadRoutes.validSample(data))
        data.removeLast()
        XCTAssertFalse(IPADownloadRoutes.validSample(data))
    }

    func testAutomaticPrefersFirstValidSampleAndCancelsSlowRoute() async throws {
        let routes = urls
        let fastest = try XCTUnwrap(routes.first { $0.host == "github.com" })
        let slow = try XCTUnwrap(routes.first)
        let selected = await IPADownloadRoutes.ordered(routes, preferred: nil) { url in
            XCTAssertNotEqual(url.host, "gh-proxy.org")
            if url == slow {
                do {
                    try await Task.sleep(for: .seconds(3))
                    XCTFail("已有可用线路时应取消剩余请求")
                } catch { XCTAssertTrue(Task.isCancelled) }
                return false
            }
            return url == fastest
        }
        XCTAssertEqual(selected, [fastest] + routes.filter { $0 != fastest })
    }

    func testManualSelectionBypassesProbeAndAllFailedKeepsFallbackOrder() async throws {
        let routes = urls
        let second = try XCTUnwrap(routes.dropFirst().first)
        let manual = await IPADownloadRoutes.ordered(routes, preferred: second) { _ in
            XCTFail("手选无需测速")
            return false
        }
        XCTAssertEqual(manual, [second] + routes.filter { $0 != second })
        let backup = try XCTUnwrap(routes.last)
        let manualBackup = await IPADownloadRoutes.ordered(routes, preferred: backup) { _ in
            XCTFail("手选备用线路无需测速")
            return false
        }
        XCTAssertEqual(manualBackup.first, backup)
        let fallback = await IPADownloadRoutes.ordered(routes, preferred: nil) { url in
            XCTAssertNotEqual(url, backup)
            return false
        }
        XCTAssertEqual(fallback, routes)
    }

    func testTimeoutCancelsAllPendingRoutesAndKeepsOriginalOrder() async {
        let routes = urls
        let result = await IPADownloadRoutes.ordered(routes, preferred: nil, deadline: .zero) { _ in
            do {
                try await Task.sleep(for: .seconds(5))
                XCTFail("超时后必须取消测速")
            } catch { XCTAssertTrue(Task.isCancelled) }
            return false
        }
        XCTAssertEqual(result, routes)
    }

    @MainActor
    func testBrowserRejectionTriesNextRouteAndStopsAfterOneSuccess() async throws {
        let routes = urls
        var attempted: [URL] = []
        let opened = await IPADownloadRoutes.openFirst(routes) { url in
            attempted.append(url)
            return attempted.count == 2
        }
        XCTAssertEqual(attempted, Array(routes.prefix(2)))
        XCTAssertEqual(opened, routes.dropFirst().first)
        let failed = await IPADownloadRoutes.openFirst(routes) { _ in false }
        XCTAssertNil(failed)
    }
}
