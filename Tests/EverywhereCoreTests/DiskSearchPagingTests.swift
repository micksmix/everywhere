import XCTest
@testable import EverywhereCore

final class DiskSearchPagingTests: XCTestCase {
    func testBoundedPagesMatchFullSortAcrossSearchRoutes() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("everywhere-disk-paging-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try Database(path: directory.appendingPathComponent("index.sqlite").path)
        let tree = TestTree(db: database)
        let names = ["report", "REPORT", "report-é", "report-e\u{301}", "report-İ", "report-i", "other-ß"]
        for folder in 0..<7 {
            for (index, name) in names.enumerated() {
                let path = "/Disk/group-\(6 - folder)/\(name)-\(index).txt"
                let size = Int64((folder + index) % 3)
                let modified = Double((folder * index) % 5)
                try tree.add(path: path, isDir: index == 6, size: size, modified: modified)
            }
        }

        let requests = [
            SearchRequest(text: "rep"),
            SearchRequest(text: "ext:txt rep", scope: SearchScope(name: "Disk", folders: ["/Disk"])),
            SearchRequest(text: "report", useRegex: true),
            SearchRequest(text: "report|other", useRegex: true),
            SearchRequest(text: "/report", matchPath: true),
            SearchRequest(text: "report", matchCase: true, wholeWord: true)
        ]
        for request in requests {
            for sortKey in [SortKey.name, .path, .size, .modified, .kind] {
                for ascending in [true, false] {
                    var query = request
                    query.sortKey = sortKey
                    query.ascending = ascending
                    query.limit = 20_000
                    let full = try database.search(query)
                    XCTAssertGreaterThan(full.total, 17)
                    XCTAssertEqual(full.entries.count, full.total)
                    query.limit = 7
                    for offset in [0, 13, full.total - 3, full.total, Int.max] {
                        query.offset = offset
                        let page = try database.search(query)
                        XCTAssertEqual(page.total, full.total)
                        XCTAssertEqual(page.entries, Array(full.entries.dropFirst(offset).prefix(7)),
                                       "\(query.text), \(sortKey), ascending: \(ascending), offset: \(offset)")
                    }
                }
            }
        }
    }
}
