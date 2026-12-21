import XCTest
@testable import EverywhereCore

final class StructuredDirectoriesTests: XCTestCase {
    func testPropagatesSizesFromLeavesAndDepthFromNearestScope() throws {
        var tree = StructuredDirectories()
        tree.add(id: 4, parent: 3, name: "Receipts", hidden: false, package: false)
        tree.add(id: 2, parent: 1, name: "Docs", hidden: false, package: false)
        tree.add(id: 1, parent: 0, name: "", hidden: false, package: false)
        tree.add(id: 5, parent: 2, name: "Books", hidden: false, package: false)
        tree.add(id: 3, parent: 2, name: "Taxes", hidden: false, package: false)
        tree.add(id: .max, parent: 0, name: "/Volumes/Work", hidden: false, package: false)
        tree.addSize(5, to: 1)
        tree.addSize(10, to: 2)
        tree.addSize(40, to: 4)
        tree.addSize(20, to: 5)
        tree.addSize(100, to: .max)
        try tree.prepare(scopeFolders: [3], cancellation: nil)

        XCTAssertEqual(tree.size(of: 1), 75)
        XCTAssertEqual(tree.size(of: 2), 70)
        XCTAssertEqual(tree.size(of: 3), 40)
        XCTAssertEqual(tree.size(of: 4), 40)
        XCTAssertEqual(tree.size(of: .max), 100)
        XCTAssertEqual(tree.depth(ofParent: 0), 0)
        XCTAssertEqual(tree.depth(ofParent: 1), 0)
        XCTAssertEqual(tree.depth(ofParent: 2), 1)
        XCTAssertEqual(tree.depth(ofParent: 3), 0)
        XCTAssertEqual(tree.depth(ofParent: 4), 1)
        XCTAssertEqual(tree.depth(ofParent: 5), 2)
        XCTAssertEqual(tree.depth(ofParent: .max), 0)
    }

    func testAncestryCrossesScopeBoundariesButNotSiblingBranches() throws {
        var tree = StructuredDirectories()
        tree.add(id: 1, parent: 0, name: "/Users/Me", hidden: false, package: false)
        tree.add(id: 2, parent: 1, name: ".Trash", hidden: true, package: false)
        tree.add(id: 3, parent: 2, name: "Old.app", hidden: false, package: true)
        tree.add(id: 4, parent: 3, name: "Contents", hidden: false, package: false)
        tree.add(id: 5, parent: 1, name: ".Trashed", hidden: true, package: false)
        tree.add(id: 6, parent: 0, name: "/Volumes/Data/.Trashes/501", hidden: true, package: false)
        tree.add(id: 7, parent: 0, name: "/Volumes/Data/.Trash-old", hidden: false, package: false)
        try tree.prepare(scopeFolders: [4], cancellation: nil)

        XCTAssertFalse(tree.ancestors(of: 10, parent: 1).trash)
        XCTAssertFalse(tree.ancestors(of: 10, parent: 1).hidden)
        XCTAssertTrue(tree.ancestors(of: 10, parent: 2).trash)
        XCTAssertFalse(tree.ancestors(of: 10, parent: 2).package)
        XCTAssertTrue(tree.ancestors(of: 10, parent: 4).package)
        XCTAssertTrue(tree.ancestors(of: 10, parent: 4).trash)
        XCTAssertTrue(tree.ancestors(of: 10, parent: 4).hidden)
        XCTAssertFalse(tree.ancestors(of: 10, parent: 5).package)
        XCTAssertFalse(tree.ancestors(of: 10, parent: 5).trash)
        XCTAssertTrue(tree.ancestors(of: 10, parent: 6).trash)
        XCTAssertFalse(tree.ancestors(of: 10, parent: 7).trash)
    }

    func testDeepDetachedTreeSaturatesOverflowingSizes() throws {
        var tree = StructuredDirectories()
        for id in Int64(2)...10_000 {
            tree.add(id: id, parent: id - 1, name: "nested", hidden: false, package: false)
        }
        tree.addSize(.max, to: 10_000)
        tree.addSize(1, to: 9_999)
        try tree.prepare(scopeFolders: [], cancellation: nil)
        XCTAssertEqual(tree.size(of: 1), 0)
        XCTAssertEqual(tree.size(of: 2), .max)
        XCTAssertEqual(tree.depth(ofParent: 10_000), 9_998)
    }

    func testRejectsCyclesAndHonorsCancellation() {
        var tree = StructuredDirectories()
        tree.add(id: 1, parent: 2, name: "a", hidden: false, package: false)
        tree.add(id: 2, parent: 1, name: "b", hidden: false, package: false)
        XCTAssertThrowsError(try tree.prepare(scopeFolders: [], cancellation: nil)) { error in
            guard case .invalidQuery = error as? DatabaseError else { return XCTFail("Expected a directory cycle error") }
        }
        let cancellation = SearchCancellation()
        cancellation.cancel()
        XCTAssertThrowsError(try tree.prepare(scopeFolders: [], cancellation: cancellation)) { error in
            XCTAssertTrue(error is CancellationError)
        }
    }
}
