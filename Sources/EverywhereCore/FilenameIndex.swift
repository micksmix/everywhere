import Foundation
import SQLite3
import os

final class FilenameIndex {
    struct Row {
        let id: Int64
        let parent: Int64
        let size: Int64
        let modified: Double
        let nameOffset: Int
        let nameLength: Int32
        let isDirectory: Bool
        let isASCII: Bool
        let mask: UInt64
    }

    private(set) var rows: [Row] = []
    private var names: [UInt8] = []
    private var idOrder: [UInt32] = []
    private struct Ordering: Hashable {
        let key: SortKey
        let ascending: Bool
    }
    private var sortOrders: [Ordering: [UInt32]] = [:]
    private var nameRunEnds: [Ordering: [UInt32]] = [:]
    private var recentOrders: [Ordering] = []
    private enum CandidateQuery: Equatable {
        case name(ParsedQuery)
        case regex(String, ParsedQuery?)
    }
    private var previousRequest: SearchRequest?
    private var previousQuery: CandidateQuery?
    private var previousFilters: [[FilterQuery.Filter]]?
    private var previousTerms: [String]?
    private var previousMatches: [UInt32] = []
    private var previousOrdering: Ordering?
    private var folderScopes: [FolderScope.Key: FolderScope] = [:]
    private var recentScopes: [FolderScope.Key] = []
    private var directoryParents: [Int64: Int64]?
    private var repeatedNames = false
    private var deadRows = 0
    private var unusedNameBytes = 0

    var needsCompaction: Bool {
        deadRows > max(1024, rows.count / 10) || unusedNameBytes > max(65536, names.count / 4)
    }

    var statistics: SearchCacheStatistics {
        let scopeBytes = (directoryParents?.capacity ?? 0) * MemoryLayout<Int64>.stride * 2
            + folderScopes.reduce(0) { $0 + $1.value.storageBytes + $1.key.paths.reduce(0) { $0 + $1.utf8.count } }
        return SearchCacheStatistics(itemCount: rows.count - deadRows,
                              storageBytes: rows.capacity * MemoryLayout<Row>.stride + names.capacity + (idOrder.capacity + previousMatches.capacity) * MemoryLayout<UInt32>.stride + scopeBytes,
                              sortBytes: (sortOrders.values.reduce(0) { $0 + $1.capacity } + nameRunEnds.values.reduce(0) { $0 + $1.capacity }) * MemoryLayout<UInt32>.stride,
                              sortCount: sortOrders.count)
    }

