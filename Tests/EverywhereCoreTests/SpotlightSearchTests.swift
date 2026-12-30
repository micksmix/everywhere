import Combine
import XCTest
@testable import Everywhere
@testable import EverywhereCore

final class SpotlightSearchTests: XCTestCase {
    private final class Lookup: SpotlightSearching {
        var calls: [(SpotlightSearch, [String])] = []
        var onStart: (() -> Void)?
        var deliver: (@Sendable ([String]) -> Void)?
        var cancellations = 0

        func start(_ search: SpotlightSearch, roots: [String], completion: @escaping @Sendable ([String]) -> Void) {
            calls.append((search, roots))
            deliver = completion
            onStart?()
        }

        func cancel() { cancellations += 1 }
    }

    func testOnlyPlainFilenameTermsBecomeSpotlightPredicates() throws {
        let search = try XCTUnwrap(SpotlightSearch(SearchRequest(text: #""annual report" 2026"#)))
        XCTAssertEqual(search.expression, #"kMDItemFSName == "*annual report*"c && kMDItemFSName == "*2026*"c"#)
        XCTAssertEqual(SpotlightSearch(SearchRequest(text: "Résumé", matchCase: true))?.expression,
                       #"kMDItemFSName == "*Résumé*""#)
        for text in ["", "a xy", "report | other", "report !pdf", "report*.pdf", "report?", "ext:pdf report",
                     "/docs/report", "report\\", "report\u{0}name", "\"report\nname\"", String(repeating: "a", count: 256)] {
            XCTAssertNil(SpotlightSearch(SearchRequest(text: text)), text)
        }
        for request in [SearchRequest(text: "report", kind: .folders), SearchRequest(text: "report", useRegex: true),
                        SearchRequest(text: "report", matchPath: true), SearchRequest(text: "report", wholeWord: true),
                        SearchRequest(text: "report", structured: StructuredSearch()),
                        SearchRequest(text: "report", scope: SearchScope(name: "Docs", folders: ["/Docs"]))] {
            XCTAssertNil(SpotlightSearch(request))
        }
    }

    func testVerifiedPathsRespectRootsExclusionsAliasesAndCancellation() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: directory) }
        let root = directory.appendingPathComponent("root")
        let alias = directory.appendingPathComponent("alias")
        let paths = ["report.txt", "Report.PDF", ".report", "wrong.txt", "report.tmp", "skip-report",
                     "excluded/report", "excluded-other/report", "offline/report", "index/report", "other/report"]
        for path in paths {
            let file = root.appendingPathComponent(path)
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: file)
        }
        try manager.createSymbolicLink(at: alias, withDestinationURL: root)
        let sibling = directory.appendingPathComponent("root-other")
        try manager.createDirectory(at: sibling, withIntermediateDirectories: true)
        try Data([2]).write(to: sibling.appendingPathComponent("report"))
        try manager.createSymbolicLink(at: root.appendingPathComponent("escape"), withDestinationURL: sibling)
        var config = IndexConfig(roots: [alias.path], exclusions: ["skip-"], namePatterns: ["*.tmp"])
        config.defaultSkipPathPrefixes = []
        config.explicitSkipPathPrefixes = [alias.path + "/excluded", root.path + "/index"]
        config.locationAccess = [IndexLocationAccess(path: alias.path + "/offline", device: nil, isAvailable: false)]
        config = config.preparingFilesystemPaths()
        let canonical = Walk.canonicalPath(root.path)
        let raw = paths.map { canonical + "/" + $0 } +
            [alias.path + "/report.txt", alias.path + "/escape/report", alias.path + "/missing-report",
             canonical + "-other/report", canonical + "/../root-other/report"]
        let search = try XCTUnwrap(SpotlightSearch(SearchRequest(text: "report", includeHidden: false)))
        let token = SearchCancellation()
        let verified = search.verifiedPaths(raw, config: config, cancellation: token)
        XCTAssertEqual(verified.sorted(), ["report.txt", "Report.PDF", "excluded-other/report", "other/report"]
            .map { alias.path + "/" + $0 }.sorted())
        let capped = Array(repeating: canonical + "/nonexistent", count: SpotlightSearch.limit) + raw
        XCTAssertTrue(search.verifiedPaths(capped, config: config, cancellation: token).isEmpty)
        token.cancel()
        XCTAssertTrue(search.verifiedPaths(raw, config: config, cancellation: token).isEmpty)
    }

    func testSpotlightCannotDeleteEntriesOrTriggerFallbackScans() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: directory) }
        let root = directory.appendingPathComponent("root")
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try Database(path: directory.appendingPathComponent("database/index.sqlite").path)
        let config = IndexConfig(roots: [root.path])
        let tree = TestTree(db: db, rootPath: root.path)
        try tree.add(path: root.path + "/missing.txt")
        try tree.add(path: root.path + "/replaced/item.txt")
        let nested = root.appendingPathComponent("newfolder/unindexed.txt")
        try manager.createDirectory(at: nested.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: nested)
        try Data([2]).write(to: root.appendingPathComponent("replaced"))
        let snapshot = try db.search(SearchRequest(), useMemory: true)
        let reconciler = FileChangeReconciler(db: db, config: config)
        try reconciler.run(paths: [root.path + "/missing.txt", root.path + "/replaced", nested.path,
                                   nested.deletingLastPathComponent().path], source: .spotlight, isCancelled: { false })
        XCTAssertEqual(reconciler.snapshot.scannedDirectories, 0)
        let after = try db.search(SearchRequest(), useMemory: true)
        XCTAssertEqual(after.snapshotVersion, snapshot.snapshotVersion)
        XCTAssertEqual(after.entries, snapshot.entries)
    }

    @MainActor
    func testOptInDebouncesAndRefreshesOnlyTheCurrentSearchWithLiveUpdatesOff() async throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: directory) }
        let root = directory.appendingPathComponent("files")
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let original = root.appendingPathComponent("report-a.txt")
        let new = root.appendingPathComponent("report-b.txt")
        let late = root.appendingPathComponent("late.txt")
        try Data([1]).write(to: original)
        let suite = "EverywhereSpotlightTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(directory.appendingPathComponent("db/index.sqlite").path, forKey: "IndexDatabasePath")
        let settings = IndexSettings(defaults: defaults)
        settings.roots = [root.path]
        settings.liveUpdates = false
        settings.startupDelay = 0
        XCTAssertFalse(settings.spotlightRefresh)
        let db = try Database(path: settings.indexPath)
        let service = IndexService(settings: settings, database: db)
        defer { service.setIndexingEnabled(false) }
        let lookup = Lookup()
        service.spotlightQuery = lookup
        let ready = expectation(description: "Initial scan completed")
        let phase = service.$phase.dropFirst().filter { $0 == .idle }.prefix(1).sink { _ in ready.fulfill() }
        service.startIfNeeded()
        await fulfillment(of: [ready], timeout: 15)
        phase.cancel()
        XCTAssertFalse(service.live)
        let model = ContentViewModel(database: db, indexService: service, defaults: defaults)
        model.searchText = "report"
        let local = expectation(description: "Local search returns first")
        let first = model.$results.filter { $0.map(\.name) == ["report-a.txt"] }.prefix(1).sink { _ in local.fulfill() }
        await fulfillment(of: [local], timeout: 5)
        first.cancel()
        XCTAssertTrue(lookup.calls.isEmpty)
        let initialRevision = service.indexRevision
        let checkpoint = IndexCheckpoint.load(databasePath: db.path)?.volumeCursors
        try Data([1, 2, 3]).write(to: original)
        try Data([4, 5]).write(to: new)
        try Data([6]).write(to: late)
        let started = expectation(description: "Settled search issued once")
        lookup.onStart = { started.fulfill() }
        settings.spotlightRefresh = true
        XCTAssertTrue(IndexSettings(defaults: defaults).spotlightRefresh)
        model.searchText = "rep"
        model.searchText = "late"
        await fulfillment(of: [started], timeout: 5)
        XCTAssertEqual(lookup.calls.map { $0.0.terms }, [["late"]])
        let obsolete = try XCTUnwrap(lookup.deliver)
        let latest = expectation(description: "Latest query issued")
        lookup.onStart = { latest.fulfill() }
        model.searchText = "report"
        obsolete([late.path])
        await fulfillment(of: [latest], timeout: 5)
        XCTAssertEqual(lookup.calls.last?.1, [root.path])
        XCTAssertEqual(model.results.map(\.size), [1])
        let refreshed = expectation(description: "Verified matches appear in the current results")
        let results = model.$results.filter { $0.map(\.size) == [3, 2] }.prefix(1).sink { _ in refreshed.fulfill() }
        lookup.deliver?([new.path, original.path, new.path, late.path])
        await fulfillment(of: [refreshed], timeout: 5)
        results.cancel()
        XCTAssertEqual(model.totalMatches, 2)
        XCTAssertEqual(service.indexRevision, initialRevision + 1)
        XCTAssertEqual(service.indexedRows, try db.count())
        XCTAssertEqual(IndexCheckpoint.load(databasePath: db.path)?.volumeCursors, checkpoint)
        XCTAssertEqual(try db.search(SearchRequest(text: "late")).total, 0)
        XCTAssertEqual(lookup.calls.count, 2)
        let another = expectation(description: "One more eligible query")
        lookup.onStart = { another.fulfill() }
        model.searchText = "late"
        await fulfillment(of: [another], timeout: 5)
        let before = lookup.cancellations
        settings.spotlightRefresh = false
        XCTAssertEqual(lookup.cancellations, before + 1)
        lookup.deliver?([late.path])
        XCTAssertEqual(try db.search(SearchRequest(text: "late")).total, 0)
    }
}
