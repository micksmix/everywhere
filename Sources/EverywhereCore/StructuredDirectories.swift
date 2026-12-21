import Foundation

struct StructuredDirectories {
    struct Visibility {
        var hidden = false
        var package = false
        var trash = false

        mutating func include(_ parent: Self) {
            hidden = hidden || parent.hidden
            package = package || parent.package
            trash = trash || parent.trash
        }
    }

    private struct Directory {
        let parent: Int64
        var size: Int64 = 0
        var depth = 0
        var visibility: Visibility
    }

    private var directories: [Int64: Directory] = [:]

    private var rootParents: [Int64: Visibility] = [:]

    mutating func add(id: Int64, parent: Int64, name: String, hidden: Bool, package: Bool,
                      scopePaths: [String] = [], matchCase: Bool = false) {
        guard id != 0 else { return }
        let leaf = parent == 0 ? (name as NSString).lastPathComponent : name
        var visibility = Visibility(hidden: hidden || leaf.hasPrefix("."), package: package,
                                    trash: leaf == ".Trash" || leaf == ".Trashes")
        var depth = 0
        if parent == 0 {
            let parts = name.split(separator: "/")
            let ancestors = parts.dropLast()
            let inherited = Visibility(hidden: ancestors.contains { $0.hasPrefix(".") },
                                       package: ancestors.contains { StructuredKind.isPackage(String($0), metadata: IndexedMetadata()) },
                                       trash: ancestors.contains { $0 == ".Trash" || $0 == ".Trashes" })
            rootParents[id] = inherited
            visibility.include(inherited)
            let root = matchCase ? name : name.lowercased()
            let nearest = scopePaths.filter { IndexedVolume.contains(matchCase ? $0 : $0.lowercased(), root) }
                .map { $0.split(separator: "/").count }.max()
            if let nearest { depth = parts.count - nearest }
        }
        directories[id] = Directory(parent: parent, depth: depth, visibility: visibility)
    }

    mutating func addSize(_ size: Int64, to id: Int64) {
        guard let current = directories[id]?.size else { return }
        let (sum, overflow) = current.addingReportingOverflow(max(0, size))
        directories[id]?.size = overflow ? .max : sum
    }

    mutating func prepare(scopeFolders: Set<Int64>, cancellation: SearchCancellation?) throws {
        try cancellation?.check()
        var childrenRemaining: [Int64: Int] = [:]
        for (index, directory) in directories.values.enumerated() {
            if index % 256 == 0 { try cancellation?.check() }
            if directory.parent != 0 { childrenRemaining[directory.parent, default: 0] += 1 }
        }
        var leavesFirst: [Int64] = []
        leavesFirst.reserveCapacity(directories.count)
        for (index, id) in directories.keys.enumerated() {
            if index % 256 == 0 { try cancellation?.check() }
            if childrenRemaining[id] == nil { leavesFirst.append(id) }
        }
        var next = 0
        while next < leavesFirst.count {
            if next % 256 == 0 { try cancellation?.check() }
            let child = directories[leavesFirst[next]]!
            next += 1
            guard directories[child.parent] != nil else { continue }
            addSize(child.size, to: child.parent)
            childrenRemaining[child.parent]! -= 1
            if childrenRemaining[child.parent] == 0 { leavesFirst.append(child.parent) }
        }
        guard leavesFirst.count == directories.count else {
            throw DatabaseError.invalidQuery("The index contains a directory cycle. Rebuild the index.")
        }
        for (index, id) in leavesFirst.reversed().enumerated() {
            if index % 256 == 0 { try cancellation?.check() }
            var child = directories[id]!
            guard let parent = directories[child.parent] else { continue }
            child.depth = scopeFolders.contains(id) ? 0 : parent.depth + 1
            child.visibility.include(parent.visibility)
            directories[id] = child
        }
    }

    func size(of id: Int64) -> Int64 { directories[id]?.size ?? 0 }
    func depth(ofParent id: Int64) -> Int { directories[id]?.depth ?? 0 }
    func ancestors(of id: Int64, parent: Int64) -> Visibility {
        (parent == 0 ? rootParents[id] : directories[parent]?.visibility) ?? Visibility()
    }
}
