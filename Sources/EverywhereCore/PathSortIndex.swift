import Foundation

final class PathSortIndex {
    struct Directory {
        let id: Int64
        let parent: Int64
        let name: String
    }

    private enum Ancestry {
        case unvisited, visiting, valid, missingParent
    }

    private struct Node {
        let parent: Int
        let name: String
        var depth = 0
        var jump = 0
        var rank = 0
        var isASCII = false
        var ancestry: Ancestry
    }

    private struct Cursor {
        let end: Int
        var depth: Int
        var leaf: String.UTF8View.Iterator
        var component: String.UTF8View.Iterator?

        init(end: Int, depth: Int, leaf: String = "") {
            self.end = end
            self.depth = depth
            self.leaf = leaf.utf8.makeIterator()
        }

        mutating func next(in index: PathSortIndex) -> UInt8? {
            guard depth <= index.nodes[end].depth else { return leaf.next() }
            if component == nil {
                let position = index.ancestor(of: end, at: depth)
                component = index.nodes[position].name.utf8.makeIterator()
            }
            if let byte = component?.next() { return byte }
            depth += 1
            component = nil
            return 47
        }
    }

    private var positions: [Int64: Int] = [:]
    private var nodes: [Node] = []
    private var prefixEnds: [Int] = []

    var storageBytes: Int {
        positions.capacity * (MemoryLayout<Int64>.stride + MemoryLayout<Int>.stride)
            + nodes.capacity * MemoryLayout<Node>.stride
            + prefixEnds.capacity * MemoryLayout<Int>.stride
            + nodes.reduce(0) { $0 + $1.name.utf8.count }
    }

    init(directories: [Directory], cancellation: SearchCancellation?) throws {
        positions.reserveCapacity(directories.count + 1)
        positions[0] = 0
        for (offset, directory) in directories.enumerated() {
            if offset % 256 == 0 { try cancellation?.check() }
            positions[directory.id] = offset + 1
        }
        nodes.reserveCapacity(directories.count + 1)
        nodes.append(Node(parent: 0, name: "", isASCII: true, ancestry: .valid))
        for (offset, directory) in directories.enumerated() {
            if offset % 256 == 0 { try cancellation?.check() }
            let parent = positions[directory.parent]
            nodes.append(Node(parent: parent ?? 0, name: directory.name,
                              ancestry: parent == nil ? .missingParent : .unvisited))
        }
        for position in nodes.indices {
            if position % 256 == 0 { try cancellation?.check() }
            try prepareAncestry(for: position, cancellation: cancellation)
        }
        var comparisons = 0
        let ordered = try nodes.indices.filter { nodes[$0].ancestry == .valid }.sorted { left, right in
            comparisons += 1
            if comparisons % 256 == 0 { try cancellation?.check() }
            let order = comparePrefixes(left, right)
            if order != .orderedSame { return order == .orderedAscending }
            if left == 0 || right == 0 { return left < right }
            return directories[left - 1].id < directories[right - 1].id
        }
        var representatives: [Int] = []
        for (offset, position) in ordered.enumerated() {
            if offset % 256 == 0 { try cancellation?.check() }
            if let previous = representatives.last, comparePrefixes(previous, position) == .orderedSame {
                nodes[position].rank = representatives.count - 1
            } else {
                nodes[position].rank = representatives.count
                representatives.append(position)
            }
        }
        prefixEnds = [Int](repeating: representatives.count - 1, count: representatives.count)
        var stack: [Int] = []
        for (rank, position) in representatives.enumerated() {
            if rank % 256 == 0 { try cancellation?.check() }
            while let previous = stack.last, !isPrefix(representatives[previous], of: position) {
                prefixEnds[previous] = rank - 1
                stack.removeLast()
            }
            stack.append(rank)
        }
        try cancellation?.check()
    }

    func compareParents(_ left: Int64, _ right: Int64) -> ComparisonResult? {
        let a = nodes[position(for: left)].rank
        let b = nodes[position(for: right)].rank
        if a == b { return .orderedSame }
        if a < b && b > prefixEnds[a] { return .orderedAscending }
        if b < a && a > prefixEnds[b] { return .orderedDescending }
        return nil
    }

