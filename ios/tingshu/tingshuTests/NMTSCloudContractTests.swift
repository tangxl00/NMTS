import XCTest
@testable import tingshu

final class NMTSCloudContractTests: XCTestCase {
    func testConfirmedEmptyCategoriesAreHiddenWithoutLosingRecoverableDefinitions() {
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
}
