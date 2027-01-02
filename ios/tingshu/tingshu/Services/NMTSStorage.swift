import Foundation
import SQLite3
import SwiftData

/// Storage boundaries belong to NMTS even when a signing tool adds shared entitlements.
/// A default SwiftData configuration may choose that shared container automatically.
enum NMTSStorage {
    static let application = "com.tangxl00.nmts"
    static let backupFilename = "nmts-v1.json"

    static func cacheDirectory(_ name: String, base: URL? = nil) -> URL {
        let root = base ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return root.appendingPathComponent(application, isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
    }

    static func libraryURL(applicationSupport: URL) -> URL {
        applicationSupport.appendingPathComponent(application, isDirectory: true)
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("nmts.store")
    }

    static func configuration(schema: Schema, url: URL) -> ModelConfiguration {
        // The explicit URL initializer never discovers an App Group; no CloudKit sync.
        ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
    }

    @MainActor
    static func openLibrary(schema: Schema, applicationSupport: URL? = nil,
                            legacyStoreURL: URL? = nil) throws -> ModelContainer {
        let fm = FileManager.default
        let support = try applicationSupport ?? fm.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)
        let url = libraryURL(applicationSupport: support)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) {
            // Resolve the old automatic location without opening or saving that store.
            // This preserves the currently visible library if a signer enabled App Groups.
            let legacy = legacyStoreURL ?? ModelConfiguration(schema: schema, isStoredInMemoryOnly: false).url
            if legacy.standardizedFileURL != url.standardizedFileURL, fm.fileExists(atPath: legacy.path) {
                try copyDatabaseSnapshot(from: legacy, to: url)
            }
        }
        return try ModelContainer(for: schema, configurations: [configuration(schema: schema, url: url)])
    }

    enum SnapshotError: Error { case cannotOpen, cannotCopy }

    /// SQLite's online backup reads a consistent committed snapshot, including WAL pages,
    /// while another app may be writing. The source is opened read-only and never migrated,
    /// deleted or checkpointed. Only the completed private copy becomes the NMTS database.
    static func copyDatabaseSnapshot(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { return }
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".nmts-migration-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let stagedFile = staging.appendingPathComponent(destination.lastPathComponent)
        try writeSnapshot(from: source, to: stagedFile)
        try fm.moveItem(at: stagedFile, to: destination)
    }

    private static func writeSnapshot(from source: URL, to destination: URL) throws {
        var input: OpaquePointer?
        guard sqlite3_open_v2(source.path, &input, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            if let input { sqlite3_close(input) }
            throw SnapshotError.cannotOpen
        }
        defer { sqlite3_close(input) }
        var output: OpaquePointer?
        guard sqlite3_open_v2(destination.path, &output, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else {
            if let output { sqlite3_close(output) }
            throw SnapshotError.cannotOpen
        }
        defer { sqlite3_close(output) }
        guard let backup = sqlite3_backup_init(output, "main", input, "main") else {
            throw SnapshotError.cannotCopy
        }
        let deadline = Date().addingTimeInterval(2)
        var status: Int32
        repeat {
            status = sqlite3_backup_step(backup, 128)
            if status == SQLITE_BUSY || status == SQLITE_LOCKED { Thread.sleep(forTimeInterval: 0.02) }
        } while (status == SQLITE_OK || status == SQLITE_BUSY || status == SQLITE_LOCKED) && Date() < deadline
        let finished = sqlite3_backup_finish(backup)
        guard status == SQLITE_DONE, finished == SQLITE_OK else { throw SnapshotError.cannotCopy }
    }
}
