import Foundation
import XCTest
@testable import tingshu

final class IPAReleaseAssetTests: XCTestCase {
    private let file = "TingYou-unsigned-2.7.5-138.ipa"
    private let base = "https://github.com/tangxl00/tingshu/releases"
    private let api = "https://api.github.com/repos/tangxl00/tingshu/releases/tags/v2.7.5"
    private let record = "https://raw.githubusercontent.com/tangxl00/tingshu/refs/heads/ipa-checksums/v2.7.5.json"
    private let checksum = String(repeating: "0a", count: 32)
    private var url: URL { URL(string: "\(base)/download/v2.7.5/\(file)")! }
    private var expected: IPAReleaseAsset { .init(size: 3_784_560, sha256: checksum) }
    private var asset: [String: Any] {
        ["name": file, "size": expected.size, "digest": "sha256:" + checksum.uppercased(),
         "browser_download_url": url.absoluteString, "state": "uploaded"]
    }
    private var release: [String: Any] {
        ["tag_name": "v2.7.5", "draft": false, "prerelease": false,
         "html_url": "\(base)/tag/v2.7.5", "assets": [asset],
         "published_at": "2026-12-26T03:09:51Z", "server_time": "2026-12-29T03:09:51.000Z",
         "update_policy": ["ios": ["minimum_version": "2.7.5", "enforce_at": "2026-12-29T03:09:51Z"]]]
    }

