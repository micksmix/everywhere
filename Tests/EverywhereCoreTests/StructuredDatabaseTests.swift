import XCTest
@testable import EverywhereCore

final class StructuredDatabaseTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var tree: TestTree!

    override func setUpWithError() throws {
        tree = TestTree(db: try Database(path: directory.appendingPathComponent("index.sqlite").path))
    }

    override func tearDownWithError() throws {
        tree = nil
        try FileManager.default.removeItem(at: directory)
    }

    private func all(_ rules: StructuredRule...) -> StructuredSearch {
        StructuredSearch(groups: [StructuredGroup(rules: rules)])
    }

    private func kind(_ kind: StructuredKind) -> StructuredRule {
        var rule = StructuredRule(attribute: .kind)
        rule.kind = kind
        return rule
    }

    @discardableResult
    private func check(_ request: SearchRequest, _ paths: [String], total: Int? = nil,
                       file: StaticString = #filePath, line: UInt = #line) throws -> SearchResult {
        let disk = try tree.db.search(request)
        let cached = try tree.db.search(request, useMemory: true)
        XCTAssertEqual(disk.entries.map(\.path), paths, file: file, line: line)
        XCTAssertEqual(disk.total, total ?? paths.count, file: file, line: line)
        XCTAssertEqual(cached.entries, disk.entries, file: file, line: line)
        XCTAssertEqual(cached.total, disk.total, file: file, line: line)
        return cached
    }

    func testRequiredRulesUseMemoryIndexAndCapSortedPagesWithinSavedScope() throws {
        for (index, path) in ["/Docs/report.pdf", "/Docs/reportA.PDF", "/Docs/reportB.pdf", "/Docs/reportC.PNG",
                              "/Docs/reportD.png", "/Docs/notes.pdf", "/Docs/report.pages", "/Docs/report-archive.pdf",
                              "/Other/report.pdf"].enumerated() {
            try tree.add(path: path, size: Int64(index + 1) * 1_000_000)
        }
        let scope = SearchScope(name: "Current", folders: ["/Docs"], expression: "ext:pdf !archive | type:image")
        var search = all(.init(value: "report"), .init(attribute: .fileExtension, operation: .isAny, value: ".pdf, png;pages"),
                         .init(attribute: .size, operation: .greaterThan, value: "1M"))
        try check(.init(scope: scope, structured: search),
                  ["/Docs/reportA.PDF", "/Docs/reportB.pdf", "/Docs/reportC.PNG", "/Docs/reportD.png"])
        search.limit = "3"
        var request = SearchRequest(sortKey: .size, ascending: false, limit: 2, scope: scope, structured: search)
        let page = try check(request, ["/Docs/reportD.png", "/Docs/reportC.PNG"], total: 3)
        XCTAssertGreaterThan(page.cacheStatistics.itemCount, 0)
        request.offset = 2
        try check(request, ["/Docs/reportB.pdf"], total: 3)
        request.offset = 3
        try check(request, [], total: 3)
    }

    func testGroupAndRuleCombinationsKeepPredicatesTogetherAndIgnoreBlankRows() throws {
        for name in ["report.pdf", "report.png", "logo.png", "logo.pdf", "other.jpg"] {
            try tree.add(path: "/" + name)
        }
        let report = StructuredRule(operation: .beginsWith, value: "report")
        var search = StructuredSearch(groups: [
            StructuredGroup(rules: [report, kind(.pdf)]),
            StructuredGroup(rules: [.init(value: "logo"), kind(.image)]),
            StructuredGroup()
        ])
        search.match = .any
        try check(.init(structured: search), ["/logo.png", "/report.pdf"])

        search.match = .all
        search.groups[0] = StructuredGroup(match: .any, rules: [report, kind(.image), StructuredRule()])
        search.groups[1] = StructuredGroup(rules: [.init(attribute: .fileExtension, operation: .isNone, value: "jpg;pdf")])
        try check(.init(structured: search), ["/logo.png", "/report.png"])
    }

    func testNameLiteralsBypassTypedSyntaxAndRespectSensitivity() throws {
        let literal = #"ext:pdf !draft | "O'Brien" 100%_"#
        for name in [literal, "*.pdf", "CAFÉ.PDF", "Café.pdf", "Cafe.pdf"] {
            try tree.add(path: "/" + name)
        }
        let phrase = all(.init(operation: .containsPhrase, value: literal))
        try check(.init(text: "[", matchPath: true, useRegex: true, structured: phrase), ["/" + literal])
        try check(.init(structured: all(.init(value: "*.pdf"))), ["/*.pdf"])
        var search = all(.init(value: "Cafe"), .init(attribute: .fileExtension, value: "pdf"))
        try check(.init(structured: search), ["/Cafe.pdf"])
        search.diacriticsSensitive = false
        search.caseSensitive = true
        try check(.init(structured: search), ["/Cafe.pdf", "/Café.pdf"])
        search.caseSensitive = false
        try check(.init(structured: search), ["/Cafe.pdf", "/CAFÉ.PDF", "/Café.pdf"])
    }

    func testExtensionPresenceAndNegationOnlyMatchFiles() throws {
        try tree.add(path: "/folder.pdf", isDir: true)
        for path in ["/README", "/.hidden", "/notes.txt", "/scan.PDF"] { try tree.add(path: path) }
        for (operation, expected) in [(StructuredOperator.isPresent, ["/notes.txt", "/scan.PDF"]),
                                      (.isMissing, ["/.hidden", "/README"]), (.isNot, ["/.hidden", "/notes.txt", "/README"])] {
            let search = all(.init(attribute: .fileExtension, operation: operation, value: operation == .isNot ? "pdf" : ""))
            try check(.init(structured: search), expected)
        }
    }

    func testModifiedDateBoundariesUseReferenceDate() throws {
        let day = try XCTUnwrap(Calendar.current.dateInterval(of: .day, for: Date(timeIntervalSince1970: 1_700_000_000)))
        let now = day.start.addingTimeInterval(43_200)
        let dates = [day.start.addingTimeInterval(-1), day.start, now.addingTimeInterval(-300), now, now.addingTimeInterval(1), day.end]
        for (index, date) in dates.enumerated() {
            try tree.add(path: "/\(index)", modified: date.timeIntervalSince1970)
        }
        let today = ["/1", "/2", "/3", "/4"]
        for (operation, expected) in [(StructuredOperator.withinLast, ["/2", "/3"]), (.yesterday, ["/0"]),
                                      (.exactly, today), (.today, today), (.onOrBefore, ["/0"] + today), (.onOrAfter, today + ["/5"])] {
            var rule = StructuredRule(attribute: .modified, operation: operation, value: "5")
            rule.unit = .minutes
            rule.date = now
            try check(.init(structured: all(rule), referenceDate: now), expected)
        }
    }

    func testIndexedDatesAndTagsRemainDistinctFromMissingMetadata() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let yesterday = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: now))
        try tree.add(path: "/tagged", metadata: .init(created: Int64(yesterday.timeIntervalSince1970),
                                                    tags: ["Red", "Résumé"], lastOpened: Int64(now.timeIntervalSince1970)))
        try tree.add(path: "/untagged", metadata: .init(created: Int64(now.timeIntervalSince1970), tags: []))
        try tree.add(path: "/unknown")
        var search = all(.init(attribute: .created, operation: .yesterday),
                         .init(attribute: .lastOpened, operation: .today),
                         .init(attribute: .tag, operation: .isEqual, value: "Resume"))
        try check(.init(structured: search, referenceDate: now), [])
        search.diacriticsSensitive = false
        try check(.init(structured: search, referenceDate: now), ["/tagged"])
        let negative = all(.init(attribute: .tag, operation: .doesNotContain, value: "Red"))
        try check(.init(structured: negative), ["/untagged"])
    }

    func testCalculatedFolderSizeAppliesBeforeFilteringAndSortingAtScopedDepth() throws {
        try tree.add(path: "/Docs/A/direct", size: 500)
        try tree.add(path: "/Docs/A/Sub/deep", size: 1_600)
        try tree.add(path: "/Docs/B/direct", size: 2_000)
        try tree.add(path: "/Docs/C/tiny", size: 50)
        let scope = SearchScope(name: "Docs", folders: ["/Docs"])
        var search = all(kind(.directory), .init(attribute: .size, operation: .greaterThan, value: "1K"))
        search.maxDepth = "0"
        try check(.init(scope: scope, structured: search), [])
        search.calculateFolderSizes = true
        let result = try check(.init(sortKey: .size, scope: scope, structured: search), ["/Docs/B", "/Docs/A"])
        XCTAssertEqual(result.entries.map(\.size), [2_000, 2_100])
        search.maxDepth = "1"
        try check(.init(sortKey: .size, scope: scope, structured: search), ["/Docs/A/Sub", "/Docs/B", "/Docs/A"])
    }

    func testVisibilityAndPathRulesUseIndexedAncestors() throws {
        for path in ["/Kit.app/Contents/tool", "/.Trash/old", "/.cache/log", "/Work/.local",
                     "/Work/Docs/nested/current", "/Work/Docs-old/copy", "/Other/Docs/elsewhere"] {
            try tree.add(path: path)
        }
        var search = all(kind(.file))
        search.invisible = .only
        search.trashed = .exclude
        try check(.init(structured: search), ["/Work/.local", "/.cache/log"])
        search.trashed = .only
        try check(.init(structured: search), ["/.Trash/old"])
        search = all(kind(.file))
        search.packageContents = .only
        try check(.init(structured: search), ["/Kit.app/Contents/tool"])
        search = all(kind(.package))
        search.packageContents = .exclude
        try check(.init(structured: search), ["/Kit.app"])
        let scoped = all(kind(.file), .init(attribute: .path, operation: .beginsWith, value: "/Work/"),
                         .init(attribute: .folderNames, operation: .isEqual, value: "Docs"))
        try check(.init(structured: scoped), ["/Work/Docs/nested/current"])
    }

    func testInvalidRulesAndLimitsReportQueryErrors() {
        var badDepth = StructuredSearch()
        badDepth.maxDepth = "-1"
        var badLimit = StructuredSearch()
        badLimit.limit = "0"
        for search in [badDepth, badLimit, all(.init(attribute: .size, value: "-1M")),
                       all(.init(attribute: .modified, operation: .withinLast, value: "0")),
                       all(.init(attribute: .fileExtension, value: "pdf;png")),
                       all(.init(attribute: .name, operation: .lessThan, value: "1"))] {
            XCTAssertThrowsError(try tree.db.search(.init(structured: search))) { error in
                guard case .invalidQuery = error as? DatabaseError else { return XCTFail("Unexpected error \(error)") }
            }
        }
    }

    func testNamedRootsUseLeafNamesAndDepthRelativeToScope() throws {
        let root = "/Users/Lee/Downloads"
        tree = TestTree(db: tree.db, rootPath: root)
        try tree.add(path: root + "/notes")
        try check(.init(structured: all(.init(operation: .isEqual, value: "Downloads"))), [root])
        try check(.init(structured: all(.init(value: "Lee"))), [])
        try check(.init(structured: all(.init(operation: .doesNotContain, value: "Lee"))), [root, root + "/notes"])
        var search = StructuredSearch()
        search.maxDepth = "0"
        try check(.init(structured: search), [root + "/notes"])
        let users = SearchScope(name: "Users", folders: ["/Users"])
        try check(.init(scope: users, structured: search), [])
        search.maxDepth = "1"
        try check(.init(scope: users, structured: search), [root])
    }

    func testPackageDocumentsAndRootsInsideBundles() throws {
        let root = "/Applications/Kit.app/Contents"
        tree = TestTree(db: tree.db, rootPath: root)
        try tree.add(path: root + "/Guide.pages", isDir: true)
        try tree.add(path: root + "/Letter.docx")
        try check(.init(structured: all(kind(.word))), [root + "/Guide.pages", root + "/Letter.docx"])
        var search = StructuredSearch()
        search.packageContents = .exclude
        try check(.init(structured: search), [])
    }

    func testFolderSizesDoNotOverflowForVeryLargeFiles() throws {
        try tree.add(path: "/Large/one", size: Int64.max)
        try tree.add(path: "/Large/two", size: 1)
        var search = all(kind(.directory))
        search.calculateFolderSizes = true
        let result = try check(.init(structured: search), ["/Large"])
        XCTAssertEqual(result.entries.first?.size, Int64.max)
    }
}
