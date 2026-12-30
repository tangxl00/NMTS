import Foundation
import XCTest
@testable import tingshu

final class ChapterLoopbackTests: XCTestCase {
    private func request(_ url: URL, method: String = "GET", range: String? = nil) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.httpMethod = method
        request.setValue(range, forHTTPHeaderField: "Range")
        let (body, response) = try await URLSession.shared.data(for: request)
        return (body, try XCTUnwrap(response as? HTTPURLResponse))
    }

    func testPlaylistAndInitHead() async throws {
        let server = try ChapterLoopback()
        defer { server.stop() }
        let url = try await server.start { Data($0.utf8) }
        XCTAssertEqual(url.host, "127.0.0.1")
        let (body, response) = try await request(url)
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(response.mimeType, "application/vnd.apple.mpegurl")
        XCTAssertEqual(body, Data("index.m3u8".utf8))

        let (empty, head) = try await request(url.deletingLastPathComponent().appendingPathComponent("init.mp4"), method: "HEAD")
        XCTAssertEqual(head.statusCode, 200)
        XCTAssertEqual(head.mimeType, "audio/mp4")
        XCTAssertEqual(head.value(forHTTPHeaderField: "Content-Length"), "8")
        XCTAssertTrue(empty.isEmpty)
    }

    func testSegmentRangesAndRetries() async throws {
        let server = try ChapterLoopback()
        defer { server.stop() }
        let url = try await server.start { _ in Data("012345".utf8) }
        let segment = url.deletingLastPathComponent().appendingPathComponent("12.m4s")
        let (body, partial) = try await request(segment, range: "bytes=1-3")
        XCTAssertEqual(partial.statusCode, 206)
        XCTAssertEqual(partial.value(forHTTPHeaderField: "Content-Range"), "bytes 1-3/6")
        XCTAssertEqual(body, Data("123".utf8))
        let (_, invalid) = try await request(segment, range: "bytes=6-")
        XCTAssertEqual(invalid.statusCode, 416)
        XCTAssertEqual(invalid.value(forHTTPHeaderField: "Content-Range"), "bytes */6")
        let (tail, retry) = try await request(segment, range: "bytes=-2")
        XCTAssertEqual(retry.statusCode, 206)
        XCTAssertEqual(tail, Data("45".utf8))
    }

    func testRejectsUnknownPathsAndMethodsBeforeServing() async throws {
        let server = try ChapterLoopback()
        defer { server.stop() }
        let url = try await server.start { _ in
            XCTFail("Rejected requests must not trigger media loading")
            return Data()
        }
        let directory = url.deletingLastPathComponent()
        for path in [directory.appendingPathComponent("-1.m4s"),
                     directory.appendingPathComponent("other.mp4"),
                     directory.deletingLastPathComponent().appendingPathComponent("index.m3u8")] {
            let (_, response) = try await request(path)
            XCTAssertEqual(response.statusCode, 404)
        }
        let (_, post) = try await request(url, method: "POST")
        XCTAssertEqual(post.statusCode, 405)
    }
}
