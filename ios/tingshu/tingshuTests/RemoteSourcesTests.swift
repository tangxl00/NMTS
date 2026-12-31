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

        // v2.8.3 单源 baseline：追加合成 gateway 行验证动态源解析与校验。
        guard var obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var rows = obj["sources"] as? [[String: Any]] else {
            return XCTFail("sources-v1.json 结构异常")
        }
        let gw: [String: Any] = [
            "id": "gw_test", "name": "测试书单", "driver": "gateway_v1", "enabled": true,
            "searchOrder": 9, "discoverOrder": 9, "provider": "xm_rss",
            "categories": ["novel": "小说"],
            "books": [[
                "title": "测试专辑", "teller": "测试主播", "id": 1, "count": 3,
                "cover": "https://fdfs.xmcdn.com/1.jpg", "category": "novel", "reverse": false,
            ]],
        ]
        rows.append(gw)
        obj["sources"] = rows
        let dynamicData = try JSONSerialization.data(withJSONObject: obj)
        let dynamicConfig = try RemoteSources.decode(dynamicData)
        XCTAssertEqual(dynamicConfig.row("gw_test")?.books?.first?.source, "gw_test")
        XCTAssertNil(dynamicConfig.row("gw_test")?.books?.first?.feed)

        // 非法驱动 / 非法封面域 / 非法 schema 必须拒绝。
        if var badRows = obj["sources"] as? [[String: Any]] {
            var badGW = badRows[1]
            badGW["driver"] = "script"
            badRows[1] = badGW
            var badObj = obj
            badObj["sources"] = badRows
            let badData = try JSONSerialization.data(withJSONObject: badObj)
            XCTAssertThrowsError(try RemoteSources.decode(badData))
        }
        if var badRows = obj["sources"] as? [[String: Any]],
           var badGW = badRows[1] as? [String: Any],
           var books = badGW["books"] as? [[String: Any]],
           var book = books.first {
            book["cover"] = "https://fake.example/1.jpg"
            books[0] = book
            badGW["books"] = books
            badRows[1] = badGW
            var badObj = obj
            badObj["sources"] = badRows
            let badData = try JSONSerialization.data(withJSONObject: badObj)
            XCTAssertThrowsError(try RemoteSources.decode(badData))
        }
        var schemaObj = obj
        schemaObj["schema"] = 2
        let schemaData = try JSONSerialization.data(withJSONObject: schemaObj)
        XCTAssertThrowsError(try RemoteSources.decode(schemaData))
    }

    func testUnifiedTracks() throws {
        let text = #"{"tracks":[{"chapterId":91,"title":"第一章","url":"https://jt.ximalaya.com/1"}]}"#
        let tracks = try RemoteSources.tracks(Data(text.utf8), provider: "xm_rss")
        XCTAssertEqual(tracks.first?.chapter.chapterId, 91)
        XCTAssertThrowsError(try RemoteSources.tracks(Data(text.utf8), provider: "lizhi_rss"))
    }
}
