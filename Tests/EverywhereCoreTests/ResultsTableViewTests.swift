import AppKit
import XCTest
@testable import Everywhere
@testable import EverywhereCore

final class ResultsTableViewTests: XCTestCase {
    @MainActor
    func testEveryColumnCanBeResizedBeyondViewport() async {
        let (scroll, table) = ResultsTableView.makeScrollableTable()
        scroll.frame.size = NSSize(width: 760, height: 400)

        XCTAssertEqual(table.columnAutoresizingStyle, .noColumnAutoresizing)
        for column in table.tableColumns {
            XCTAssertTrue(column.resizingMask.contains(.userResizingMask), column.identifier.rawValue)
            column.width = 2_000
            XCTAssertEqual(column.width, 2_000, column.identifier.rawValue)
        }
    }

    @MainActor
    func testWideResultsStayScrollableAfterViewportResizes() async throws {
        let (scroll, table) = ResultsTableView.makeScrollableTable()
        scroll.frame.size = NSSize(width: 1_100, height: 400)
        let pathColumn = try XCTUnwrap(table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("path")))
        pathColumn.width = 2_000
        let widths = table.tableColumns.map(\.width)

        scroll.frame.size.width = 760
        scroll.layoutSubtreeIfNeeded()

        XCTAssertTrue(scroll.hasHorizontalScroller)
        XCTAssertEqual(table.tableColumns.map(\.width), widths)
        XCTAssertGreaterThan(table.frame.width, scroll.contentSize.width)
        let lastColumn = table.numberOfColumns - 1
        table.scrollColumnToVisible(lastColumn)