    private func response(_ source: String, code: Int = 200) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: source)!, statusCode: code, httpVersion: "HTTP/1.1",
                        headerFields: ["X-Cache": "MISS"])!
    }

    func testLookupIsPinnedToTheTagAndSkipsTheNetworkForKnownMetadata() async throws {
        let request = try XCTUnwrap(IPAReleaseAsset.tagRequest(for: url))
        XCTAssertEqual(request.url?.absoluteString, api)
        XCTAssertLessThanOrEqual(request.timeoutInterval, 3)
        XCTAssertNil(request.value(forHTTPHeaderField: "X-Private-Device-Id"))
        let cached = await IPAReleaseAsset.resolve(direct: url, known: expected) { _ in
            XCTFail("已有可信摘要时不能请求网络")
            throw URLError(.cancelled)
        }
        XCTAssertEqual(cached, expected)
        for raw in [url.absoluteString + "?other=1", "https://ghproxy.net/" + url.absoluteString,
                    url.absoluteString.replacingOccurrences(of: "tangxl00", with: "other")] {
            let direct = try XCTUnwrap(URL(string: raw))
            XCTAssertNil(IPAReleaseAsset.tagRequest(for: direct))
            let ignored = await IPAReleaseAsset.resolve(direct: direct, known: expected)
            XCTAssertNil(ignored)
        }
    }

    func testOnlyDirectResponsesAndOneMatchingUploadedAssetAreTrusted() throws {
        let data = try JSONSerialization.data(withJSONObject: release)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for source in [api, AppUpdate.policyURL, AppUpdate.githubLatest, record] {
            XCTAssertEqual(IPAReleaseAsset.parse(json, direct: url, source: source, response: response(source)), expected)
        }
        for source in [AppUpdate.apiURLs[1], api + "?a=1", api + "0", record + "?mirror=1",
                       record.replacingOccurrences(of: "v2.7.5", with: "v2.7.6"),
                       record.replacingOccurrences(of: "ipa-checksums", with: "main")] {
            XCTAssertNil(IPAReleaseAsset.parse(json, direct: url, source: source, response: response(source)))
        }
        XCTAssertNil(IPAReleaseAsset.parse(json, direct: url, source: api, response: response(AppUpdate.githubLatest)))
        XCTAssertNil(IPAReleaseAsset.parse(json, direct: url, source: api, response: response(api, code: 302)))

        let invalidReleases: [[String: Any]] = [
            ["tag_name": "v2.7.6"], ["html_url": "\(base)/tag/v2.7.6"],
            ["draft": true], ["prerelease": true], ["draft": 0], ["assets": [asset, asset]],
        ]
        let invalidAssets: [[String: Any]] = [
            ["name": "other.ipa"], ["state": "starter"], ["browser_download_url": url.absoluteString + "?q=1"],
            ["size": true], ["size": 0], ["size": -1], ["size": "3784560"], ["digest": NSNull()],
            ["digest": "sha256:" + checksum + "\n"], ["digest": "sha256:" + String(repeating: "z", count: 64)],
            ["digest": "sha512:" + checksum], ["digest": "sha256:abcd"],
        ]
        for change in invalidReleases {
            let changed = release.merging(change) { _, new in new }
            XCTAssertNil(IPAReleaseAsset.parse(changed, direct: url, source: api, response: response(api)))
        }
        for change in invalidAssets {
            var changed = release
            changed["assets"] = [asset.merging(change) { _, new in new }]
            XCTAssertNil(IPAReleaseAsset.parse(changed, direct: url, source: api, response: response(api)))
        }
    }

    func testEachTrustedSourceCanRecoverIndependentlyWithoutDeviceInformation() async throws {
        let data = try JSONSerialization.data(withJSONObject: release)
        let sources = [api, record, AppUpdate.policyURL]
        for available in sources {
            let result = await IPAReleaseAsset.resolve(direct: url, known: nil) { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertTrue(sources.contains(url.absoluteString))
                XCTAssertNil(request.value(forHTTPHeaderField: "X-Private-Device-Id"))
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertLessThanOrEqual(request.timeoutInterval, 8)
                if url.absoluteString != available {
                    if url.host == "api.github.com" {
                        return (data, HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!)
                    }
                    throw URLError(.timedOut)
                }
                return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            XCTAssertEqual(result, expected, available)
        }
    }

    func testWrongVersionRedirectAndLegacyServiceCannotSupplyMissingDigest() async throws {
        let other = try JSONSerialization.data(withJSONObject: release.merging(["tag_name": "v2.7.6"]) { _, new in new })
        var legacy = release
        legacy["assets"] = [asset.filter { $0.key != "digest" }]
        let missing = try JSONSerialization.data(withJSONObject: legacy)
        let valid = try JSONSerialization.data(withJSONObject: release)
        let redirected = response(AppUpdate.apiURLs[1])
        let result = await IPAReleaseAsset.resolve(direct: url, known: nil) { request in
            let url = try XCTUnwrap(request.url)
            if url.host == "api.github.com" { return (valid, redirected) }
            let data = url.absoluteString == AppUpdate.policyURL ? missing : other
            return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        XCTAssertNil(result)
    }

    func testReleaseDigestDoesNotAffectEnforcementOrTheGracePeriod() {
        let source = AppUpdate.policyURL
        func decision(_ json: [String: Any]) -> ForcedUpdate? {
            ForcedUpdate.evaluate(json, response: response(source), source: source, current: "2.7.4")
        }
        XCTAssertEqual(decision(release)?.required?.ipaAsset, expected)
        var json = release
        var missing = asset
        missing.removeValue(forKey: "digest")
        json["assets"] = [missing]
        XCTAssertNotNil(decision(json)?.required)
        XCTAssertNil(decision(json)?.ipaAsset)
        json["server_time"] = "2026-12-29T03:09:50.000Z"
        XCTAssertEqual(decision(json)?.remaining, 1)
        XCTAssertNil(decision(json)?.required)
    }

    func testSameVersionPrefersTrustedMetadataWithoutOverridingANewerVersion() {
        func info(_ version: String, _ metadata: IPAReleaseAsset?) -> UpdateInfo {
            UpdateInfo(latestVersion: version, changelog: "", htmlUrl: "", apkUrl: nil, ipaUrl: url.absoluteString,
                       iosVersion: version, publishedAt: nil, ipaAsset: metadata)
        }
        let trusted = info("2.7.5", expected)
        XCTAssertTrue(trusted.preferred(over: info("2.7.5", nil)))
        XCTAssertFalse(info("2.7.5", nil).preferred(over: trusted))
        XCTAssertFalse(trusted.preferred(over: info("2.7.6", nil)))
        XCTAssertTrue(info("2.7.6", nil).preferred(over: trusted))
    }
}
