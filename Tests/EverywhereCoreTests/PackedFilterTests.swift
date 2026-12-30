import XCTest
@testable import EverywhereCore

final class PackedFilterTests: XCTestCase {
    private func checkParity(_ requests: [SearchRequest], populate: (TestTree) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("everywhere-packed-filter-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = try Database(path: directory.appendingPathComponent("index.sqlite").path)
        try db.beginBulkLoad()
        try populate(TestTree(db: db))
        try db.endBulkLoad()
        let disk = try Database(path: db.path)
        try db.prepareSearchIndex(sortKey: .name, ascending: true)
        for request in requests {
            let expected = try disk.search(request, useMemory: false)
            let actual = try db.search(request, useMemory: true)
            XCTAssertGreaterThan(expected.total, 0, request.text)
            XCTAssertEqual(actual.total, expected.total, request.text)
            XCTAssertEqual(actual.entries, expected.entries, request.text)
        }
    }

    func testExtensionFiltersPreserveFoundationAndDirectorySemantics() throws {
        let missing = StructuredRule(attribute: .fileExtension, operation: .isMissing)
        let requests = [
            SearchRequest(text: "ext:pdf"),
            SearchRequest(text: "!ext:pdf"),
            SearchRequest(text: "ext:pdf;gz;123;é;x-y", includeHidden: false),
            SearchRequest(text: "ext:pdf !ext:gz | ext:gz !ext:pdf"),
            SearchRequest(text: "type:doc", kind: .files, matchCase: true),
            SearchRequest(text: ".*", useRegex: true, scope: SearchScope(name: "Docs", expression: "ext:pdf")),
            SearchRequest(structured: StructuredSearch(groups: [StructuredGroup(rules: [missing])]))
        ]
        try checkParity(requests) { tree in
            for name in ["x.PDF", "a..pDf", ".pdf", "..pdf", ".hidden.PDF", "doc.pdf ", "report. pdf",
                         "no-suffix", "trailing.", "data.123", "a.b.tar.GZ", "résumé.pdf", "notes.É", "foo.x-y"] {
                try tree.add(path: "/Docs/" + name)
            }
            try tree.add(path: "/Docs/directory.pdf", isDir: true)
        }
    }

    func testMetadataOnlyQueriesAndRefinementsPreservePageOrderAndTotals() throws {
        let requests = [
            SearchRequest(text: "ext:pdf | ext:txt size:>10B", limit: 13, offset: 50),
            SearchRequest(text: "report !draft ext:pdf | *draft*.txt size:>10B", limit: 13, offset: 50),
            SearchRequest(text: "ext:pdf;txt", limit: 13, offset: 120),
            SearchRequest(text: "report ext:pdf;txt", limit: 13, offset: 120),
            SearchRequest(text: "report final ext:pdf;txt", limit: 13, offset: 50)
        ]
        try checkParity(requests) { tree in
            for index in 0..<131 {
                let status = index.isMultiple(of: 3) ? "draft" : "final"
                let ext = index.isMultiple(of: 2) ? "PDF" : "txt"
                try tree.add(path: "/Docs/report-\(status)-\(index).\(ext)", size: Int64(index))
            }
        }
    }

    func testPreparedOrdersSurviveAppendsAndMixedPatchesAcrossWordAndBatchBoundaries() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("everywhere-packed-patch-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = try Database(path: directory.appendingPathComponent("index.sqlite").path)
        let tree = TestTree(db: db)
        try db.beginBulkLoad()
        let ids = try (0..<2112).map { i in
            try tree.add(path: "/file-\(i)", size: Int64(i), modified: Double(i))
        }
        try db.endBulkLoad()
        let disk = try Database(path: db.path)
        let keys: [SortKey] = [.name, .size, .modified]
        for key in keys { try db.prepareSearchIndex(sortKey: key, ascending: true) }
        func checkOrders(_ refreshes: Int) throws {
            for key in keys {
                let request = SearchRequest(text: "file", sortKey: key)
                let result = try db.search(request, useMemory: true)
                XCTAssertEqual(result.entries, try disk.search(request).entries, key.rawValue)
                XCTAssertEqual(result.cacheStatistics.fullLoads, 1)
                XCTAssertEqual(result.cacheStatistics.incrementalRefreshes, refreshes)
            }
        }
        let appended = try tree.add(path: "/file-late", size: 100_000, modified: 17)
        try checkOrders(1)
        try db.deleteIDs([ids[0], ids[63], ids[64], ids[1023], ids[1024], ids[2111], appended])
        try tree.add(path: "/file-new", size: 123, modified: 1024)
        try checkOrders(2)
        try db.deleteIDs([ids[65], ids[2047], ids[2048]])
        try checkOrders(3)
    }
}
