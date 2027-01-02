import XCTest
import SwiftData
@testable import tingshu

@MainActor
final class NMTSStorageIsolationTests: XCTestCase {
    private var schema: Schema { Schema([FavoriteModel.self, HistoryModel.self, ImportedBookModel.self, ImportedChapterModel.self]) }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NMTS-isolation-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func count(_ container: ModelContainer) throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<FavoriteModel>())
    }

    func testMigrationCopiesCommittedWALAndDeletionCannotReachLegacyOrOtherPrivateLibrary() throws {
        let root = try directory()
        let legacyURL = root.appendingPathComponent("legacy.store")
        let legacy = try ModelContainer(for: schema, configurations: [NMTSStorage.configuration(schema: schema, url: legacyURL)])
        legacy.mainContext.insert(FavoriteModel(src: "ximalaya_fm", albumId: 123, title: "保留的书"))
        legacy.mainContext.insert(HistoryModel(src: "ximalaya_fm", albumId: 123, albumTitle: "保留的书", chapterIdx: 1, chapterTitle: "第一章", positionMs: 1234, durationMs: 9000))
        legacy.mainContext.insert(ImportedBookModel(id: 7, title: "导入的书", kind: "userlink"))
        legacy.mainContext.insert(ImportedChapterModel(bookId: 7, chapterIdx: 1, title: "导入章节", uri: "https://example.com/chapter"))
        try legacy.mainContext.save()

        // The source stays open, so a simple main-file copy would miss pending WAL data.
        let home = root.appendingPathComponent("nmts-home")
        let nmts = try NMTSStorage.openLibrary(schema: schema, applicationSupport: home, legacyStoreURL: legacyURL)
        let other = try NMTSStorage.openLibrary(schema: schema, applicationSupport: root.appendingPathComponent("other-home"), legacyStoreURL: legacyURL)
        XCTAssertEqual(try count(nmts), 1)
        XCTAssertEqual(try nmts.mainContext.fetch(FetchDescriptor<HistoryModel>()).first?.positionMs, 1234)
        XCTAssertEqual(try nmts.mainContext.fetchCount(FetchDescriptor<ImportedBookModel>()), 1)
        XCTAssertEqual(try nmts.mainContext.fetchCount(FetchDescriptor<ImportedChapterModel>()), 1)
        for book in try nmts.mainContext.fetch(FetchDescriptor<FavoriteModel>()) { nmts.mainContext.delete(book) }
        try nmts.mainContext.save()
        XCTAssertEqual(try count(nmts), 0)
        XCTAssertEqual(try count(legacy), 1)
        XCTAssertEqual(try count(other), 1)

        let reopened = try NMTSStorage.openLibrary(schema: schema, applicationSupport: home, legacyStoreURL: legacyURL)
        XCTAssertEqual(try count(reopened), 0, "重启不能再次迁入用户已经删除的旧书")
        let config = NMTSStorage.configuration(schema: schema, url: NMTSStorage.libraryURL(applicationSupport: home))
        XCTAssertNil(config.groupAppContainerIdentifier)
        XCTAssertNil(config.cloudKitContainerIdentifier)
    }

    func testCorruptLegacySnapshotDoesNotDeleteSourceOrInstallEmptyLibrary() throws {
        let root = try directory()
        let source = root.appendingPathComponent("legacy.store")
        let original = Data("not a database: preserve this file".utf8)
        try original.write(to: source)
        let destination = root.appendingPathComponent("nmts.store")
        XCTAssertThrowsError(try NMTSStorage.copyDatabaseSnapshot(from: source, to: destination))
        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["legacy.store"])
    }

    func testExistingNMTSDatabaseIsNeverReplacedWhenUnreadable() throws {
        let root = try directory()
        let target = NMTSStorage.libraryURL(applicationSupport: root)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data("preserve damaged NMTS database".utf8)
        try original.write(to: target)
        XCTAssertThrowsError(try NMTSStorage.openLibrary(schema: schema, applicationSupport: root, legacyStoreURL: root.appendingPathComponent("absent.store")))
        XCTAssertEqual(try Data(contentsOf: target), original)
    }

    func testClearCacheOnlyRemovesNamespacedNMTSFiles() throws {
        let root = try directory()
        let fm = FileManager.default
        for name in ["DiscoverCache", "ChapterAudioPrefetch", "YtysxsCache"] {
            let old = root.appendingPathComponent(name)
            let own = NMTSStorage.cacheDirectory(name, base: root)
            for folder in [old, own] {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data([1, 2, 3]).write(to: folder.appendingPathComponent("cache.bin"))
            }
        }
        CacheCleaner.clearDirectories(base: root)
        for name in ["DiscoverCache", "ChapterAudioPrefetch", "YtysxsCache"] {
            XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent(name).appendingPathComponent("cache.bin").path))
            XCTAssertFalse(fm.fileExists(atPath: NMTSStorage.cacheDirectory(name, base: root).appendingPathComponent("cache.bin").path))
        }
    }

    func testBackupOriginRoundTripAndLegacyRequiresExplicitImport() throws {
        let archive = LibraryArchive(version: 1, favorites: [], histories: [], books: [])
        let own = try JSONDecoder().decode(LibraryArchive.self, from: JSONEncoder().encode(archive))
        XCTAssertEqual(own.application, "com.tangxl00.nmts")
        XCTAssertEqual(NMTSStorage.backupFilename, "nmts-v1.json")
        XCTAssertNoThrow(try own.validateOrigin())
        let legacy = try JSONDecoder().decode(LibraryArchive.self, from: Data(#"{"version":1,"favorites":[],"histories":[],"books":[]}"#.utf8))
        XCTAssertThrowsError(try legacy.validateOrigin())
        XCTAssertNoThrow(try legacy.validateOrigin(allowLegacy: true))
        var foreign = archive
        foreign.application = "com.example.other-listener"
        XCTAssertThrowsError(try foreign.validateOrigin())
        XCTAssertThrowsError(try foreign.validateOrigin(allowLegacy: true))
    }
}
