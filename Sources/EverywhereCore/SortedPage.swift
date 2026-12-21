struct SortedPage<Element> {
    private let offset: Int
    private let limit: Int
    let prefixLimit: Int?
    private let precedes: (Element, Element) throws -> Bool
    private var rows: [Element] = []
    private(set) var total = 0

    init(_ request: SearchRequest, cancellation: SearchCancellation?, precedes: @escaping (Element, Element) throws -> Bool) {
        offset = max(0, request.offset)
        limit = max(1, min(request.limit, 100_000))
        prefixLimit = offset <= 16_384 - limit ? offset + limit : nil
        var comparisons = 0
        self.precedes = { left, right in
            comparisons += 1
            if comparisons % 1024 == 0 { try cancellation?.check() }
            return try precedes(left, right)
        }
    }

    mutating func append(_ row: Element) throws {
        total += 1
        guard let prefixLimit, rows.count == prefixLimit else {
            rows.append(row)
            return
        }
        if total == prefixLimit + 1 {
            for index in (0..<(rows.count / 2)).reversed() {
                try siftDown(from: index)
            }
        }
        if try precedes(row, rows[0]) {
            rows[0] = row
            try siftDown(from: 0)
        }
    }

    mutating func page() throws -> ArraySlice<Element> {
        guard offset < rows.count else { return [] }
        try rows.sort(by: precedes)
        return rows.dropFirst(offset).prefix(limit)
    }

    private mutating func siftDown(from index: Int) throws {
        var parent = index
        while parent < rows.count / 2 {
            var child = parent * 2 + 1
            if child + 1 < rows.count, try precedes(rows[child], rows[child + 1]) {
                child += 1
            }
            guard try precedes(rows[parent], rows[child]) else { break }
            rows.swapAt(parent, child)
            parent = child
        }
    }
}
