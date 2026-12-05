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

                for activeScope in [nil, scope] {
                    let rootRequest = SearchRequest(text: "^\(root)$", kind: .folders, matchPath: true,
                                                    useRegex: true, scope: activeScope)
                    XCTAssertEqual(try database.search(rootRequest, useMemory: useMemory).entries.map(\.path), [root])
                }
            }
        }
    }

    func testPathMatchingKeepsMissingAncestorsDistinctFromSlashRoot() throws {
        try withDatabase { database in
            let tree = TestTree(db: database)
            let missing = try tree.add(path: "/Missing", isDir: true)
            try tree.add(path: "/Missing/first.txt")
            try tree.add(path: "/Missing/second.txt")
            try tree.add(path: "/Missing/Sub/third.txt")
            try tree.add(path: "/valid.txt")
            try database.deleteIDs([missing])

            let scope = SearchScope(name: "Text", expression: "ext:txt")
            func checkPaths(missing: [String], absolute: [String]) throws {
                for activeScope in [nil, scope] {
                    let empty = SearchRequest(text: "^$", kind: .files, matchPath: true, useRegex: true, scope: activeScope)
                    let rooted = SearchRequest(text: "^/", kind: .files, matchPath: true, useRegex: true, scope: activeScope)
                    XCTAssertEqual(try database.search(empty).entries.map(\.name), missing)
                    XCTAssertEqual(try database.search(rooted).entries.map(\.path), absolute)
                }
            }
            try checkPaths(missing: ["first.txt", "second.txt", "third.txt"], absolute: ["/valid.txt"])

            let root = try database.ensureRootRow(path: "/")
            try database.insert(rows: [IndexRow(id: missing, parent: root, name: "Restored",
                                                isDir: true, size: 0, modified: 0)])
            try checkPaths(missing: [], absolute: ["/Restored/first.txt", "/Restored/second.txt", "/Restored/Sub/third.txt", "/valid.txt"])
        }
    }

    func testMixedPathAndFilenameTermsPreserveUnicodeGlobAndWordBoundaries() throws {
        try withDatabase { database in
            let tree = TestTree(db: database)
            let readme = "/Café/ReadMe.txt"
            let copy = "/Café/ReadMe-copy.txt"
            let other = "/Other/README.txt"
            for path in [readme, copy, other, "/Café/ReadMeMore.txt", "/Café/read\nme.txt"] {
                try tree.add(path: path)
            }
            let scope = SearchScope(name: "Files", expression: "file:")
            for activeScope in [nil, scope] {
                let mixed = SearchRequest(text: "/CAFÉ/?eadm*.txt !*copy* !*more* | /other/* readme",
                                          kind: .files, scope: activeScope)
                XCTAssertEqual(Set(try database.search(mixed).entries.map(\.path)), [readme, other])
                let words = SearchRequest(text: "/café/* readme", kind: .files, wholeWord: true, scope: activeScope)
                XCTAssertEqual(Set(try database.search(words).entries.map(\.path)), [readme, copy])
                var exactCase = mixed
                exactCase.matchCase = true
                XCTAssertEqual(try database.search(exactCase).total, 0)
            }
        }
    }

    private func withDatabase(_ body: (Database) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("everywhere-scoped-path-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(Database(path: folder.appendingPathComponent("index.sqlite").path))
    }
}