    init(connection: OpaquePointer, step: (OpaquePointer) throws -> Int32) throws {
        let sizingSQL = "SELECT count(*), coalesce(sum(length(CAST(name AS BLOB))), 0) FROM entries WHERE name != ''"
        var sizing: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sizingSQL, -1, &sizing, nil) == SQLITE_OK, let sizing else {
            throw DatabaseError.sql(String(cString: sqlite3_errmsg(connection)), sql: sizingSQL)
        }
        defer { sqlite3_finalize(sizing) }
        _ = try step(sizing)
        let count = Int(sqlite3_column_int64(sizing, 0))
        guard count < Int(UInt32.max) else { throw DatabaseError.invalidQuery("Filename cache exceeds its capacity. Disable the memory cache to search this index.") }
        rows.reserveCapacity(count + max(1024, count / 20))
        let nameBytes = Int(sqlite3_column_int64(sizing, 1))
        names.reserveCapacity(nameBytes + max(4096, nameBytes / 20))
        let sql = "SELECT id, parent, name, is_dir, size, modified FROM entries WHERE name != '' ORDER BY id"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw DatabaseError.sql(String(cString: sqlite3_errmsg(connection)), sql: sql)
        }
        defer { sqlite3_finalize(statement) }
        var nameLocations: [UInt64: Int] = [:]
        var duplicates = 0
        while try step(statement) == SQLITE_ROW {
            guard let text = sqlite3_column_text(statement, 2) else { continue }
            let length = sqlite3_column_bytes(statement, 2)
            let bytes = UnsafeBufferPointer(start: text, count: Int(length))
            let hash = bytes.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
            var nameOffset = names.count
            if let location = nameLocations[hash], rows[location].nameLength == length,
               names[rows[location].nameOffset..<(rows[location].nameOffset + Int(length))].elementsEqual(bytes) {
                nameOffset = rows[location].nameOffset
                duplicates += 1
            } else {
                nameLocations[hash] = rows.count
                names.append(contentsOf: bytes)
            }
            rows.append(Row(id: sqlite3_column_int64(statement, 0), parent: sqlite3_column_int64(statement, 1),
                            size: sqlite3_column_int64(statement, 4), modified: Double(sqlite3_column_int64(statement, 5)),
                            nameOffset: nameOffset, nameLength: length,
                            isDirectory: sqlite3_column_int(statement, 3) != 0, isASCII: bytes.allSatisfy { $0 < 128 }, mask: NameQuery.characterMask(bytes)))
        }
        repeatedNames = duplicates > rows.count / 2
        if duplicates > 0 { names = names.withUnsafeBufferPointer { Array($0) } }
        idOrder = rows.indices.map { UInt32($0) }
    }

    func name(for row: Row) -> String {
        String(decoding: names[row.nameOffset..<(row.nameOffset + Int(row.nameLength))], as: UTF8.self)
    }

    func pathDirectories(roots: [PathSortIndex.Directory], cancellation: SearchCancellation?) throws -> [PathSortIndex.Directory] {
        var directories = roots
        for (offset, index) in idOrder.enumerated() {
            if offset % 1024 == 0 { try cancellation?.check() }
            let row = rows[index]
            if row.isDirectory && row.parent != 0 {
                directories.append(PathSortIndex.Directory(id: row.id, parent: row.parent, name: name(for: row)))
            }
        }
        return directories
    }

    func prepareSort(key: SortKey, ascending: Bool, cancellation: SearchCancellation?, pathIndex: () throws -> PathSortIndex) throws {
        let ordering = Ordering(key: key, ascending: ascending)
        if sortOrders[ordering] != nil { return }
        let sorted: [UInt32]
        if key == .size, idOrder.count >= 4096, let byName = sortOrders[Ordering(key: .name, ascending: true)] {
            sorted = try stableSizeOrder(byName, ascending: ascending, cancellation: cancellation)
        } else {
            sorted = try sortedIndices(idOrder, ordering: ordering, cancellation: cancellation, pathIndex: pathIndex)
        }
        let runs = ordering.key == .name ? try repeatedNameRunEnds(in: sorted, cancellation: cancellation) : nil
        if recentOrders.count == 3, let oldest = recentOrders.first {
            sortOrders[oldest] = nil
            nameRunEnds[oldest] = nil
            recentOrders.removeFirst()
        }
        recentOrders.append(ordering)
        sortOrders[ordering] = sorted
        nameRunEnds[ordering] = runs
    }

    private func stableSizeOrder(_ byName: [UInt32], ascending: Bool, cancellation: SearchCancellation?) throws -> [UInt32] {
        let signBit = UInt64(1) << 63
        let flip = ascending ? signBit : ~signBit
        var order = byName
        var scratch = [UInt32](repeating: 0, count: order.count)
        for shift in stride(from: 0, to: 64, by: 8) {
            func digit(_ index: UInt32) -> Int {
                Int(((UInt64(bitPattern: rows[index].size) ^ flip) >> shift) & 255)
            }
            var offsets = [Int](repeating: 0, count: 256)
            for (position, index) in idOrder.enumerated() {
                if position % 1024 == 0 { try cancellation?.check() }
                offsets[digit(index)] += 1
            }
            if offsets.contains(order.count) { continue }
            var start = 0
            for bucket in offsets.indices {
                let count = offsets[bucket]
                offsets[bucket] = start
                start += count
            }
            for (position, index) in order.enumerated() {
                if position % 1024 == 0 { try cancellation?.check() }
                let bucket = digit(index)
                scratch[offsets[bucket]] = index
                offsets[bucket] += 1
            }
            swap(&order, &scratch)
        }
        return order
    }

    private func repeatedNameRunEnds(in order: [UInt32], cancellation: SearchCancellation?) throws -> [UInt32]? {
        guard repeatedNames, !order.isEmpty else { return nil }
        let maximumRuns = order.count / 8
        var ends: [UInt32] = []
        var previousOffset = rows[order[0]].nameOffset
        for position in order.indices {
            if position % 1024 == 0 { try cancellation?.check() }
            let offset = rows[order[position]].nameOffset
            if offset != previousOffset {
                guard ends.count < maximumRuns else { return nil }
                ends.append(UInt32(position))
                previousOffset = offset
            }
        }
        guard ends.count < maximumRuns else { return nil }
        ends.append(UInt32(order.count))
        return ends
    }

    private func selectNameRuns(request: SearchRequest, filters: RowFilterMatcher? = nil, cancellation: SearchCancellation?,
                                matchesName: (Row, UnsafeBufferPointer<UInt8>) -> Bool) throws -> (matches: [UInt32], ordering: Ordering)? {
        let requested = Ordering(key: request.sortKey, ascending: request.ascending)
        let available = [requested, Ordering(key: .name, ascending: true), Ordering(key: .name, ascending: false)]
        guard let ordering = available.first(where: { nameRunEnds[$0] != nil }),
              let ends = nameRunEnds[ordering], let order = sortOrders[ordering] else { return nil }
        recentOrders.removeAll { $0 == ordering }
        recentOrders.append(ordering)
        let acceptsWholeRun = filters == nil && request.kind == .all
        var matches: [UInt32] = []
        var nameMatches: [Int: Bool] = [:]
        try names.withUnsafeBufferPointer { bytes in
            var start = 0
            for (run, endValue) in ends.enumerated() {
                if run % 256 == 0 { try cancellation?.check() }
                let end = Int(endValue)
                defer { start = end }
                let representative = rows[order[start]]
                guard request.includeHidden || bytes[representative.nameOffset] != 46 else { continue }
                var matched = nameMatches[representative.nameOffset]
                if matched == false { continue }
                func nameMatchesRun() -> Bool {
                    if let matched { return matched }
                    let name = UnsafeBufferPointer(start: bytes.baseAddress!.advanced(by: representative.nameOffset), count: Int(representative.nameLength))
                    let found = matchesName(representative, name)
                    matched = found
                    nameMatches[representative.nameOffset] = found
                    return found
                }
                if acceptsWholeRun {
                    if nameMatchesRun() { matches.append(contentsOf: order[start..<end]) }
                    continue
                }
                for position in start..<end {
                    if (position - start) % 256 == 0 { try cancellation?.check() }
                    let index = order[position]
                    let row = rows[index]
                    guard request.kind != .files || !row.isDirectory,
                          request.kind != .folders || row.isDirectory else { continue }
                    if let filters, !filters.matches(row, bytes: bytes) { continue }
                    guard nameMatchesRun() else { break }
                    matches.append(index)
                }
            }
        }
        return (matches, ordering)
    }

    func folderScope(for key: FolderScope.Key, cancellation: SearchCancellation?, load: () throws -> FolderScope) throws -> FolderScope {
        if let cached = folderScopes[key] {
            recentScopes.removeAll { $0 == key }
            recentScopes.append(key)
            return cached
        }
        let roots = try load()
        let scope = key.recursive ? try recursiveScope(roots, cancellation: cancellation) : roots
        try cancellation?.check()
        if recentScopes.count == 3, let oldest = recentScopes.first {
            folderScopes[oldest] = nil
            recentScopes.removeFirst()
        }
        folderScopes[key] = scope
        recentScopes.append(key)
        return scope
    }

    private func recursiveScope(_ roots: FolderScope, cancellation: SearchCancellation?) throws -> FolderScope {
        guard !roots.parents.isEmpty || !roots.included.isEmpty else { return roots }
        if directoryParents == nil {
            var parents: [Int64: Int64] = [:]
            for (offset, index) in idOrder.enumerated() {
                if offset % 1024 == 0 { try cancellation?.check() }
                let row = rows[index]
                if row.isDirectory { parents[row.id] = row.parent }
            }
            try cancellation?.check()
            directoryParents = parents
        }
        guard let directoryParents else { return roots }
        var parents = roots.parents.union(roots.included)
        var excluded = Set<Int64>()
        for (offset, id) in directoryParents.keys.enumerated() {
            if offset % 256 == 0 { try cancellation?.check() }
            if parents.contains(id) || excluded.contains(id) { continue }
            var trail = Set<Int64>()
            var current = id
            while !parents.contains(current), !excluded.contains(current), let parent = directoryParents[current] {
                if trail.count % 256 == 0 { try cancellation?.check() }
                guard trail.insert(current).inserted else { break }
                current = parent
            }
            if parents.contains(current) { parents.formUnion(trail) }
            else { excluded.formUnion(trail) }
        }
        return FolderScope(parents: parents, included: roots.included)
    }

    private func matchingNames(in candidates: [UInt32], query: NameQuery, request: SearchRequest,
                               cancellation: SearchCancellation?) throws -> [UInt32] {
        let rows = self.rows
        let names = self.names
        let repeatedNames = self.repeatedNames
        let literal = query.singleLiteral
        @Sendable func scan(_ range: Range<Int>) -> [UInt32] {
            var matches: [UInt32] = []
            var nameMatches: [Int: Bool] = [:]
            names.withUnsafeBufferPointer { bytes in
                for position in range {
                    if position % 256 == 0 && cancellation?.isCancelled == true { break }
                    let index = candidates[position]
                    let row = rows[index]
                    guard request.includeHidden || bytes[row.nameOffset] != 46,
                          request.kind != .files || !row.isDirectory,
                          request.kind != .folders || row.isDirectory else { continue }
                    if row.isASCII {
                        if let literal {
                            if let matched = literal.matchesASCII(mask: row.mask) {
                                if matched { matches.append(index) }
                                continue
                            }
                        } else if !query.mayMatch(mask: row.mask) { continue }
                    }
                    let memoize = repeatedNames && (literal == nil || !row.isASCII)
                    if memoize, let matched = nameMatches[row.nameOffset] {
                        if matched { matches.append(index) }
                        continue
                    }
                    let name = UnsafeBufferPointer(start: bytes.baseAddress! + row.nameOffset, count: Int(row.nameLength))
                    let matched = literal?.matches(name, isASCII: row.isASCII) ?? query.matches(bytes: name, isASCII: row.isASCII)
                    if memoize { nameMatches[row.nameOffset] = matched }
                    if matched { matches.append(index) }
                }
            }
            return matches
        }

        let minimumBatchSize = 4096
        guard literal != nil, candidates.count >= 2 * minimumBatchSize else {
            let matches = scan(candidates.indices)
            try cancellation?.check()
            return matches
        }
        let workers = min(4, ProcessInfo.processInfo.activeProcessorCount, candidates.count / minimumBatchSize)
        let batches = OSAllocatedUnfairLock(initialState: [[UInt32]](repeating: [], count: workers))
        DispatchQueue.concurrentPerform(iterations: workers) { worker in
            let start = candidates.count * worker / workers
            let end = candidates.count * (worker + 1) / workers
            let matches = scan(start..<end)
            batches.withLock { $0[worker] = matches }
        }
        try cancellation?.check()
        let results = batches.withLock { $0 }
        var matches: [UInt32] = []
        matches.reserveCapacity(results.reduce(0) { $0 + $1.count })
        for batch in results {
            try cancellation?.check()
            matches.append(contentsOf: batch)
        }
        return matches
    }

    func select(request: SearchRequest, cancellation: SearchCancellation?, filteredGroups: [FilterQuery.Group]? = nil,
                folderFilters: [[FolderScope.Filter]] = [], parsedQuery: ParsedQuery? = nil,
                structured: StructuredQuery? = nil,
                pathIndex: () throws -> PathSortIndex) throws -> (rows: [(Row, String)], total: Int) {
        let parsed = filteredGroups.map { ParsedQuery(groups: $0.map { ParsedGroup(terms: $0.terms) }) } ?? parsedQuery ?? SearchQueryParser.parse(request.text)
        let nameGroups = parsed.groups.reduce(into: [ParsedGroup]()) { groups, group in
            if !groups.contains(group) { groups.append(group) }
        }
        let query = NameQuery(request, parsed: ParsedQuery(groups: nameGroups))
        let filters = filteredGroups?.map(\.filters)
        var reuse = false
        var identical = false
        if canReuseCandidates(for: request, filters: filters) {
            identical = previousQuery == .name(parsed)
            if identical {
                reuse = true
            } else if let old = previousTerms, let new = query.literalTerms {
                reuse = old.allSatisfy { term in new.contains { $0.contains(term) } }
            }
        }
        let ordering = Ordering(key: request.sortKey, ascending: request.ascending)
        if reuse, !identical, query.literalTerms?.count == 1, previousOrdering != nil,
           sortOrders[ordering] != nil, previousMatches.count > idOrder.count / 4 {
            reuse = false
        }
        var matches: [UInt32] = []
        var scannedOrdering: Ordering?
        if request.sortEmptyResults, parsed.isEmpty, filteredGroups == nil, request.kind == .all,
           request.includeHidden, !identical || previousOrdering != ordering {
            matches = idOrder
            reuse = false
        } else if identical {
            matches = previousMatches
        } else if parsed.isEmpty, filteredGroups != nil, request.kind == .all, request.includeHidden {
            matches = idOrder
            reuse = false
        } else if !reuse, let selected = try selectNameRuns(request: request, cancellation: cancellation, matchesName: { row, name in
            (!row.isASCII || query.mayMatch(mask: row.mask)) && query.matches(bytes: name, isASCII: row.isASCII)
        }) {
            matches = selected.matches
            scannedOrdering = selected.ordering
        } else {
            matches = try matchingNames(in: reuse ? previousMatches : idOrder, query: query, request: request, cancellation: cancellation)
        }
        if !identical, let filteredGroups {
            matches = try applyingFilters(matches, groups: filteredGroups, folderFilters: folderFilters, request: request,
                                          namesAlreadyMatched: true, cancellation: cancellation, structured: structured)
        }
        let alreadySorted = scannedOrdering == ordering || (reuse && previousOrdering == ordering)
        let earlyPage = alreadySorted ? nil : try boundedPage(matches, request: request, ordering: ordering, cancellation: cancellation)
        if earlyPage == nil {
            matches = try applyingOrder(matches, ordering: ordering, alreadySorted: alreadySorted, cancellation: cancellation, pathIndex: pathIndex)
        }
        try cancellation?.check()
        previousOrdering = earlyPage == nil ? ordering : nil
        previousRequest = request
        previousQuery = .name(parsed)
        previousFilters = filters
        previousTerms = query.literalTerms
        previousMatches = matches
        let page = earlyPage ?? matches.dropFirst(max(0, request.offset)).prefix(max(1, min(request.limit, 100_000)))
        return (page.map { (rows[$0], name(for: rows[$0])) }, matches.count)
    }

    func selectRegex(request: SearchRequest, cancellation: SearchCancellation?, filteredGroups: [FilterQuery.Group]? = nil,
                     folderFilters: [[FolderScope.Filter]] = [],
                     literal: String?, pathIndex: () throws -> PathSortIndex, matchesRegex: (String) -> Bool) throws -> (rows: [(Row, String)], total: Int) {
        let parsed = filteredGroups.map { ParsedQuery(groups: $0.map { ParsedGroup(terms: $0.terms) }) }
        let query = CandidateQuery.regex(request.text, parsed)
        let filters = filteredGroups?.map(\.filters)
        let identical = canReuseCandidates(for: request, filters: filters) && previousQuery == query
        var matches: [UInt32] = []
        var scannedOrdering: Ordering?
        if identical {
            matches = previousMatches
        } else {
            let prefilter = literal.map { NameQuery(literal: $0, matchCase: request.matchCase) }
            let rowFilters = filteredGroups.map { RowFilterMatcher(groups: $0, folderFilters: folderFilters, request: request, namesAlreadyMatched: false) }
            if let selected = try selectNameRuns(request: request, filters: rowFilters, cancellation: cancellation, matchesName: { row, name in
                if row.isASCII, let prefilter, !prefilter.mayMatch(mask: row.mask) || !prefilter.matches(bytes: name, isASCII: true) { return false }
                return matchesRegex(String(decoding: name, as: UTF8.self))
            }) {
                matches = selected.matches
                scannedOrdering = selected.ordering
            } else {
                var nameMatches: [Int: Bool] = [:]
                try names.withUnsafeBufferPointer { bytes in
                    for (offset, index) in idOrder.enumerated() {
                        if offset % 256 == 0 { try cancellation?.check() }
                        let row = rows[index]
                        guard request.includeHidden || bytes[row.nameOffset] != 46,
                              request.kind != .files || !row.isDirectory,
                              request.kind != .folders || row.isDirectory else { continue }
                        if row.isASCII, let prefilter, !prefilter.mayMatch(mask: row.mask) { continue }
                        let cachedMatch = repeatedNames ? nameMatches[row.nameOffset] : nil
                        if cachedMatch == false { continue }
                        let nameBytes = UnsafeBufferPointer(start: bytes.baseAddress!.advanced(by: row.nameOffset), count: Int(row.nameLength))
                        if cachedMatch == nil, row.isASCII, let prefilter, !prefilter.matches(bytes: nameBytes, isASCII: true) {
                            if repeatedNames { nameMatches[row.nameOffset] = false }
                            continue
                        }
                        if let rowFilters, !rowFilters.matches(row, bytes: bytes) { continue }
                        if cachedMatch == true {
                            matches.append(index)
                            continue
                        }
                        let matched = matchesRegex(String(decoding: nameBytes, as: UTF8.self))
                        if repeatedNames { nameMatches[row.nameOffset] = matched }
                        if matched { matches.append(index) }
                    }
                }
            }
        }
        let ordering = Ordering(key: request.sortKey, ascending: request.ascending)
        let alreadySorted = scannedOrdering == ordering || (identical && previousOrdering == ordering)
        matches = try applyingOrder(matches, ordering: ordering, alreadySorted: alreadySorted, cancellation: cancellation, pathIndex: pathIndex)
        try cancellation?.check()
        previousRequest = request
        previousQuery = query
        previousOrdering = ordering
        previousFilters = filters
        previousTerms = nil
        previousMatches = matches
        let page = matches.dropFirst(max(0, request.offset)).prefix(max(1, min(request.limit, 100_000)))
        return (page.map { (rows[$0], name(for: rows[$0])) }, matches.count)
    }

    private func canReuseCandidates(for request: SearchRequest, filters: [[FilterQuery.Filter]]?) -> Bool {
        guard let previous = previousRequest else { return false }
        return (previous.structured == nil) == (request.structured == nil) &&
            previousFilters == filters && previous.scope == request.scope && previous.kind == request.kind
            && previous.includeHidden == request.includeHidden && previous.matchCase == request.matchCase
            && previous.wholeWord == request.wholeWord && previous.matchPath == request.matchPath
            && previous.useRegex == request.useRegex
    }

    private struct RowFilterMatcher {
        let groups: [FilterQuery.Group]
        let folderFilters: [[FolderScope.Filter]]
        let queries: [NameQuery]
        let namesMatchEveryGroup: Bool

        init(groups: [FilterQuery.Group], folderFilters: [[FolderScope.Filter]], request: SearchRequest, namesAlreadyMatched: Bool) {
            self.groups = groups
            self.folderFilters = folderFilters
            queries = groups.map { NameQuery(request, parsed: ParsedQuery(groups: [ParsedGroup(terms: $0.terms)])) }
            namesMatchEveryGroup = namesAlreadyMatched && groups.allSatisfy { $0.terms == groups.first?.terms }
        }

        private func fileExtension(_ row: Row, bytes: UnsafeBufferPointer<UInt8>) -> String {
            let name = bytes[row.nameOffset..<(row.nameOffset + Int(row.nameLength))]
            let period = UInt8(ascii: ".")
            if row.isASCII && row.parent != 0 && name.first != period {
                guard let dot = name.lastIndex(of: period) else { return "" }
                let suffix = name[(dot + 1)...]
                if suffix.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) {
                    return String(decoding: suffix, as: UTF8.self).lowercased()
                }
            }
            return (String(decoding: name, as: UTF8.self) as NSString).pathExtension.lowercased()
        }

        func matches(_ row: Row, bytes: UnsafeBufferPointer<UInt8>) -> Bool {
            var suffix: String?
            for (groupIndex, group) in groups.enumerated() {
                guard folderFilters.isEmpty || folderFilters[groupIndex].allSatisfy({ $0.matches(id: row.id, parent: row.parent) }) else { continue }
                guard group.filters.allSatisfy({ filter in
                    if case .extensions(let extensions) = filter.predicate {
                        guard !row.isDirectory else { return filter.negated }
                        let value = suffix ?? fileExtension(row, bytes: bytes)
                        suffix = value
                        return extensions.contains(value) != filter.negated
                    }
                    return filter.matches(name: "", isDirectory: row.isDirectory, size: row.size, modified: row.modified)
                }) else { continue }
                if !group.terms.isEmpty && !namesMatchEveryGroup {
                    let query = queries[groupIndex]
                    if row.isASCII && !query.mayMatch(mask: row.mask) { continue }
                    let nameBytes = UnsafeBufferPointer(start: bytes.baseAddress!.advanced(by: row.nameOffset), count: Int(row.nameLength))
                    guard query.matches(bytes: nameBytes, isASCII: row.isASCII) else { continue }
                }
                return true
            }
            return false
        }
    }

    private func applyingFilters(_ matches: [UInt32], groups: [FilterQuery.Group], folderFilters: [[FolderScope.Filter]],
                                 request: SearchRequest, namesAlreadyMatched: Bool, cancellation: SearchCancellation?,
                                 structured: StructuredQuery?) throws -> [UInt32] {
        let matcher = RowFilterMatcher(groups: groups, folderFilters: folderFilters, request: request, namesAlreadyMatched: namesAlreadyMatched)
        var filtered: [UInt32] = []
        try names.withUnsafeBufferPointer { bytes in
            for (offset, index) in matches.enumerated() {
                if offset % 256 == 0 { try cancellation?.check() }
                let row = rows[index]
                if row.parent == 0, let structured, !structured.matchesRootName(name(for: row)) { continue }
                if matcher.matches(row, bytes: bytes) { filtered.append(index) }
            }
        }
        return filtered
    }

    private func boundedPage(_ matches: [UInt32], request: SearchRequest, ordering: Ordering,
                             cancellation: SearchCancellation?) throws -> ArraySlice<UInt32>? {
        guard ordering.key == .name || ordering.key == .size,
              sortOrders[ordering] == nil, matches.count >= 4096 else { return nil }
        var selected = SortedPage<UInt32>(request, cancellation: cancellation) {
            self.less($0, $1, ordering: ordering, paths: nil)
        }
        guard let prefixLimit = selected.prefixLimit, prefixLimit < matches.count / 2 else { return nil }
        for (position, index) in matches.enumerated() {
            if position % 256 == 0 { try cancellation?.check() }
            try selected.append(index)
        }
        return try selected.page()
    }

    private func applyingOrder(_ matches: [UInt32], ordering: Ordering, alreadySorted: Bool, cancellation: SearchCancellation?,
                               pathIndex: () throws -> PathSortIndex) throws -> [UInt32] {
        if alreadySorted || matches.count < 2 { return matches }
        if matches.count <= max(64, idOrder.count / 128), ordering.key != .path || sortOrders[ordering] == nil {
            return try sortedIndices(matches, ordering: ordering, cancellation: cancellation, pathIndex: pathIndex)
        }
        if sortOrders[ordering] == nil && matches.count >= max(1024, (rows.count - deadRows) / 4) {
            try prepareSort(key: ordering.key, ascending: ordering.ascending, cancellation: cancellation, pathIndex: pathIndex)
        }
        if let order = sortOrders[ordering] {
            recentOrders.removeAll { $0 == ordering }
            recentOrders.append(ordering)
            if matches.count == idOrder.count { return order }
            var flags = [UInt64](repeating: 0, count: (rows.count + 63) / 64)
            for (offset, index) in matches.enumerated() {
                if offset % 1024 == 0 { try cancellation?.check() }
                flags[index / 64] |= UInt64(1) << (index % 64)
            }
            var ordered: [UInt32] = []
            ordered.reserveCapacity(matches.count)
            for (offset, index) in order.enumerated() {
                if offset % 1024 == 0 { try cancellation?.check() }
                if flags[index / 64] & (UInt64(1) << (index % 64)) != 0 { ordered.append(index) }
            }
            return ordered
        }
        return try sortedIndices(matches, ordering: ordering, cancellation: cancellation, pathIndex: pathIndex)
    }

    func apply(changedIDs: Set<Int64>, replacements: [Int64: IndexRow], cancellation: SearchCancellation?,
               pathIndex: () throws -> PathSortIndex) throws {
        guard !changedIDs.isEmpty else { return }
        previousRequest = nil
        previousQuery = nil
        previousFilters = nil
        previousTerms = nil
        previousMatches = []
        previousOrdering = nil
        let positions = Dictionary(uniqueKeysWithValues: changedIDs.compactMap { id in position(for: id).map { (id, $0) } })
        var idsChanged = false
        var namesChanged = false
        var pathsChanged = false
        var sizesChanged = false
        var kindsChanged = false
        var modifiedDatesChanged = false
        var directoriesChanged = false
        for (offset, id) in changedIDs.enumerated() {
            if offset % 256 == 0 { try cancellation?.check() }
            let old = positions[id].map { rows[$0] }
            let replacement = replacements[id]
            let addedOrRemoved = old == nil || replacement == nil || replacement?.name.isEmpty == true
            let sameName: Bool
            if let old, let replacement {
                sameName = names[old.nameOffset..<(old.nameOffset + Int(old.nameLength))].elementsEqual(replacement.name.utf8)
            } else {
                sameName = false
            }
            let sameParent = old?.parent == replacement?.parent
            idsChanged = idsChanged || addedOrRemoved
            namesChanged = namesChanged || addedOrRemoved || !sameName
            pathsChanged = pathsChanged || addedOrRemoved || !sameName || !sameParent
            sizesChanged = sizesChanged || old?.size != replacement?.size
            kindsChanged = kindsChanged || old?.isDirectory != replacement?.isDir
            modifiedDatesChanged = modifiedDatesChanged || old?.modified != replacement?.modified
            if old == nil && replacement == nil { directoriesChanged = true }
            if old?.isDirectory == true || replacement?.isDir == true {
                directoriesChanged = directoriesChanged || addedOrRemoved || !sameName || !sameParent || old?.isDirectory != replacement?.isDir
            }
        }
        if directoriesChanged {
            folderScopes.removeAll()
            recentScopes.removeAll()
            directoryParents = nil
            for ordering in recentOrders where ordering.key == .path { sortOrders[ordering] = nil }
            recentOrders.removeAll { $0.key == .path }
        }
        var live: [UInt32] = []
        for (offset, id) in changedIDs.enumerated() {
            if offset % 256 == 0 { try cancellation?.check() }
            let existing = positions[id]
            guard let replacement = replacements[id], !replacement.name.isEmpty else {
                if let existing {
                    let old = rows[existing]
                    unusedNameBytes += Int(old.nameLength)
                    rows[existing] = Row(id: 0, parent: old.parent, size: 0, modified: 0,
                                         nameOffset: old.nameOffset, nameLength: old.nameLength,
                                         isDirectory: old.isDirectory, isASCII: old.isASCII, mask: old.mask)
                    deadRows += 1
                }
                continue
            }
            let bytes = Array(replacement.name.utf8)
            let nameOffset: Int
            if let existing, names[rows[existing].nameOffset..<(rows[existing].nameOffset + Int(rows[existing].nameLength))].elementsEqual(bytes) {
                nameOffset = rows[existing].nameOffset
            } else {
                if let existing { unusedNameBytes += Int(rows[existing].nameLength) }
                nameOffset = names.count
                names.append(contentsOf: bytes)
            }
            let row = Row(id: id, parent: replacement.parent, size: replacement.size, modified: replacement.modified,
                          nameOffset: nameOffset, nameLength: Int32(bytes.count), isDirectory: replacement.isDir,
                          isASCII: bytes.allSatisfy { $0 < 128 }, mask: NameQuery.characterMask(bytes))
            if let existing {
                rows[existing] = row
                live.append(existing)
            } else {
                guard let index = UInt32(exactly: rows.count), index < UInt32.max else { throw DatabaseError.invalidQuery("Filename cache exceeds its capacity. Disable the memory cache to search this index.") }
                live.append(index)
                rows.append(row)
            }
        }
        var touched: [UInt64] = []
        func retainingUnchanged(_ order: [UInt32]) throws -> [UInt32] {
            guard !positions.isEmpty else { return order }
            if touched.isEmpty {
                touched = [UInt64](repeating: 0, count: (rows.count + 63) / 64)
                for (offset, index) in positions.values.enumerated() {
                    if offset % 1024 == 0 { try cancellation?.check() }
                    touched[index / 64] |= UInt64(1) << (index % 64)
                }
            }
            var retained: [UInt32] = []
            retained.reserveCapacity(order.count - positions.count)
            for (offset, index) in order.enumerated() {
                if offset % 1024 == 0 { try cancellation?.check() }
                if touched[index / 64] & (UInt64(1) << (index % 64)) == 0 { retained.append(index) }
            }
            return retained
        }
        if idsChanged {
            let sorted = live.sorted { rows[$0].id < rows[$1].id }
            try cancellation?.check()
            if positions.isEmpty, let first = sorted.first, let last = idOrder.last, rows[last].id < rows[first].id {
                idOrder.append(contentsOf: sorted)
            } else {
                idOrder = try merged(retainingUnchanged(idOrder), sorted, cancellation: cancellation) { rows[$0].id < rows[$1].id }
            }
        }
        for ordering in recentOrders {
            let orderChanged: Bool
            switch ordering.key {
            case .path: orderChanged = pathsChanged
            case .name: orderChanged = namesChanged
            case .size: orderChanged = namesChanged || sizesChanged
            case .kind: orderChanged = namesChanged || kindsChanged
            case .modified: orderChanged = namesChanged || modifiedDatesChanged
            }
            guard orderChanged else { continue }
            guard let previous = sortOrders[ordering] else { continue }
            let retained = try retainingUnchanged(previous)
            let sorted = try sortedIndices(live, ordering: ordering, cancellation: cancellation, pathIndex: pathIndex, reuseNameOrder: false)
            let paths = ordering.key == .path ? try pathIndex() : nil
            let order = try merged(retained, sorted, cancellation: cancellation) { less($0, $1, ordering: ordering, paths: paths) }
            let runs = ordering.key == .name ? try repeatedNameRunEnds(in: order, cancellation: cancellation) : nil
            sortOrders[ordering] = order
            nameRunEnds[ordering] = runs
        }
    }

    private func position(for id: Int64) -> UInt32? {
        var lower = 0
        var upper = idOrder.count
        while lower < upper {
            let middle = (lower + upper) / 2
            let candidate = rows[idOrder[middle]].id
            if candidate < id { lower = middle + 1 } else { upper = middle }
        }
        guard lower < idOrder.count, rows[idOrder[lower]].id == id else { return nil }
        return idOrder[lower]
    }

    private func sortedIndices(_ indices: [UInt32], ordering: Ordering, cancellation: SearchCancellation?,
                               pathIndex: () throws -> PathSortIndex, reuseNameOrder: Bool = true) throws -> [UInt32] {
        if ordering.key == .path && indices.count >= 1024 {
            return try sortedPathIndices(indices, ascending: ordering.ascending, cancellation: cancellation, pathIndex: pathIndex, reuseNameOrder: reuseNameOrder)
        }
        let sameParent = ordering.key == .path && (indices.first.map { first in indices.allSatisfy { rows[$0].parent == rows[first].parent } } ?? true)
        let paths = ordering.key == .path && !sameParent ? try pathIndex() : nil
        var comparisons = 0
        return try indices.sorted {
            comparisons += 1
            if comparisons % 1024 == 0 { try cancellation?.check() }
            return less($0, $1, ordering: ordering, paths: paths)
        }
    }

    private func sortedPathIndices(_ indices: [UInt32], ascending: Bool, cancellation: SearchCancellation?,
                                   pathIndex: () throws -> PathSortIndex, reuseNameOrder: Bool) throws -> [UInt32] {
        var byParent: [Int64: [UInt32]] = [:]
        let nameOrder = sortOrders[Ordering(key: .name, ascending: true)]
        let reuseNames = reuseNameOrder && nameOrder != nil && indices.count >= idOrder.count / 4
        if reuseNames {
            var flags: [UInt64] = []
            if indices.count != idOrder.count {
                flags = [UInt64](repeating: 0, count: (rows.count + 63) / 64)
                for (offset, index) in indices.enumerated() {
                    if offset % 1024 == 0 { try cancellation?.check() }
                    flags[Int(index / 64)] |= UInt64(1) << (index % 64)
                }
            }
            for (offset, index) in nameOrder!.enumerated() {
                if offset % 1024 == 0 { try cancellation?.check() }
                if flags.isEmpty || flags[Int(index / 64)] & (UInt64(1) << (index % 64)) != 0 {
                    byParent[rows[index].parent, default: []].append(index)
                }
            }
        } else {
            for (offset, index) in indices.enumerated() {
                if offset % 1024 == 0 { try cancellation?.check() }
                byParent[rows[index].parent, default: []].append(index)
            }
        }
        let nameOrdering = Ordering(key: .name, ascending: ascending)
        var comparisons = 0
        var groups: [[UInt32]] = []
        for var group in byParent.values {
            try cancellation?.check()
            if !reuseNames {
                try group.sort { left, right in
                    comparisons += 1
                    if comparisons % 1024 == 0 { try cancellation?.check() }
                    return less(left, right, ordering: nameOrdering, paths: nil)
                }
            } else if !ascending {
                group.reverse()
                var start = 0
                while start < group.count {
                    if start % 1024 == 0 { try cancellation?.check() }
                    var end = start + 1
                    while end < group.count && compareNames(rows[group[start]], rows[group[end]]) == .orderedSame {
                        if end % 1024 == 0 { try cancellation?.check() }
                        end += 1
                    }
                    group[start..<end].reverse()
                    start = end
                }
            }
            groups.append(group)
        }
        byParent.removeAll()
        if groups.count == 1 { return groups[0] }
        let paths = try pathIndex()
        let ordering = Ordering(key: .path, ascending: ascending)
        var positions = [Int](repeating: 0, count: groups.count)
        var heap: [Int] = []
        func precedes(_ left: UInt32, _ right: UInt32) throws -> Bool {
            comparisons += 1
            if comparisons % 1024 == 0 { try cancellation?.check() }
            return less(left, right, ordering: ordering, paths: paths)
        }
        func push(_ group: Int) throws {
            heap.append(group)
            var child = heap.count - 1
            while child > 0 {
                let parent = (child - 1) / 2
                if try !precedes(groups[heap[child]][positions[heap[child]]], groups[heap[parent]][positions[heap[parent]]]) { break }
                heap.swapAt(child, parent)
                child = parent
            }
        }
        func pop() throws -> Int {
            let first = heap[0]
            let last = heap.removeLast()
            if !heap.isEmpty {
                heap[0] = last
                var parent = 0
                while parent * 2 + 1 < heap.count {
                    var child = parent * 2 + 1
                    if child + 1 < heap.count,
                       try precedes(groups[heap[child + 1]][positions[heap[child + 1]]], groups[heap[child]][positions[heap[child]]]) { child += 1 }
                    if try !precedes(groups[heap[child]][positions[heap[child]]], groups[heap[parent]][positions[heap[parent]]]) { break }
                    heap.swapAt(child, parent)
                    parent = child
                }
            }
            return first
        }
        for group in groups.indices { try push(group) }
        var result: [UInt32] = []
        result.reserveCapacity(indices.count)
        while !heap.isEmpty {
            try cancellation?.check()
            let group = try pop()
            let start = positions[group]
            var end = groups[group].count
            if let next = heap.first {
                let boundary = groups[next][positions[next]]
                var lower = start
                var upper = end
                while lower < upper {
                    let middle = (lower + upper) / 2
                    if try precedes(groups[group][middle], boundary) { lower = middle + 1 }
                    else { upper = middle }
                }
                end = max(start + 1, lower)
            }
            result.append(contentsOf: groups[group][start..<end])
            positions[group] = end
            if end < groups[group].count { try push(group) }
        }
        return result
    }

    private func less(_ leftIndex: UInt32, _ rightIndex: UInt32, ordering: Ordering, paths: PathSortIndex?) -> Bool {
        let left = rows[leftIndex]
        let right = rows[rightIndex]
        let primary: ComparisonResult
        switch ordering.key {
        case .name: primary = compareNames(left, right)
        case .size: primary = left.size == right.size ? .orderedSame : (left.size < right.size ? .orderedAscending : .orderedDescending)
        case .modified: primary = left.modified == right.modified ? .orderedSame : (left.modified < right.modified ? .orderedAscending : .orderedDescending)
        case .kind: primary = left.isDirectory == right.isDirectory ? .orderedSame : (!left.isDirectory ? .orderedAscending : .orderedDescending)
        case .path:
            if left.parent == right.parent {
                primary = compareNames(left, right)
            } else if let order = paths!.compareParents(left.parent, right.parent) {
                primary = order == .orderedSame ? compareNames(left, right) : order
            } else {
                primary = paths!.compare(leftParent: left.parent, leftName: name(for: left), rightParent: right.parent, rightName: name(for: right))
            }
        }
        if primary != .orderedSame { return primary == (ordering.ascending ? .orderedAscending : .orderedDescending) }
        if ordering.key != .name {
            let nameOrder = compareNames(left, right)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
        }
        return left.id < right.id
    }

    private func compareNames(_ left: Row, _ right: Row) -> ComparisonResult {
        if left.nameOffset == right.nameOffset { return .orderedSame }
        if left.isASCII && right.isASCII {
            for offset in 0..<min(Int(left.nameLength), Int(right.nameLength)) {
                let a = names[left.nameOffset + offset]
                let b = names[right.nameOffset + offset]
                let foldedA = a >= 65 && a <= 90 ? a + 32 : a
                let foldedB = b >= 65 && b <= 90 ? b + 32 : b
                if foldedA != foldedB { return foldedA < foldedB ? .orderedAscending : .orderedDescending }
            }
            return left.nameLength == right.nameLength ? .orderedSame : (left.nameLength < right.nameLength ? .orderedAscending : .orderedDescending)
        }
        return name(for: left).compare(name(for: right), options: .caseInsensitive)
    }

    private func merged(_ left: [UInt32], _ right: [UInt32], cancellation: SearchCancellation?, less: (UInt32, UInt32) -> Bool) throws -> [UInt32] {
        if right.isEmpty { return left }
        if left.isEmpty { return right }
        var result: [UInt32] = []
        result.reserveCapacity(left.count + right.count)
        var a = 0
        var b = 0
        while a < left.count || b < right.count {
            if result.count % 1024 == 0 {
                try cancellation?.check()
                let end = min(a + 1024, left.count)
                if a < end && (b == right.count || less(left[end - 1], right[b])) {
                    result.append(contentsOf: left[a..<end])
                    a = end
                    continue
                }
            }
            if b == right.count || (a < left.count && less(left[a], right[b])) {
                result.append(left[a]); a += 1
            } else {
                result.append(right[b]); b += 1
            }
        }
        return result
    }

}

private extension Array {
    subscript(position: UInt32) -> Element {
        get { self[Int(position)] }
        set { self[Int(position)] = newValue }
    }
}
