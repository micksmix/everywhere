import XCTest
@testable import EverywhereCore

final class PathSortPerformanceTests: XCTestCase {
    private func directoryIndex(count: Int, deep: Bool) throws -> PathSortIndex {
        var directories = [PathSortIndex.Directory(id: 1, parent: 0, name: "")]
        for number in 0..<count {
            directories.append(PathSortIndex.Directory(id: Int64(number + 2), parent: deep ? Int64(number + 1) : 1, name: "d\(number)"))
        }
        return try PathSortIndex(directories: directories, cancellation: nil)
    }

    func testWideDirectoryRankStorageGrowsNearLinearly() throws {
        let small = try directoryIndex(count: 256, deep: false)
        let large = try directoryIndex(count: 512, deep: false)
        XCTAssertLessThanOrEqual(Double(large.storageBytes) / Double(small.storageBytes), 2.75)
    }

    func testDeepDirectoryRankStorageGrowsNearLinearly() throws {
        let small = try directoryIndex(count: 128, deep: true)
        let large = try directoryIndex(count: 256, deep: true)
        XCTAssertLessThanOrEqual(Double(large.storageBytes) / Double(small.storageBytes), 2.75)
    }

    func testDeepBranchesCompareLikeFullPaths() throws {
        var directories = [PathSortIndex.Directory(id: 1, parent: 0, name: "")]
        var prefixes: [Int64: String] = [1: "/"]
        var nextID = Int64(UInt32.max) + 1
        for branch in ["Folder", "folder", "Folder-"] {
            var parent: Int64 = 1
            var path = "/"
            for level in 1...129 {
                let name = level == 1 ? branch : (level == 129 ? "Résumé" : "d")
                directories.append(PathSortIndex.Directory(id: nextID, parent: parent, name: name))
                path += name + "/"
                if [1, 31, 32, 65, 127, 128, 129].contains(level) { prefixes[nextID] = path }
                parent = nextID
                nextID += 1
            }
        }
        let index = try PathSortIndex(directories: directories.reversed(), cancellation: nil)
        for (left, first) in prefixes {
            for (right, second) in prefixes {
                for name in ["d-", "d0", "é"] {
                    let expected = (first + name).compare(second + "d", options: .caseInsensitive)
                    XCTAssertEqual(index.compare(leftParent: left, leftName: name, rightParent: right, rightName: "d"), expected)
                }
            }
        }
    }
}
