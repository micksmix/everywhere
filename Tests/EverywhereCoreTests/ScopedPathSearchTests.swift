import XCTest
@testable import EverywhereCore

final class ScopedPathSearchTests: XCTestCase {
    func testScopedPathMatchingAcrossIndexRootsAndPages() throws {
        try withDatabase { database in
            let local = TestTree(db: database)
            let root = "/Volumes/Remote/Indexed"
            let remote = TestTree(db: database, rootPath: root)
            try local.add(path: "/report.txt")
            try local.add(path: "/Docs/report-one.txt")
            try local.add(path: "/Docs/report-two.txt")
            try remote.add(path: root + "/report-one.txt")
            try remote.add(path: root + "/report-two.txt")
            try remote.add(path: root + "/other.txt")

            let scope = SearchScope(name: "Indexed", folders: ["/"])
            let expected = ["/Docs/report-one.txt", "/Docs/report-two.txt", "/report.txt",
                            root + "/report-one.txt", root + "/report-two.txt"]
            let requests = [
                SearchRequest(text: "/Docs/report* | /Volumes/Remote/Indexed/report* | /report.txt",
                              sortKey: .path, scope: scope),
                SearchRequest(text: "report", kind: .files, matchPath: true, sortKey: .path, scope: scope),
                SearchRequest(text: #"^/(Docs/|Volumes/Remote/Indexed/)?report[^/]*\.txt$"#,
                              matchPath: true, useRegex: true, sortKey: .path, scope: scope)
            ]
            for useMemory in [false, true] {
                for var request in requests {
                    let full = try database.search(request, useMemory: useMemory)
                    XCTAssertEqual(full.entries.map(\.path), expected, request.text)
                    XCTAssertEqual(full.total, expected.count, request.text)
                    request.offset = 2
                    request.limit = 2
                    let page = try database.search(request, useMemory: useMemory)
                    XCTAssertEqual(page.entries, Array(full.entries.dropFirst(2).prefix(2)), request.text)
                    XCTAssertEqual(page.total, expected.count, request.text)
                }

                let rootRequest = SearchRequest(text: "^\(root)$", kind: .folders, matchPath: true,
                                                useRegex: true, scope: scope)
                XCTAssertEqual(try database.search(rootRequest, useMemory: useMemory).entries.map(\.path), [root])
            }
        }
    }

    func testScopedPathMatchingKeepsMissingAncestorsDistinctFromSlashRoot() throws {
        try withDatabase { database in
            let tree = TestTree(db: database)
            let missing = try tree.add(path: "/Missing", isDir: true)
            try tree.add(path: "/Missing/first.txt")
            try tree.add(path: "/Missing/second.txt")
            try tree.add(path: "/Missing/Sub/third.txt")
            try tree.add(path: "/valid.txt")
            try database.deleteIDs([missing])

            let scope = SearchScope(name: "Text", expression: "ext:txt")
            let empty = SearchRequest(text: "^$", matchPath: true, useRegex: true, scope: scope)
            let absolute = SearchRequest(text: "^/", matchPath: true, useRegex: true, scope: scope)
            XCTAssertEqual(try database.search(empty).entries.map(\.name), ["first.txt", "second.txt", "third.txt"])
            XCTAssertEqual(try database.search(absolute).entries.map(\.path), ["/valid.txt"])

            let root = try database.ensureRootRow(path: "/")
            try database.insert(rows: [IndexRow(id: missing, parent: root, name: "Restored",
                                                isDir: true, size: 0, modified: 0)])
            XCTAssertEqual(try database.search(empty).total, 0)
            XCTAssertEqual(try database.search(absolute).entries.map(\.path),
                           ["/Restored/first.txt", "/Restored/second.txt", "/Restored/Sub/third.txt", "/valid.txt"])
        }
    }

    private func withDatabase(_ body: (Database) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("everywhere-scoped-path-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(Database(path: folder.appendingPathComponent("index.sqlite").path))
    }
}
