import XCTest
@testable import Everywhere
@testable import EverywhereCore

final class SearchFeedbackTests: XCTestCase {
    @MainActor
    func testHiddenWindowDefersIndexRefreshUntilVisible() async throws {
        let suite = "EverywhereHiddenResults.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("files")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defaults.set(directory.appendingPathComponent("db/index.sqlite").path, forKey: "IndexDatabasePath")
        let settings = IndexSettings(defaults: defaults)
        settings.indexingEnabled = false
        settings.roots = [root.path]
        let database = try Database(path: settings.indexPath)
        let tree = TestTree(db: database, rootPath: root.path)
        let removed = root.appendingPathComponent("removed.txt").path
        try tree.add(path: removed)
        let service = IndexService(settings: settings, database: database)
        let model = ContentViewModel(database: database, indexService: service, defaults: defaults)
        model.searchText = "txt"
        await waitForCurrentResults(in: model)
        let generation = model.resultsGeneration
        model.setResultsVisible(false)
        try tree.add(path: root.appendingPathComponent("added.txt").path)
        let reconciled = expectation(description: "Index updated while the results are hidden")
        service.noteFilesTrashed(at: [removed]) { reconciled.fulfill() }
        await fulfillment(of: [reconciled], timeout: 5)
        let unnecessary = expectation(description: "No intermediate search")
        unnecessary.isInverted = true
        let subscription = model.$resultsAreCurrent.filter { !$0 }.sink { _ in unnecessary.fulfill() }
        await fulfillment(of: [unnecessary], timeout: 0.7)
        subscription.cancel()
        XCTAssertEqual(model.resultsGeneration, generation)
        XCTAssertEqual(model.results.map(\.name), ["removed.txt"])
        model.setResultsVisible(true)
        await waitForCurrentResults(in: model)
        XCTAssertEqual(model.resultsGeneration, generation + 1)
        XCTAssertEqual(model.results.map(\.name), ["added.txt"])
    }

    @MainActor
    func testStructuredModeKeepsDraftsIndependentAndPagesOneSnapshot() async throws {
        let suite = "EverywhereStructuredMode.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try Database(path: directory.appendingPathComponent("index.sqlite").path)
        let tree = TestTree(db: database)
        try tree.add(path: "/Typed.txt")
        for n in 0..<210 { try tree.add(path: "/report-\(n).pdf", modified: Date().timeIntervalSince1970) }
        let settings = IndexSettings(defaults: defaults)
        settings.indexingEnabled = false
        settings.roots = []
        let service = IndexService(settings: settings, database: database)
        let model = ContentViewModel(database: database, indexService: service, defaults: defaults)
        XCTAssertFalse(model.isStructuredSearch)
        model.searchText = "^Typed"
        model.useRegex = true
        model.matchCase = true
        model.showHidden = false
        await waitForCurrentResults(in: model)
        XCTAssertEqual(model.results.map(\.name), ["Typed.txt"])
        model.isStructuredSearch = true
        XCTAssertTrue(model.isBrowsingEntireIndex)
        model.structuredSearch.groups[0].rules[0].value = "REPORT"
        model.structuredSearch.groups[0].rules.append(.init(attribute: .modified, operation: .withinLast, value: "1"))
        model.structuredSearch.limit = "203"
        model.rememberSearch()
        XCTAssertNil(defaults.stringArray(forKey: "SearchHistory"))
        await waitForCurrentResults(in: model)
        XCTAssertEqual(model.results.count, 200)
        XCTAssertEqual(model.totalMatches, 203)
        XCTAssertFalse(model.displayedRequest.useRegex)
        XCTAssertFalse(model.displayedRequest.matchCase)
        let date = try XCTUnwrap(model.displayedRequest.referenceDate)
        let more = expectation(description: "Last page of capped structured results")
        let pages = model.$results.filter { $0.count == 203 }.prefix(1).sink { _ in more.fulfill() }
        model.loadMoreResults(after: 199)
        await fulfillment(of: [more], timeout: 5)
        pages.cancel()
        XCTAssertEqual(model.displayedRequest.referenceDate, date)
        XCTAssertEqual(Set(model.results.map(\.id)).count, 203)
        model.isStructuredSearch = false
        await waitForCurrentResults(in: model)
        XCTAssertEqual(model.results.map(\.name), ["Typed.txt"])
        XCTAssertEqual(model.searchText, "^Typed")
        XCTAssertTrue(model.useRegex && model.matchCase && !model.showHidden)
        model.isStructuredSearch = true
        XCTAssertEqual(model.structuredSearch.limit, "203")
        model.structuredSearch.groups[0].rules[0].attribute = .tag
        model.structuredSearch.groups[0].rules[0].value = "work"
        let unavailable = expectation(description: "Optional metadata disabled")
        let errors = model.$searchError.compactMap { $0 }.prefix(1).sink { _ in unavailable.fulfill() }
        await fulfillment(of: [unavailable], timeout: 5)
        errors.cancel()
        XCTAssertTrue(model.searchError?.localizedDescription.contains("Settings") == true)
        model.clearSearch()
        await waitForCurrentResults(in: model)
        XCTAssertNil(model.searchError)
        XCTAssertTrue(model.isBrowsingEntireIndex)
        XCTAssertEqual(model.searchText, "^Typed")
        XCTAssertEqual(model.sortDescriptors.first?.key, "modified")
    }

    @MainActor
    func testEmptyResultsErrorsAndRecovery() async throws {
        let suite = "EverywhereSearchFeedback.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try Database(path: directory.appendingPathComponent("index.sqlite").path)
        try TestTree(db: database).add(path: "/Docs/report.pdf")
        let settings = IndexSettings(defaults: defaults)
        settings.indexingEnabled = false
        settings.roots = []
        let service = IndexService(settings: settings, database: database)
        let model = ContentViewModel(database: database, indexService: service, defaults: defaults)

        model.searchText = "missing"
        XCTAssertFalse(model.showsNoMatches)
        await waitForCurrentResults(in: model)
        XCTAssertTrue(model.showsNoMatches)

        model.useRegex = true
        model.searchText = "*.pdf"
        XCTAssertFalse(model.showsNoMatches)
        let failure = expectation(description: "Invalid regex reported")
        let subscription = model.$searchError.compactMap { $0 }.prefix(1).sink { _ in failure.fulfill() }
        await fulfillment(of: [failure], timeout: 5)
        subscription.cancel()
        guard case .invalidRegex = model.searchError as? DatabaseError else {
            return XCTFail("Expected an invalid regular expression")
        }
        XCTAssertFalse(model.showsNoMatches)

        model.useRegex = false
        XCTAssertNil(model.searchError)
        await waitForCurrentResults(in: model)
        XCTAssertEqual(model.results.map(\.name), ["report.pdf"])
        XCTAssertFalse(model.showsNoMatches)

        model.searchText = ""
        XCTAssertTrue(model.isBrowsingEntireIndex)
        model.kindFilter = .files
        XCTAssertFalse(model.isBrowsingEntireIndex)
        await waitForCurrentResults(in: model)
        XCTAssertEqual(model.totalMatches, 1)
    }

    @MainActor
    private func waitForCurrentResults(in model: ContentViewModel) async {
        let ready = expectation(description: "Search finished")
        let subscription = model.$resultsAreCurrent.filter { $0 }.prefix(1).sink { _ in ready.fulfill() }
        await fulfillment(of: [ready], timeout: 5)
        subscription.cancel()
    }
}
