import AppKit
import XCTest
@testable import Everywhere
@testable import EverywhereCore

final class ResultPathAliasTests: XCTestCase {
    @MainActor
    func testAliasRefreshesPathCellAndPreservesFullPathForCopy() async throws {
        let suite = "result-path-alias-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let database = try Database(path: tempDir.appendingPathComponent("index.sqlite").path)
        let directory = "/fixtures/📁Docs"
        let fullPath = directory + "/Notes/report.pdf"
        let id = try TestTree(db: database).add(path: fullPath)
        let indexService = IndexService(settings: IndexSettings(defaults: defaults), database: database)
        let viewModel = ContentViewModel(database: database, indexService: indexService, defaults: defaults)
        viewModel.kindFilter = .files
        viewModel.matchPath = true
        viewModel.useRegex = true
        viewModel.searchText = "Docs/Notes|report|📌"
        let resultsReady = expectation(description: "Path search results")
        let resultSubscription = viewModel.$resultsAreCurrent.filter { $0 }.prefix(1).sink { _ in
            resultsReady.fulfill()
        }
        await fulfillment(of: [resultsReady], timeout: 5)
        resultSubscription.cancel()

        let settings = viewModel.pathAliasSettings
        let coordinator = ResultsTableView.Coordinator(viewModel: viewModel, pathAliasSettings: settings)
        let (scroll, table) = ResultsTableView.makeScrollableTable()
        scroll.frame.size = NSSize(width: 900, height: 300)
        table.dataSource = coordinator
        table.delegate = coordinator
        coordinator.attach(table: table)
        viewModel.selection = [id]
        coordinator.sync(table: table)
        let pathColumn = table.column(withIdentifier: NSUserInterfaceItemIdentifier("path"))
        let rawCell = try XCTUnwrap(table.view(atColumn: pathColumn, row: 0, makeIfNecessary: true) as? NSTableCellView)
        XCTAssertEqual(rawCell.textField?.stringValue, fullPath)

        let generation = viewModel.resultsGeneration
        try settings.save(PathAlias(directory: directory, alias: "📌:Notes"))
        coordinator.sync(table: table)
        let aliasedCell = try XCTUnwrap(table.view(atColumn: pathColumn, row: 0, makeIfNecessary: true) as? NSTableCellView)
        let value = try XCTUnwrap(aliasedCell.textField?.attributedStringValue)
        XCTAssertEqual(value.string, "📌:Notes/Notes/report.pdf")
        XCTAssertEqual(aliasedCell.toolTip, fullPath)
        XCTAssertEqual(viewModel.resultsGeneration, generation)
        XCTAssertEqual(viewModel.selection, [id])
        XCTAssertEqual(viewModel.selectedEntries.map(\.path), [fullPath])
        let aliasFont = value.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        let suffixFont = value.attribute(.font, at: "📌:Notes/".utf16.count, effectiveRange: nil) as? NSFont
        XCTAssertNotEqual(aliasFont?.fontDescriptor.symbolicTraits.contains(.bold), true)
        XCTAssertEqual(suffixFont?.fontDescriptor.symbolicTraits.contains(.bold), true)

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        viewModel.copyPath(viewModel.selectedEntries, to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), fullPath)
    }
}
