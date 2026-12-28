import XCTest
@testable import tingshu

final class RemoteSourcesTests: XCTestCase {
    func testCatalog() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("tingyou-update-proxy/sources-v1.json"))
        let config = try RemoteSources.decode(data)
        XCTAssertEqual(config.ordered(discover: true), SourceRegistry.discoverSources)
        XCTAssertEqual(config.ordered(discover: false), SourceEnabledStore.searchSources)
        let text = String(decoding: data, as: UTF8.self)
        let dynamic = text.replacingOccurrences(of: "\"id\": \"xm_rss\"", with: "\"id\": \"gw_test\"")
        let book = try RemoteSources.decode(Data(dynamic.utf8)).row("gw_test")?.books?.first
        XCTAssertEqual(book?.source, "gw_test")
        XCTAssertNil(book?.feed)
        for (key, replacement) in [("fdfs.xmcdn.com","fake.example"), ("gateway_v1","script"), ("\"schema\": 1","\"schema\": 2")] {
            XCTAssertThrowsError(try RemoteSources.decode(Data(text.replacingOccurrences(of: key, with: replacement).utf8)))
        }
    }

    func testUnifiedTracks() throws {
        let text = #"{"tracks":[{"chapterId":91,"title":"第一章","url":"https://jt.ximalaya.com/1"}]}"#
        let tracks = try RemoteSources.tracks(Data(text.utf8), provider: "xm_rss")
        XCTAssertEqual(tracks.first?.chapter.chapterId, 91)
        XCTAssertThrowsError(try RemoteSources.tracks(Data(text.utf8), provider: "lizhi_rss"))
    }
}
