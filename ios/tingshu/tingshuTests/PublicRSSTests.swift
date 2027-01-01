import XCTest
@testable import tingshu

final class PublicRSSTests: XCTestCase {
    func testBundledCatalogAndOldIdentifiers() async throws {
        let rss = PublicRSS()
        let url = try XCTUnwrap(Bundle.main.url(forResource: "rss_catalog", withExtension: "json"))
        let catalog = try JSONDecoder().decode([PublicRSS.Book].self, from: Data(contentsOf: url))
        for (src, name, count) in [("xm_rss", "喜马拉雅", 971), ("lizhi_rss", "荔枝", 29)] {
            XCTAssertEqual(SourceRegistry.displayName(src: src), name)
            XCTAssertFalse(SourceRegistry.gatedSources.contains(src))
            XCTAssertTrue(SourceRegistry.isKnown(src: src))
            let all = catalog.filter { $0.source == src && !(src == "xm_rss" && $0.id == 39391561) }
            XCTAssertEqual(all.count, count)
            let first = try XCTUnwrap(all.first)
            XCTAssertFalse(first.title.isEmpty)
            XCTAssertFalse(first.teller.isEmpty)
            XCTAssertEqual(first.feed?.host, src == "xm_rss" ? "www.ximalaya.com" : "rss.lizhi.fm")
            // 随包元数据仍可用于识别历史书架，但 NMTS 不重新启用旧网络音源。
            do {
                _ = try await rss.browse(src)
                XCTFail("旧 RSS 源必须保持停用")
            } catch let error as URLError {
                XCTAssertEqual(error.code, .unsupportedURL)
            }
        }
        // 清评书苑按集数倒着上传，原始订阅中第一条才是 001。
        let pingshu = try XCTUnwrap(catalog.first { $0.source == "lizhi_rss" && $0.id == 1710118 })
        XCTAssertFalse(pingshu.reverse)
        let literature = try XCTUnwrap(catalog.first { $0.source == "lizhi_rss" && $0.id == 1819271 })
        XCTAssertEqual(literature.category, "novel")
        for old in ["ximalaya", "tingyou_ximalaya"] {
            XCTAssertFalse(SourceRegistry.isKnown(src: old))
            XCTAssertTrue(DiscoverCatalog.categories(for: old).isEmpty)
            XCTAssertFalse(SourceRegistry.gatedSources.contains(old))
            XCTAssertFalse(SourceRegistry.discoverSources.contains(old))
            XCTAssertFalse(SourceEnabledStore.searchSources.contains(old))
        }
    }

    func testRetiredSourcesCannotPlayAsRSS() async throws {
        let router = SourceRouter(apiClient: APIClient())
        for old in ["ximalaya", "tingyou_ximalaya"] {
            do {
                _ = try await router.playUrl(src: old, albumId: 83145214, chapterIdx: 0)
                XCTFail("旧书不应匹配公开订阅")
            } catch let error as URLError {
                XCTAssertEqual(error.code, .unsupportedURL)
            }
        }
    }

    func testParseReverseAndValidateEnclosures() throws {
        let xml = """
        <rss xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel>
        <item><title>后</title><guid>2</guid><itunes:duration>1:02:03</itunes:duration><enclosure url="https://jt.ximalaya.com/2"/></item>
        <item><title>重复</title><guid>1</guid><enclosure url="https://jt.ximalaya.com/1"/></item>
        <item><title><![CDATA[前 & 一]]></title><guid>1</guid><itunes:duration>91:09</itunes:duration><enclosure url="https://jt.ximalaya.com/1?a=1&amp;b=2"/></item>
        </channel></rss>
        """
        let rows = try RSSParser.parse(Data(xml.utf8), source: "xm_rss", reverse: true)
        XCTAssertEqual(rows.map { $0.chapter.title }, ["前 & 一", "后"])
        XCTAssertEqual(rows.map { $0.chapter.index }, [0, 1])
        XCTAssertEqual(rows.map { $0.chapter.durationSec }, [5469, 3723])
        XCTAssertEqual(rows.first?.url, "https://jt.ximalaya.com/1?a=1&b=2")
        for bad in ["http://jt.ximalaya.com", "https://jt.ximalaya.com.invalid",
                    "https://cdn.lizhi.fm", "https://user@jt.ximalaya.com"] {
            let text = xml.replacingOccurrences(of: "https://jt.ximalaya.com", with: bad)
            XCTAssertThrowsError(try RSSParser.parse(Data(text.utf8), source: "xm_rss", reverse: false))
        }
        let lizhi = xml.replacingOccurrences(of: "jt.ximalaya.com", with: "cdn.lizhi.fm")
            .replacingOccurrences(of: "1:02:03", with: "125")
        let other = try RSSParser.parse(Data(lizhi.utf8), source: "lizhi_rss", reverse: false)
        XCTAssertEqual(other.first?.chapter.durationSec, 125)
        XCTAssertThrowsError(try RSSParser.parse(Data(("<!DOCTYPE rss>" + xml).utf8), source: "xm_rss", reverse: false))
    }
}
