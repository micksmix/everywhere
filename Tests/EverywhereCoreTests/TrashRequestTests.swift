import AppKit
import XCTest
@testable import Everywhere
@testable import EverywhereCore

final class TrashRequestTests: XCTestCase {
    private func files(_ count: Int) throws -> [Entry] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return try (0..<count).map { index in
            let url = directory.appendingPathComponent("résumé 100% \(index).txt")
            try Data([1]).write(to: url)
            return try entry(id: Int64(index), path: url.path)
        }
    }

    private func entry(id: Int64, path: String) throws -> Entry {
        let info = try XCTUnwrap(Walk.lstatInfo(path))
        return Entry(id: id, path: path, name: (path as NSString).lastPathComponent, isDirectory: info.isDir,
                     size: info.size, modified: Date(timeIntervalSince1970: info.modified.rounded(.towardZero)))
    }

    @MainActor
    func testOnlyExplicitConfirmationMovesSingleAndMultipleFiles() async throws {
        for count in [1, 12] {
            let entries = try files(count)
            let request = try XCTUnwrap(TrashRequest(entries))
            let alert = try XCTUnwrap(request.confirmationAlert())
            XCTAssertFalse(alert.showsSuppressionButton)
            XCTAssertEqual(alert.buttons.map(\.title), ["Cancel", "Move to Trash"])
            XCTAssertTrue(alert.buttons[1].hasDestructiveAction)
            XCTAssertEqual(alert.buttons[1].keyEquivalent, "")
            if count == 1 {
                XCTAssertTrue(alert.messageText.contains(entries[0].name))
                XCTAssertEqual(alert.informativeText, entries[0].path)
            } else {
                XCTAssertTrue(alert.messageText.contains("\(count) files"))
                let scroll = try XCTUnwrap(alert.accessoryView as? NSScrollView)
                let text = try XCTUnwrap(scroll.documentView as? NSTextView)
                XCTAssertEqual(text.string, entries.map(\.path).joined(separator: "\n\n"))
            }
            for response in [NSApplication.ModalResponse.alertFirstButtonReturn, .cancel, .abort, .alertThirdButtonReturn] {
                let result = request.move(after: response) { _ in XCTFail("Unconfirmed move") }
                XCTAssertTrue(result.moved.isEmpty)
            }
            var paths: [String] = []
            let result = request.move(after: .alertSecondButtonReturn) { paths.append($0.path) }
            XCTAssertEqual(paths, entries.map(\.path))
            XCTAssertEqual(result.moved, entries)
            XCTAssertTrue(result.failures.isEmpty)
        }
    }

    func testEmptyFolderAndUnresolvedTargetsAreRejected() throws {
        let file = try files(1)[0]
        let folder = try entry(id: 1, path: (file.path as NSString).deletingLastPathComponent)
        XCTAssertNil(TrashRequest([]))
        XCTAssertNil(TrashRequest([file, folder]))
        for path in ["relative.txt", "/a/../b", "/.Trash/item", "/Volumes/Test/.Trashes/501/item"] {
            XCTAssertFalse(TrashRequest.isEligible(Entry(id: 2, path: path, name: "item", isDirectory: false,
                                                         size: 0, modified: Date())))
        }
    }

    @MainActor
    func testUnavailableFileReportsFailureWithoutAskingToMoveIt() async throws {
        let file = try files(1)[0]
        try FileManager.default.removeItem(atPath: file.path)
        let request = try XCTUnwrap(TrashRequest([file]))
        XCTAssertNil(request.confirmationAlert())
        XCTAssertTrue(try XCTUnwrap(request.failures.first).contains(file.path))
        _ = request.move(after: .alertSecondButtonReturn) { _ in XCTFail("Missing file") }
    }

    func testSymbolicLinkIsMovedWithoutFollowingItsTarget() throws {
        let file = try files(1)[0]
        let link = URL(fileURLWithPath: file.path).appendingPathExtension("link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: file.path)
        let linkEntry = try entry(id: 1, path: link.path)
        let request = try XCTUnwrap(TrashRequest([linkEntry]))
        let result = request.move(after: .alertSecondButtonReturn) { url in
            XCTAssertEqual(url, link)
            try FileManager.default.moveItem(at: url, to: link.appendingPathExtension("moved"))
        }
        XCTAssertEqual(result.moved, [linkEntry])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testReplacementsMissingFilesAndMoveFailuresLeaveOtherFilesEligible() throws {
        let manager = FileManager.default
        let entries = try files(6)
        let urls = entries.map { URL(fileURLWithPath: $0.path) }
        try Data([2, 3]).write(to: urls[0])
        let request = try XCTUnwrap(TrashRequest(entries))
        try manager.moveItem(at: urls[1], to: urls[1].appendingPathExtension("old"))
        try Data([1]).write(to: urls[1])
        try manager.setAttributes([.modificationDate: entries[1].modified], ofItemAtPath: entries[1].path)
        try manager.removeItem(at: urls[2])
        try manager.createDirectory(at: urls[2], withIntermediateDirectories: false)
        try manager.removeItem(at: urls[3])

        var attempts: [URL] = []
        let result = request.move(after: .alertSecondButtonReturn) { url in
            attempts.append(url)
            if url == urls[4] { throw CocoaError(.fileWriteNoPermission) }
        }
        XCTAssertEqual(attempts, [urls[4], urls[5]])
        XCTAssertEqual(result.moved, [entries[5]])
        XCTAssertEqual(result.failures.count, 5)
        for (failure, entry) in zip(result.failures, entries) {
            XCTAssertTrue(failure.contains(entry.path))
        }
    }
}
