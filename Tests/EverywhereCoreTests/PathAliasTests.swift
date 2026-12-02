import XCTest
@testable import EverywhereCore

final class PathAliasTests: XCTestCase {
    func testDisplayAliasPreservesSuffixAndMatchesDirectoryBoundaries() throws {
        try withDefaults { defaults in
            let settings = PathAliasSettings(defaults: defaults)
            let directory = "/Volumes/personal_folder/SalMBBS"
            try settings.save(PathAlias(directory: directory + "/", alias: "sh:user_configured"))

            XCTAssertEqual(settings.displayPath(directory), "sh:user_configured")
            XCTAssertEqual(settings.displayPath(directory + "/nested/Notes.pdf"), "sh:user_configured/nested/Notes.pdf")
            for path in [directory + "-old/Notes.pdf", "/Volumes/personal_folder/salmbbs/Notes.pdf", "relative"] {
                let presentation = settings.presentation(for: path)
                XCTAssertEqual(presentation.text, path)
                XCTAssertEqual(presentation.sourcePrefixLength, 0)
                XCTAssertEqual(presentation.displayPrefixLength, 0)
            }
        }
    }

    func testMostSpecificAliasTakesPrecedenceAndReportsUTF16Prefixes() throws {
        try withDefaults { defaults in
            let settings = PathAliasSettings(defaults: defaults)
            try settings.save(PathAlias(directory: "/", alias: "Disk"))
            try settings.save(PathAlias(directory: "/Volumes/", alias: "Volumes"))
            try settings.save(PathAlias(directory: "/Volumes/🗂️", alias: "🧪 lab/"))

            let prefix = "/Volumes/🗂️/"
            let suffix = "🔎/notes.txt"
            let presentation = settings.presentation(for: prefix + suffix)
            XCTAssertEqual(presentation.text, "🧪 lab/" + suffix)
            XCTAssertEqual(presentation.sourcePrefixLength, prefix.utf16.count)
            XCTAssertEqual(presentation.displayPrefixLength, "🧪 lab/".utf16.count)
            XCTAssertEqual(settings.displayPath("/Volumes/other"), "Volumes/other")
            XCTAssertEqual(settings.displayPath("/Users/me"), "Disk/Users/me")
            XCTAssertEqual(settings.displayPath("/"), "Disk")
        }
    }

    func testDirectoryAndFilenameCanStartWithCombiningMarks() throws {
        try withDefaults { defaults in
            let settings = PathAliasSettings(defaults: defaults)
            try settings.save(PathAlias(directory: "/\u{301}Vault/Café/", alias: "Vault"))
            let prefix = "/\u{301}Vault/Cafe\u{301}/"
            let filename = "\u{301}Notes.pdf"
            let presentation = settings.presentation(for: prefix + filename)
            XCTAssertEqual(presentation.text, "Vault/" + filename)
            XCTAssertEqual(presentation.sourcePrefixLength, prefix.utf16.count)
            XCTAssertEqual(presentation.displayPrefixLength, "Vault/".utf16.count)
        }
    }

    func testValidationEditingAndDeletionPersist() throws {
        try withDefaults { defaults in
            let settings = PathAliasSettings(defaults: defaults)
            var alias = PathAlias(directory: "//Volumes//Offline///", alias: "  sh:archive  ")
            try settings.save(alias)
            XCTAssertEqual(settings.aliases, [PathAlias(id: alias.id, directory: "/Volumes/Offline", alias: "sh:archive")])

            for invalid in [
                PathAlias(directory: "Volumes/Offline", alias: "Relative"),
                PathAlias(directory: "/Volumes/../Offline", alias: "Traversal"),
                PathAlias(directory: "/Volumes/Other", alias: " "),
                PathAlias(directory: "/Volumes/Other", alias: "First\nSecond"),
                PathAlias(directory: "/Volumes/Offline/", alias: "Duplicate")
            ] {
                XCTAssertThrowsError(try settings.save(invalid))
            }

            alias.directory = "/Volumes/Renamed"
            alias.alias = "Renamed"
            try settings.save(alias)
            let reopened = PathAliasSettings(defaults: defaults)
            XCTAssertEqual(reopened.aliases, [alias])
            XCTAssertEqual(reopened.displayPath("/Volumes/Renamed/Notes.pdf"), "Renamed/Notes.pdf")
            XCTAssertEqual(reopened.displayPath("/Volumes/Offline/Notes.pdf"), "/Volumes/Offline/Notes.pdf")

            reopened.delete(id: alias.id)
            XCTAssertTrue(PathAliasSettings(defaults: defaults).aliases.isEmpty)
        }
    }

    func testInvalidSavedRecordsDoNotDiscardValidAliases() throws {
        try withDefaults { defaults in
            let validID = UUID()
            let otherID = UUID()
            let records: [Any] = [
                "invalid record",
                ["id": validID.uuidString, "directory": "/Docs", "alias": 7] as [String: Any],
                ["id": validID.uuidString, "directory": "Docs", "alias": "Relative"],
                ["id": validID.uuidString, "directory": "/Docs/", "alias": "Docs"],
                ["id": validID.uuidString, "directory": "/Other", "alias": "Duplicate ID"],
                ["id": otherID.uuidString, "directory": "/Docs", "alias": "Duplicate directory"],
                ["id": otherID.uuidString, "directory": "/Other", "alias": "Other"]
            ]
            defaults.set(records, forKey: "PathAliases")

            let settings = PathAliasSettings(defaults: defaults)
            XCTAssertEqual(settings.aliases, [
                PathAlias(id: validID, directory: "/Docs", alias: "Docs"),
                PathAlias(id: otherID, directory: "/Other", alias: "Other")
            ])
        }
    }

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "PathAliasTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }
}