        XCTAssertGreaterThan(scroll.documentVisibleRect.minX, 0)
        XCTAssertGreaterThanOrEqual(scroll.documentVisibleRect.maxX, table.rect(ofColumn: lastColumn).maxX)
    }

    @MainActor
    func testAppendingResultsPreservesVisibleCellsAndSelection() async throws {
        let suite = "EverywherePagingTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try Database(path: directory.appendingPathComponent("index.sqlite").path)
        let tree = TestTree(db: database)
        for index in 0..<450 {
            try tree.add(path: "/Docs/result-\(index).txt")
        }
        let settings = IndexSettings(defaults: defaults)
        settings.indexingEnabled = false
        settings.roots = []
        let service = IndexService(settings: settings, database: database)
        let model = ContentViewModel(database: database, indexService: service, defaults: defaults)
        model.searchText = "result"
        await waitForResults(200, in: model)

        let coordinator = ResultsTableView.Coordinator(viewModel: model, pathAliasSettings: model.pathAliasSettings)
        let (scroll, table) = ResultsTableView.makeScrollableTable()
        scroll.frame.size = NSSize(width: 1_100, height: 400)
        table.dataSource = coordinator
        table.delegate = coordinator
        coordinator.attach(table: table)
        coordinator.sync(table: table)

        let row = 80
        let pathColumn = table.column(withIdentifier: NSUserInterfaceItemIdentifier("path"))
        let selectedID = try XCTUnwrap(model.results.dropFirst(row).first).id
        table.scrollRowToVisible(row)
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        let originalOffset = scroll.documentVisibleRect.minY
        let initialCell = try XCTUnwrap(table.view(atColumn: pathColumn, row: row, makeIfNecessary: true))
        initialCell.toolTip = "Visible cell marker"

        model.loadMoreResults(after: 199)
        await waitForResults(400, in: model)
        coordinator.sync(table: table)

        XCTAssertEqual(table.numberOfRows, 400)
        XCTAssertEqual(table.selectedRow, row)
        XCTAssertEqual(model.selection, [selectedID])
        XCTAssertEqual(scroll.documentVisibleRect.minY, originalOffset)
        XCTAssertEqual(table.view(atColumn: pathColumn, row: row, makeIfNecessary: true)?.toolTip, "Visible cell marker")

        model.loadMoreResults(after: 399)
        await waitForResults(450, in: model)
        try model.pathAliasSettings.save(PathAlias(directory: "/Docs", alias: "Documents"))
        coordinator.sync(table: table)

        let aliasedCell = try XCTUnwrap(table.view(atColumn: pathColumn, row: row, makeIfNecessary: true) as? NSTableCellView)
        XCTAssertEqual(aliasedCell.textField?.stringValue, "Documents/" + model.results[row].name)
        XCTAssertEqual(table.selectedRow, row)
        XCTAssertEqual(model.selection, [selectedID])
    }

    @MainActor
    func testTrashMenuRequiresExplicitCurrentFileResults() async throws {
        let suite = "EverywhereTrashMenuTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: directory) }
        defaults.set(directory.appendingPathComponent("db/index.sqlite").path, forKey: "IndexDatabasePath")
        let settings = IndexSettings(defaults: defaults)
        settings.indexingEnabled = false
        settings.roots = []
        let database = try Database(path: settings.indexPath)
        let tree = TestTree(db: database, rootPath: directory.path)
        try tree.add(path: directory.appendingPathComponent("test-folder/test-a.txt").path)
        try tree.add(path: directory.appendingPathComponent("test-folder/test-b.txt").path)
        let service = IndexService(settings: settings, database: database)
        let model = ContentViewModel(database: database, indexService: service, defaults: defaults)
        model.searchText = "test-"
        await waitForResults(3, in: model)

        let coordinator = ResultsTableView.Coordinator(viewModel: model, pathAliasSettings: model.pathAliasSettings)
        let (_, table) = ResultsTableView.makeScrollableTable()
        table.dataSource = coordinator
        table.delegate = coordinator
        coordinator.attach(table: table)
        coordinator.sync(table: table)
        let menu = coordinator.makeContextMenu()
        menu.removeItem(try XCTUnwrap(menu.item(withTitle: "Open With")))
        let trash = try XCTUnwrap(menu.item(withTitle: "Move to Trash…"))
        coordinator.menuNeedsUpdate(menu)
        XCTAssertFalse(trash.isEnabled)

        let files = IndexSet(model.results.indices.filter { !model.results[$0].isDirectory })
        XCTAssertEqual(files.count, 2)
        table.selectRowIndexes(IndexSet(integer: try XCTUnwrap(files.first)), byExtendingSelection: false)
        coordinator.menuNeedsUpdate(menu)
        XCTAssertTrue(trash.isEnabled)
        XCTAssertEqual((trash.representedObject as? [Entry])?.count, 1)
        table.selectRowIndexes(IndexSet(model.results.indices), byExtendingSelection: false)
        coordinator.menuNeedsUpdate(menu)
        XCTAssertFalse(trash.isEnabled)
        table.selectRowIndexes(files, byExtendingSelection: false)
        coordinator.menuNeedsUpdate(menu)
        XCTAssertTrue(trash.isEnabled)
        XCTAssertEqual(trash.representedObject as? [Entry], model.results.filter { !$0.isDirectory })

        model.searchText = "test-a"
        coordinator.menuNeedsUpdate(menu)
        XCTAssertFalse(trash.isEnabled)
        XCTAssertNil(trash.representedObject)
    }

    @MainActor
    func testDraggingUsesCurrentAvailableFileAndFolderURLs() async throws {
        let suite = "EverywhereDraggingTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try Database(path: directory.appendingPathComponent("index.sqlite").path)
        let tree = TestTree(db: database)
        let onlineFolder = directory.appendingPathComponent("drag-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: onlineFolder, withIntermediateDirectories: true)
        let onlineFile = onlineFolder.appendingPathComponent("drag-100% résumé.txt")
        try Data().write(to: onlineFile)
        try tree.add(path: onlineFile.path)
        let offlineRoot = directory.appendingPathComponent("offline", isDirectory: true)
        let offlinePath = offlineRoot.appendingPathComponent("drag-offline.txt").path
        try tree.add(path: offlinePath)

        let settings = IndexSettings(defaults: defaults)
        settings.indexingEnabled = false
        settings.roots = [offlineRoot.path]
        let service = IndexService(settings: settings, database: database)
        let offline = expectation(description: "Disconnected location recognized")
        let statusSubscription = service.$locationStatuses.filter {
            $0.contains { $0.path == offlineRoot.path && !$0.isAvailable }
        }.prefix(1).sink { _ in offline.fulfill() }
        await fulfillment(of: [offline], timeout: 5)
        statusSubscription.cancel()

        let model = ContentViewModel(database: database, indexService: service, defaults: defaults)
        try model.pathAliasSettings.save(PathAlias(directory: directory.path, alias: "Test"))
        model.searchText = "drag-"
        await waitForResults(3, in: model)
        let offlineEntry = try XCTUnwrap(model.results.first { $0.path == offlinePath })
        XCTAssertFalse(model.canMoveToTrash([offlineEntry]))
        let coordinator = ResultsTableView.Coordinator(viewModel: model, pathAliasSettings: model.pathAliasSettings)
        let (_, table) = ResultsTableView.makeScrollableTable()
        table.dataSource = coordinator
        coordinator.attach(table: table)
        coordinator.sync(table: table)
        let writers = model.results.indices.compactMap {
            table.dataSource?.tableView?(table, pasteboardWriterForRow: $0) ?? nil
        }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        XCTAssertTrue(pasteboard.writeObjects(writers))
        let urls = try XCTUnwrap(pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])
        XCTAssertEqual(urls, [onlineFile, onlineFolder])

        model.searchText = "résumé"
        XCTAssertNil(coordinator.tableView(table, pasteboardWriterForRow: 0))
        await waitForResults(1, in: model)
        XCTAssertNil(coordinator.tableView(table, pasteboardWriterForRow: 0))
        coordinator.sync(table: table)
        XCTAssertNotNil(coordinator.tableView(table, pasteboardWriterForRow: 0))
        XCTAssertNil(coordinator.tableView(table, pasteboardWriterForRow: 1))
    }

    @MainActor
    private func waitForResults(_ count: Int, in model: ContentViewModel) async {
        let ready = expectation(description: "Loaded \(count) search results")
        let subscription = model.$results.filter { $0.count == count }.prefix(1).sink { _ in ready.fulfill() }
        await fulfillment(of: [ready], timeout: 5)
        subscription.cancel()
    }
}