    func compare(leftParent: Int64, leftName: String, rightParent: Int64, rightName: String) -> ComparisonResult {
        if let order = compareParents(leftParent, rightParent) {
            return order == .orderedSame ? leftName.compare(rightName, options: .caseInsensitive) : order
        }
        let left = position(for: leftParent)
        let right = position(for: rightParent)
        if nodes[left].isASCII && nodes[right].isASCII &&
            leftName.utf8.allSatisfy({ $0 < 128 }) && rightName.utf8.allSatisfy({ $0 < 128 }) {
            let depth = commonDepth(left, right) + 1
            return compareBytes(Cursor(end: left, depth: depth, leaf: leftName),
                                Cursor(end: right, depth: depth, leaf: rightName))
        }
        return (prefixText(left) + leftName).compare(prefixText(right) + rightName, options: .caseInsensitive)
    }

    private func position(for id: Int64) -> Int {
        guard let position = positions[id], nodes[position].ancestry == .valid else { return 0 }
        return position
    }

    private func prepareAncestry(for position: Int, cancellation: SearchCancellation?) throws {
        var pending: [Int] = []
        var current = position
        while nodes[current].ancestry == .unvisited {
            try cancellation?.check()
            nodes[current].ancestry = .visiting
            pending.append(current)
            current = nodes[current].parent
        }
        guard nodes[current].ancestry != .visiting else {
            throw DatabaseError.invalidQuery("The index contains a directory cycle. Rebuild the index.")
        }
        while let next = pending.popLast() {
            try cancellation?.check()
            let parent = nodes[next].parent
            let first = nodes[parent].jump
            let second = nodes[first].jump
            let equalSpans = nodes[parent].depth - nodes[first].depth == nodes[first].depth - nodes[second].depth
            nodes[next].jump = equalSpans ? second : parent
            nodes[next].depth = nodes[parent].depth + 1
            nodes[next].ancestry = nodes[parent].ancestry
            nodes[next].isASCII = nodes[parent].isASCII && nodes[next].name.utf8.allSatisfy { $0 < 128 }
        }
    }

    private func ancestor(of position: Int, at depth: Int) -> Int {
        var current = position
        while nodes[current].depth > depth {
            let jump = nodes[current].jump
            current = nodes[jump].depth >= depth ? jump : nodes[current].parent
        }
        return current
    }

    private func commonDepth(_ left: Int, _ right: Int) -> Int {
        let depth = min(nodes[left].depth, nodes[right].depth)
        var a = ancestor(of: left, at: depth)
        var b = ancestor(of: right, at: depth)
        while a != b {
            if nodes[a].jump == nodes[b].jump {
                a = nodes[a].parent
                b = nodes[b].parent
            } else {
                a = nodes[a].jump
                b = nodes[b].jump
            }
        }
        return nodes[a].depth
    }

    private func comparePrefixes(_ left: Int, _ right: Int) -> ComparisonResult {
        if nodes[left].isASCII && nodes[right].isASCII {
            let depth = commonDepth(left, right) + 1
            return compareBytes(Cursor(end: left, depth: depth),
                                Cursor(end: right, depth: depth))
        }
        return prefixText(left).compare(prefixText(right), options: .caseInsensitive)
    }

    private func isPrefix(_ prefix: Int, of target: Int) -> Bool {
        if nodes[prefix].isASCII && nodes[target].isASCII {
            let depth = commonDepth(prefix, target) + 1
            var left = Cursor(end: prefix, depth: depth)
            var right = Cursor(end: target, depth: depth)
            while let byte = left.next(in: self) {
                guard let other = right.next(in: self), fold(byte) == fold(other) else { return false }
            }
            return true
        }
        let text = prefixText(prefix)
        return text.isEmpty || (prefixText(target) as NSString).range(of: text, options: [.anchored, .caseInsensitive]).location != NSNotFound
    }

    private func compareBytes(_ left: Cursor, _ right: Cursor) -> ComparisonResult {
        var left = left
        var right = right
        while true {
            let a = left.next(in: self)
            let b = right.next(in: self)
            if a == nil { return b == nil ? .orderedSame : .orderedAscending }
            if b == nil { return .orderedDescending }
            let foldedA = fold(a!)
            let foldedB = fold(b!)
            if foldedA != foldedB { return foldedA < foldedB ? .orderedAscending : .orderedDescending }
        }
    }

    private func fold(_ byte: UInt8) -> UInt8 {
        byte >= 65 && byte <= 90 ? byte + 32 : byte
    }

    private func prefixText(_ position: Int) -> String {
        guard position != 0 else { return "" }
        var components = [String]()
        components.reserveCapacity(nodes[position].depth)
        var current = position
        while current != 0 {
            components.append(nodes[current].name)
            current = nodes[current].parent
        }
        return components.reversed().joined(separator: "/") + "/"
    }
}
