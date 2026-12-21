import Combine
import XCTest
@testable import EverywhereCore

final class TrashedFileIndexTests: XCTestCase {
    @MainActor
    func testTrashRefreshesResultsAndPreservesReplacementsWithLiveUpdatesOff() async throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = directory.appendingPathComponent("files")
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        let suite = "EverywhereTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(directory.appendingPathComponent("db/index.sqlite").path, forKey: "IndexDatabasePath")
        let settings = IndexSettings(defaults: defaults)
        settings.roots = [root.path]
        settings.liveUpdates = false
        settings.indexingEnabled = false
        let db = try Database(path: settings.indexPath)
        let service = IndexService(settings: settings, database: db)

        let replaced = root.appendingPathComponent("replaced.txt")
        let untouched = root.appendingPathComponent("untouched.txt")
        let moved = [root.appendingPathComponent("first.txt"), root.appendingPathComponent("second.txt"), replaced]
        for file in moved + [untouched] {
            try Data([1]).write(to: file)
        }
        try FilesystemIndexer(db: db, config: service.makeConfig().preparingFilesystemPaths()).run()
        let request = SearchRequest(text: ".txt")
        XCTAssertEqual(try db.search(request, useMemory: true).total, 4)
        for file in moved {
            try manager.moveItem(at: file, to: directory.appendingPathComponent(file.lastPathComponent))
        }
        try Data([2, 3]).write(to: replaced)

        let refreshed = expectation(description: "Trash operation publishes an index revision")
        let subscription = service.$indexRevision.dropFirst()
            .filter { _ in service.hasLoadedIndexCount }
            .prefix(1).sink { _ in refreshed.fulfill() }
        service.noteFilesTrashed(at: moved.map(\.path))
        await fulfillment(of: [refreshed], timeout: 10)
        subscription.cancel()

        XCTAssertNil(service.lastError)
        XCTAssertEqual(service.indexedRows, try db.count())
        for useMemory in [true, false] {
            let entries = try db.search(request, useMemory: useMemory).entries
            XCTAssertEqual(Set(entries.map(\.path)), [untouched.path, replaced.path])
            XCTAssertEqual(entries.first { $0.path == replaced.path }?.size, 2)
        }
    }
}
