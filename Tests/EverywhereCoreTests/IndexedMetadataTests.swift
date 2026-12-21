import CoreServices
import XCTest
@testable import EverywhereCore

final class IndexedMetadataTests: XCTestCase {
    private var directory: URL!
    private var root: URL!
    private var database: Database!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("everywhere-metadata-\(UUID())")
        root = directory.appendingPathComponent("root")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        database = try Database(path: directory.appendingPathComponent("index.sqlite").path)
    }

    override func tearDownWithError() throws {
        database = nil
        try FileManager.default.removeItem(at: directory)
    }

    private func child(_ name: String) throws -> Entry {
        let parent = try XCTUnwrap(database.child(ofParent: 0, name: root.path))
        return try XCTUnwrap(database.child(ofParent: parent.id, name: name))
    }

    private func assertResults(_ names: [String], for rule: StructuredRule, line: UInt = #line) throws {
        let request = SearchRequest(structured: StructuredSearch(groups: [StructuredGroup(rules: [rule])]))
        for memory in [false, true] {
            let result = try database.search(request, useMemory: memory)
            XCTAssertEqual(result.entries.map(\.name), names, line: line)
        }
    }

    func testBulkAndPOSIXIndexCreationDatesAndFlagsWithoutFollowingLinks() throws {
        let file = root.appendingPathComponent("program")
        let link = root.appendingPathComponent("link")
        let alias = root.appendingPathComponent("alias")
        let package = root.appendingPathComponent("package")
        try Data([1, 2, 3]).write(to: file)
        try Data().write(to: alias)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertEqual(chmod(file.path, 0o601), 0)
        XCTAssertEqual(chflags(file.path, UInt32(UF_HIDDEN)), 0)
        for (item, flag) in [(alias, UInt8(0x80)), (package, UInt8(0x20))] {
            var info = [UInt8](repeating: 0, count: 32)
            info[8] = flag
            XCTAssertEqual(setxattr(item.path, "com.apple.FinderInfo", &info, 32, 0, XATTR_NOFOLLOW), 0)
        }
        var status = stat()
        XCTAssertEqual(lstat(file.path, &status), 0)
        for bulk in [true, false] {
            try database.clear()
            let config = IndexConfig(roots: [root.path], useBulkReader: bulk)
            try database.beginBulkLoad()
            try FilesystemIndexer(db: database, config: config).run()
            try database.endBulkLoad()
            let row = try child("program")
            XCTAssertEqual(row.size, 3)
            XCTAssertEqual(row.metadata.created, Int64(status.st_birthtimespec.tv_sec))
            XCTAssertTrue(row.metadata.isExecutable)
            XCTAssertTrue(row.metadata.isHidden)
            XCTAssertFalse(row.metadata.isSymlink)
            XCTAssertNil(row.metadata.tags)
            XCTAssertNil(row.metadata.lastOpened)
            XCTAssertEqual(try child("link").metadata.flags, IndexedMetadata.symlink)
            XCTAssertEqual(try child("alias").metadata.flags, IndexedMetadata.alias)
            XCTAssertEqual(try child("package").metadata.flags, IndexedMetadata.package)
            XCTAssertNotNil(try database.child(ofParent: 0, name: root.path)?.metadata.created)
            var kind = StructuredRule(attribute: .kind)
            kind.kind = .executable
            try assertResults(["program"], for: kind)
            kind.kind = .aliasOrSymlink
            try assertResults(["alias", "link"], for: kind)
            kind.kind = .package
            try assertResults(["package"], for: kind)

            var otherReader = config
            otherReader.useBulkReader.toggle()
            let reconciler = Reconciler(db: database, config: otherReader, roots: config.roots, skipUnchangedDirs: false)
            try reconciler.run()
            XCTAssertEqual(reconciler.snapshot.rows, 0)
        }
    }

    func testMetadataOnlyChangesRefreshFileAndDirectoryRowsOnce() throws {
        let file = root.appendingPathComponent("file")
        let folder = root.appendingPathComponent("folder")
        try Data().write(to: file)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let config = IndexConfig(roots: [root.path])
        try FilesystemIndexer(db: database, config: config).run()
        let old = try child("file")
        XCTAssertFalse(old.metadata.isExecutable)
        XCTAssertEqual(chmod(file.path, 0o700), 0)
        XCTAssertEqual(chflags(folder.path, UInt32(UF_HIDDEN)), 0)

        for expectedWrites in [1, 0] {
            let fileChange = FileChangeReconciler(db: database, config: config)
            try fileChange.run(paths: [file.path], isCancelled: { false })
            XCTAssertEqual(fileChange.snapshot.rows, expectedWrites)
            let updated = try child("file")
            XCTAssertEqual(updated.id, old.id)
            XCTAssertEqual(updated.modified, old.modified)
            XCTAssertTrue(updated.metadata.isExecutable)
            let folderChange = Reconciler(db: database, config: config, roots: [folder.path], skipUnchangedDirs: false)
            try folderChange.run()
            XCTAssertEqual(folderChange.snapshot.rows, expectedWrites)
            XCTAssertTrue(try child("folder").metadata.isHidden)
        }
        XCTAssertEqual(chmod(file.path, 0o600), 0)
        try Reconciler(db: database, config: config, roots: config.roots, skipUnchangedDirs: false).run()
        XCTAssertFalse(try child("file").metadata.isExecutable)
    }

    func testFinderMetadataRequiresOptInAndTracksTagChanges() throws {
        let file = root.appendingPathComponent("document")
        let link = root.appendingPathComponent("link")
        try Data().write(to: file)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        try (file as NSURL).setResourceValue(["In progress", "Résumé"], forKey: .tagNamesKey)
        let config = IndexConfig(roots: [root.path])
        try FilesystemIndexer(db: database, config: config).run()
        XCTAssertNil(try child("document").metadata.tags)
        let enabled = IndexConfig(roots: config.roots, indexFinderMetadata: true)
        XCTAssertFalse(config.hasSameLogicalConfiguration(as: enabled))
        try Reconciler(db: database, config: enabled, roots: config.roots, skipUnchangedDirs: false).run()
        let metadata = try child("document").metadata
        XCTAssertEqual(Set(try XCTUnwrap(metadata.tags)), ["In progress", "Résumé"])
        let lastUsed = MDItemCreateWithURL(kCFAllocatorDefault, file as CFURL).flatMap {
            MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date
        }
        XCTAssertEqual(metadata.lastOpened, lastUsed.map { Int64($0.timeIntervalSince1970) })
        XCTAssertNil(try child("link").metadata.tags)
        XCTAssertNil(try child("link").metadata.lastOpened)
        try (file as NSURL).setResourceValue([], forKey: .tagNamesKey)
        let tag = StructuredRule(attribute: .tag, operation: .isEqual, value: "In progress")
        try assertResults(["document"], for: tag)
        try FileChangeReconciler(db: database, config: enabled).run(paths: [file.path], isCancelled: { false })
        XCTAssertEqual(try child("document").metadata.tags, [])
        try assertResults([], for: tag)
    }
}
