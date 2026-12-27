import XCTest
import CryptoKit
@testable import tingshu

final class IPADownloadManagerTests: XCTestCase {
    private let direct = URL(string: "https://github.com/tangxl00/tingshu/releases/download/v2.7.5/TingYou-unsigned-2.7.5-138.ipa")!
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let split = IPAFileTransfer.chunkSize
    private var routes: [URL] {
        DownloadMirrors.candidates(for: direct.absoluteString).compactMap { URL(string: $0) }
    }
    private var file: Data {
        Data([0x50, 0x4b, 0x03, 0x04]) + Data(repeating: 42, count: split + 30)
    }
    private func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    private enum Answer: Sendable {
        case response(Int, String?, Data)
        case timeout
        case wait
    }

    /// 返回与 URLSession.download 相同的独立临时文件，避免测试依赖公网或改动全局 URLProtocol。
    private actor Stub {
        private var answers: [Answer]
        private(set) var requests: [URLRequest] = []
        init(_ answers: [Answer]) { self.answers = answers }

        func load(_ request: URLRequest) async throws -> (URL, URLResponse) {
            requests.append(request)
            guard !answers.isEmpty else { throw URLError(.resourceUnavailable) }
            switch answers.removeFirst() {
            case .timeout: throw URLError(.timedOut)
            case .wait:
                try await Task.sleep(for: .seconds(5))
                throw URLError(.timedOut)
            case .response(let code, let range, let bytes):
                var headers = ["Content-Length": String(bytes.count)]
                headers["Content-Range"] = range
                guard let url = request.url,
                      let http = HTTPURLResponse(url: url, statusCode: code,
                                                 httpVersion: "HTTP/1.1", headerFields: headers)
                else { throw URLError(.badServerResponse) }
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try bytes.write(to: temp)
                return (temp, http)
            }
        }
    }

    private var head: Answer {
        .response(206, "bytes 0-\(split - 1)/\(file.count)", Data(file.prefix(split)))
    }
    private var tail: Answer {
        .response(206, "bytes \(split)-\(file.count - 1)/\(file.count)", Data(file.dropFirst(split)))
    }

    @MainActor
    private func manager(_ stub: Stub) -> IPADownloadManager {
        IPADownloadManager(directory: directory, fetch: { request in try await stub.load(request) })
    }

    @MainActor
    func testNextMirrorContinuesAtSavedByteAndVerifiedFileCanBeReused() async throws {
        let stub = Stub([head, .timeout, tail])
        let download = manager(stub)
        await download.download(routes: routes, direct: direct, expectedSize: file.count, sha256: hash(file))
        guard case .ready(let url) = download.phase else { return XCTFail("换线续传失败") }
        XCTAssertEqual(download.progress, 1)
        XCTAssertEqual(try Data(contentsOf: url), file)
        XCTAssertEqual(url.lastPathComponent, direct.lastPathComponent)
        let requests = await stub.requests
        XCTAssertEqual(requests.compactMap(\.url), [routes[0], routes[0], routes[1]])
        XCTAssertEqual(requests.compactMap { $0.value(forHTTPHeaderField: "Range") },
                       ["bytes=0-\(split - 1)", "bytes=\(split)-\(file.count - 1)", "bytes=\(split)-\(file.count - 1)"])
        let again = manager(stub)
        await again.download(routes: [direct], direct: direct, expectedSize: file.count, sha256: hash(file))
        XCTAssertEqual(again.phase, .ready(url))
        let count = await stub.requests.count
        XCTAssertEqual(count, 3)
    }

    @MainActor
    func testCancellationKeepsPartialAndNewManagerResumesWithoutRedownloading() async throws {
        let stub = Stub([head, .wait])
        let download = manager(stub)
        let operation = Task {
            await download.download(routes: [direct], direct: direct, expectedSize: file.count, sha256: hash(file))
        }
        for _ in 0..<300 {
            if await stub.requests.count == 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        operation.cancel()
        await operation.value
        XCTAssertEqual(download.phase, .idle)
        let other = Stub([tail])
        let resumed = manager(other)
        await resumed.download(routes: [direct], direct: direct, expectedSize: file.count, sha256: hash(file))
        guard case .ready(let url) = resumed.phase else { return XCTFail("重启后应从原断点继续") }
        let requests = await other.requests
        XCTAssertEqual(requests.first?.value(forHTTPHeaderField: "Range"), "bytes=\(split)-\(file.count - 1)")
        XCTAssertEqual(try Data(contentsOf: url), file)
    }

    @MainActor
    func testWrongRangeAnd416FallBackToWholeResponseWithoutAppending() async throws {
        let stub = Stub([head, .response(206, "bytes 0-33/\(file.count)", Data(file.suffix(34))),
                         .response(416, nil, Data()), .response(200, nil, file)])
        let download = manager(stub)
        await download.download(routes: Array(routes.prefix(2)), direct: direct, expectedSize: file.count,
                                sha256: "sha256:" + hash(file))
        guard case .ready(let url) = download.phase else { return XCTFail("应使用独立完整响应") }
        let requests = await stub.requests
        XCTAssertEqual(requests.count, 4)
        XCTAssertNil(requests.last?.value(forHTTPHeaderField: "Range"))
        XCTAssertEqual(try Data(contentsOf: url), file)
    }

    @MainActor
    func testIgnoringRangeDoesNotMixFullFileWithExistingPrefix() async throws {
        let stub = Stub([head, .response(200, nil, file)])
        let download = manager(stub)
        await download.download(routes: [direct], direct: direct, expectedSize: file.count, sha256: hash(file))
        guard case .ready(let url) = download.phase else { return XCTFail("200 整包应单独校验") }
        XCTAssertEqual(try Data(contentsOf: url), file)
    }

    @MainActor
    func testRejectsWrongHashAndNonZipEvenIfSizeMatches() async throws {
        var changed = file
        changed[100] = 11
        let html = Data(repeating: 65, count: file.count)
        for (body, digest) in [(changed, hash(file)), (html, hash(html))] {
            let download = manager(Stub([.response(200, nil, body)]))
            await download.download(routes: [direct], direct: direct, expectedSize: body.count, sha256: digest)
            guard case .failed(let message) = download.phase else { return XCTFail("不能分享未通过校验的包") }
            XCTAssertTrue(message.contains("校验"))
        }
    }

    @MainActor
    func testWrongHashResetsBadSegmentsAndFallsBackToCleanMirror() async throws {
        var changed = Data(file.prefix(split))
        changed[100] = 11
        let stub = Stub([.response(206, "bytes 0-\(split - 1)/\(file.count)", changed), tail, head, tail])
        let download = manager(stub)
        await download.download(routes: routes, direct: direct, expectedSize: file.count, sha256: hash(file))
        guard case .ready(let url) = download.phase else { return XCTFail("应切换到下一条线路重新校验") }
        let requests = await stub.requests
        XCTAssertEqual(requests.compactMap(\.url), [routes[0], routes[0], routes[1], routes[1]])
        XCTAssertEqual(try Data(contentsOf: url), file)
    }

    func testSlowLineNeedsSustainedLowThroughput() {
        XCTAssertFalse(IPATransferLimit.tooSlow(bytes: 10, elapsed: 1))
        XCTAssertTrue(IPATransferLimit.tooSlow(bytes: 1024, elapsed: 8))
        XCTAssertFalse(IPATransferLimit.tooSlow(bytes: 400_000, elapsed: 8))
    }
}
