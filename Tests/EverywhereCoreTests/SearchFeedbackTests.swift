import XCTest
@testable import Everywhere
@testable import EverywhereCore

final class SearchFeedbackTests: XCTestCase {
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
