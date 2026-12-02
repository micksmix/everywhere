import Foundation
import SQLite3

let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum DatabaseError: Error, LocalizedError {
    case open(String)
    case sql(String, sql: String)
    case invalidRegex(String)
    case invalidQuery(String)

    public var errorDescription: String? {
        switch self {
        case .open(let path):
            return "Could not open index database at \(path)."
        case .sql(let message, let sql):
            return "SQL error: \(message) — \(sql)"
        case .invalidQuery(let message):
            return message
        case .invalidRegex(let pattern):
            return "Invalid regular expression: \(pattern)"
        }
    }
}

final class RegexBox: @unchecked Sendable {
    private let lock = NSLock()
    private var pattern: String?
    private var compiledCaseSensitive: NSRegularExpression?
    private var compiledCaseInsensitive: NSRegularExpression?
    private var activeCaseSensitive = false

    func set(pattern: String, caseSensitive: Bool) throws {
        lock.lock()
        defer { lock.unlock() }
        if self.pattern == pattern {
            if caseSensitive && compiledCaseSensitive != nil {
                activeCaseSensitive = true
                return
            }
            if !caseSensitive && compiledCaseInsensitive != nil {
                activeCaseSensitive = false
                return
            }
        } else {
            self.pattern = pattern
            compiledCaseSensitive = nil
            compiledCaseInsensitive = nil
        }
        do {
            let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
            let compiled = try NSRegularExpression(pattern: pattern, options: options)
            if caseSensitive {
                compiledCaseSensitive = compiled
            } else {
                compiledCaseInsensitive = compiled
            }
            activeCaseSensitive = caseSensitive
        } catch {
            self.pattern = nil
            compiledCaseSensitive = nil
            compiledCaseInsensitive = nil
            throw DatabaseError.invalidRegex(pattern)
        }
    }

    func matches(_ value: String) -> Bool {
        lock.lock()
        let compiled = activeCaseSensitive ? compiledCaseSensitive : compiledCaseInsensitive
        lock.unlock()
        guard let compiled else { return false }
        let range = NSRange(value.startIndex..., in: value)
        return compiled.firstMatch(in: value, options: [], range: range) != nil
    }
}

final class PatternCache: @unchecked Sendable {
    private let lock = NSLock()
    private var patterns: [String: NSRegularExpression] = [:]

    func regex(for pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression? {
        let key = "\(options.rawValue)|\(pattern)"
        lock.lock()
        defer { lock.unlock() }
        if let cached = patterns[key] { return cached }
        guard let compiled = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        if patterns.count > 200 {
            patterns.removeAll()
        }
        patterns[key] = compiled
        return compiled
    }
}

public final class Database: @unchecked Sendable {
    public let path: String

    private let writer: OpaquePointer
    private let reader: OpaquePointer
    private let searchReader: OpaquePointer
    private let searchLock = NSLock()
    private var searchCancellation: SearchCancellation?
    private var searchPathIndex: PathSortIndex?
    private typealias BareRow = (id: Int64, parent: Int64, name: String, isDir: Bool, size: Int64, modified: Double)
    private var memoryRows: FilenameIndex?
    private var memoryVersion: Int64 = -1
    private var memoryWriterVersion: Int64?
    private var pendingMemoryChanges = Set<Int64>()
    private var entryChangeGenerationValue: UInt64 = 0
    private var memoryRequiresFullReload = true
    private var memoryFullLoads = 0
    private var memoryIncrementalRefreshes = 0
    private let lock = NSRecursiveLock()
    private var upsertStatement: OpaquePointer?
    private var fastInsertStatement: OpaquePointer?
    private var childLookupStatement: OpaquePointer?
    private var bulkMode = false
    private let regexBox = RegexBox()
    private var nextIDValue: Int64 = 1

    static let schemaVersion: Int32 = 4

    private static let tableSQL = """
    CREATE TABLE IF NOT EXISTS entries (
        id INTEGER PRIMARY KEY,
        parent INTEGER NOT NULL,
        name TEXT NOT NULL,
        is_dir INTEGER NOT NULL DEFAULT 0,
        size INTEGER NOT NULL DEFAULT 0,
        modified INTEGER NOT NULL DEFAULT 0
    );
    CREATE UNIQUE INDEX IF NOT EXISTS entries_parent_name ON entries(parent, name);
    CREATE INDEX IF NOT EXISTS entries_size ON entries(size);
    CREATE INDEX IF NOT EXISTS entries_modified ON entries(modified);
    """

    private static let ftsSQL = """
    CREATE VIRTUAL TABLE IF NOT EXISTS entries_fts USING fts5(
        name,
        content='entries', content_rowid='id', columnsize=0
    );
    """

    private static let triggerSQL = """
    CREATE TRIGGER IF NOT EXISTS entries_ai AFTER INSERT ON entries BEGIN
        INSERT INTO entries_fts(rowid, name) VALUES (new.id, new.name);
    END;
    CREATE TRIGGER IF NOT EXISTS entries_ad AFTER DELETE ON entries BEGIN
        INSERT INTO entries_fts(entries_fts, rowid, name) VALUES ('delete', old.id, old.name);
    END;
    CREATE TRIGGER IF NOT EXISTS entries_au_name AFTER UPDATE OF id, name ON entries
    WHEN old.id != new.id OR old.name != new.name BEGIN
        INSERT INTO entries_fts(entries_fts, rowid, name) VALUES ('delete', old.id, old.name);
        INSERT INTO entries_fts(rowid, name) VALUES (new.id, new.name);
    END;
    """

    private static let fastInsertSQL = """
    INSERT INTO entries (id, parent, name, is_dir, size, modified)
    VALUES (?1, ?2, ?3, ?4, ?5, ?6)
    """

    private static let upsertSQL = """
    INSERT INTO entries (id, parent, name, is_dir, size, modified)
    VALUES (?1, ?2, ?3, ?4, ?5, ?6)
    ON CONFLICT(parent, name) DO UPDATE SET
        id = excluded.id,
        is_dir = excluded.is_dir,
        size = excluded.size,
        modified = excluded.modified
    WHERE entries.id != excluded.id
        OR entries.is_dir != excluded.is_dir
        OR entries.size != excluded.size
        OR entries.modified != excluded.modified
    """

    private static let childLookupSQL = "SELECT id, '', name, is_dir, size, modified FROM entries WHERE parent = ?1 AND name = ?2"

    public init(path: String) throws {
        try Self.removeOutdatedDatabase(at: path)
        self.path = path

        let directory = (path as NSString).deletingLastPathComponent
        if !directory.isEmpty {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        }

        var handle: OpaquePointer?
        let createFlags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, createFlags, nil) == SQLITE_OK, let writer = handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(handle)
            throw DatabaseError.open("\(path): \(message)")
        }
        self.writer = writer

        var readHandle: OpaquePointer?
        let readFlags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &readHandle, readFlags, nil) == SQLITE_OK, let reader = readHandle else {
            let message = readHandle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(readHandle)
            sqlite3_close(writer)
            throw DatabaseError.open("\(path): \(message)")
        }
        self.reader = reader
        var searchHandle: OpaquePointer?
        guard sqlite3_open_v2(path, &searchHandle, readFlags, nil) == SQLITE_OK, let searchReader = searchHandle else {
            sqlite3_close(searchHandle)
            sqlite3_close(reader)
            sqlite3_close(writer)
            throw DatabaseError.open(path)
        }
        self.searchReader = searchReader

        try exec(writer, "PRAGMA page_size=8192")
        try exec(writer, "PRAGMA journal_mode=WAL")
        try exec(writer, "PRAGMA synchronous=NORMAL")
        try exec(writer, "PRAGMA case_sensitive_like=ON")
        try exec(writer, "PRAGMA temp_store=MEMORY")
        try exec(writer, "PRAGMA busy_timeout=10000")
        try exec(writer, "PRAGMA cache_size=-131072")
        try exec(reader, "PRAGMA busy_timeout=10000")
        try exec(searchReader, "PRAGMA busy_timeout=1000")
        try exec(writer, Self.tableSQL)
        try exec(writer, Self.ftsSQL)
        try exec(writer, "DROP TRIGGER IF EXISTS entries_au")
        try exec(writer, Self.triggerSQL)
        if try pragmaInteger("user_version") != Int64(Self.schemaVersion) {
            try exec(writer, "PRAGMA user_version=\(Self.schemaVersion)")
        }
        try exec(searchReader, "PRAGMA cache_size=-8192")
        nextIDValue = (try? loadMaxID()) ?? 1
        sqlite3_update_hook(writer, { context, _, _, table, id in
            guard let context, let table else { return }
            let database = Unmanaged<Database>.fromOpaque(context).takeUnretainedValue()
            guard strcmp(table, "entries") == 0 else { return }
            database.entryChangeGenerationValue &+= 1
            database.recordMemoryChange(id)
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    private static func removeOutdatedDatabase(at path: String) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: path) else { return }

        var probe: OpaquePointer?
        guard sqlite3_open_v2(path, &probe, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(probe)
            return
        }
        defer { sqlite3_close(probe) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(probe, "PRAGMA user_version", -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return }
        let version = sqlite3_column_int(statement, 0)
        guard version != schemaVersion else { return }

        for suffix in ["", "-wal", "-shm"] {
            try? fileManager.removeItem(atPath: path + suffix)
        }
    }

    deinit {
        sqlite3_update_hook(writer, nil, nil)
        sqlite3_finalize(upsertStatement)
        sqlite3_finalize(fastInsertStatement)
        sqlite3_finalize(childLookupStatement)
        sqlite3_close(writer)
        sqlite3_close(reader)
        sqlite3_close(searchReader)
    }

    public static func validateIndexLocation(_ path: String) throws {
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: path, isDirectory: &isDirectory) else {
            let parent = (path as NSString).deletingLastPathComponent
            guard manager.fileExists(atPath: parent, isDirectory: &isDirectory), isDirectory.boolValue,
                  manager.isWritableFile(atPath: parent) else {
                throw DatabaseError.open("Choose a file in an existing writable folder.")
            }
            return
        }
        guard !isDirectory.boolValue, manager.isWritableFile(atPath: path) else {
            throw DatabaseError.open("Choose a writable index file, not a folder.")
        }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(handle)
            throw DatabaseError.open("The selected index could not be read.")
        }
        defer { sqlite3_close(handle) }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(handle, "PRAGMA user_version", -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW,
              sqlite3_column_int(statement, 0) == schemaVersion else {
            throw DatabaseError.open("Choose an Everywhere index with the current format, or a new file.")
        }
        sqlite3_finalize(statement)
        statement = nil
        guard sqlite3_prepare_v2(handle, "SELECT id, parent, name, is_dir, size, modified FROM entries LIMIT 0", -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.open("The selected file is not an Everywhere index.")
        }
    }

    public static func defaultPath() -> String {
        let base = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let directory = (base ?? FileManager.default.temporaryDirectory).appendingPathComponent("Everywhere", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("index.sqlite").path
    }

    private func exec(_ handle: OpaquePointer, _ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(handle, sql, nil, nil, &errorMessage) == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) } ?? "unknown error"
            sqlite3_free(errorMessage)
            throw DatabaseError.sql(message, sql: sql)
        }
    }

    private static func errorMessage(_ handle: OpaquePointer) -> String {
        String(cString: sqlite3_errmsg(handle))
    }

    private static func bindText(_ statement: OpaquePointer, _ index: Int32, _ value: String) {
        sqlite3_bind_text(statement, index, value, -1, SQLITE_TRANSIENT)
    }

    static func escapeLike(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    private static func entry(from statement: OpaquePointer) -> Entry {
        let id = sqlite3_column_int64(statement, 0)
        let path = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? ""
        let name = sqlite3_column_text(statement, 2).map { String(cString: $0) } ?? ""
        let isDir = sqlite3_column_int(statement, 3) != 0
        let size = sqlite3_column_int64(statement, 4)
        let modified = sqlite3_column_int64(statement, 5)
        return Entry(
            id: id,
            path: path,
            name: name,
            isDirectory: isDir,
            size: size,
            modified: Date(timeIntervalSince1970: Double(modified))
        )
    }

    var entryChangeGeneration: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return entryChangeGenerationValue
    }

    public func nextID() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        let id = nextIDValue
        nextIDValue += 1
        return id
    }

    public func allocateIDs(_ count: Int) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        let start = nextIDValue
        nextIDValue += Int64(max(1, count))
        return start
    }

    private func loadMaxID() throws -> Int64 {
        let sql = "SELECT COALESCE(MAX(id), 0) FROM entries"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(reader, sql, -1, &statement, nil) == SQLITE_OK, let prepared = statement else {
            throw DatabaseError.sql(Self.errorMessage(reader), sql: sql)
        }
        defer { sqlite3_finalize(prepared) }
        guard sqlite3_step(prepared) == SQLITE_ROW else {
            throw DatabaseError.sql(Self.errorMessage(reader), sql: sql)
        }
        return sqlite3_column_int64(prepared, 0) + 1
    }

    public func ensureRootRow(path: String) throws -> Int64 {
        let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        let name = trimmed == "/" ? "" : trimmed

        lock.lock()
        defer { lock.unlock() }
        let lookupSQL = "SELECT id FROM entries WHERE parent = 0 AND name = ?1"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(writer, lookupSQL, -1, &statement, nil) == SQLITE_OK, let prepared = statement else {
            throw DatabaseError.sql(Self.errorMessage(writer), sql: lookupSQL)
        }
        defer { sqlite3_finalize(prepared) }
        Self.bindText(prepared, 1, name)
        if sqlite3_step(prepared) == SQLITE_ROW {
            return sqlite3_column_int64(prepared, 0)
        }

        let id = nextID()
        let now = Int64(Date().timeIntervalSince1970)
        try insert(rows: [IndexRow(id: id, parent: 0, name: name, isDir: true, size: 0, modified: Double(now))])
        return id
    }

    func ensureDirectoryRow(path: String, roots: [String]) throws -> Int64? {
        let path = Walk.normalizePath(path)
        guard let root = roots.map(Walk.normalizePath).filter({
            $0 == path || $0 == "/" || path.hasPrefix($0 + "/")
        }).min(by: { $0.count < $1.count }) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        var parent = try ensureRootRow(path: root)
        let components = path.dropFirst(root == "/" ? 1 : root.count).split(separator: "/")
        let sql = "SELECT id FROM entries WHERE parent = ?1 AND name = ?2"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(writer, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw DatabaseError.sql(Self.errorMessage(writer), sql: sql)
        }
        defer { sqlite3_finalize(statement) }
        for component in components {
            sqlite3_reset(statement)
            sqlite3_bind_int64(statement, 1, parent)
            Self.bindText(statement, 2, String(component))
            let result = sqlite3_step(statement)
            if result == SQLITE_ROW {
                parent = sqlite3_column_int64(statement, 0)
            } else if result == SQLITE_DONE {
                let id = nextID()
                try insert(rows: [IndexRow(id: id, parent: parent, name: String(component), isDir: true, size: 0, modified: 0)])
                parent = id
            } else {
                throw DatabaseError.sql(Self.errorMessage(writer), sql: sql)
            }
        }
        return parent
    }

    func indexedDirectoryAncestor(path: String, roots: [String]) throws -> (path: String, id: Int64)? {
        let path = Walk.normalizePath(path)
        guard let root = roots.map(Walk.normalizePath).filter({
            $0 == path || $0 == "/" || path.hasPrefix($0 + "/")
        }).min(by: { $0.count < $1.count }) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let entry = try child(ofParent: 0, name: root == "/" ? "" : root), entry.isDirectory else { return nil }
        var ancestor = (path: root, id: entry.id)
        for component in path.dropFirst(root == "/" ? 1 : root.count).split(separator: "/") {
            let name = String(component)
            guard let entry = try child(ofParent: ancestor.id, name: name), entry.isDirectory else { break }
            ancestor = (path: Walk.joinPath(ancestor.path, name), id: entry.id)
        }
        return ancestor
    }

    private func indexedRow(path: String, underRoot root: String) throws -> Entry? {
        guard IndexedVolume.contains(root, path),
              var row = try child(ofParent: 0, name: root == "/" ? "" : root) else { return nil }
        for component in path.dropFirst(root == "/" ? 1 : root.count).split(separator: "/") {
            guard row.isDirectory, let child = try child(ofParent: row.id, name: String(component)) else { return nil }
            row = child
        }
        return row
    }

    private func indexedRow(path: String, roots: [String]) throws -> Entry? {
        if let root = try child(ofParent: 0, name: path == "/" ? "" : path) { return root }
        for root in Set(roots.map(Walk.normalizePath)).sorted(by: { $0.count < $1.count }) {
            if let row = try indexedRow(path: path, underRoot: root) { return row }
        }
        return nil
    }

    private func indexedChildren(parent: Int64) throws -> [Entry] {
        let sql = "SELECT id, '', name, is_dir, size, modified FROM entries WHERE parent = ?1"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(writer, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw DatabaseError.sql(Self.errorMessage(writer), sql: sql)
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, parent)
        var rows: [Entry] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return rows }
            guard status == SQLITE_ROW else { throw DatabaseError.sql(Self.errorMessage(writer), sql: sql) }
            rows.append(Self.entry(from: statement))
        }
    }

    private func moveIndexedRow(id: Int64, parent: Int64, name: String) throws {
        let sql = "UPDATE entries SET parent = ?1, name = ?2 WHERE id = ?3"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(writer, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw DatabaseError.sql(Self.errorMessage(writer), sql: sql)
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, parent)
        Self.bindText(statement, 2, name)
        sqlite3_bind_int64(statement, 3, id)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw DatabaseError.sql(Self.errorMessage(writer), sql: sql) }
    }

    private func createIndexedDirectory(parent: Int64, name: String) throws -> Int64 {
        if let row = try child(ofParent: parent, name: name) {
            if row.isDirectory { return row.id }
            try deleteSubtree(id: row.id)
        }
        let id = nextID()
        let sql = "INSERT INTO entries (id, parent, name, is_dir, size, modified) VALUES (?1, ?2, ?3, 1, 0, 0)"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(writer, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw DatabaseError.sql(Self.errorMessage(writer), sql: sql)
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, id)
        sqlite3_bind_int64(statement, 2, parent)
        Self.bindText(statement, 3, name)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw DatabaseError.sql(Self.errorMessage(writer), sql: sql) }
        return id
    }

    private func mergeIndexedDirectory(from source: Int64, into destination: Int64) throws {
        guard source != destination else { return }
        for row in try indexedChildren(parent: source) {
            if let existing = try child(ofParent: destination, name: row.name) {
                if row.isDirectory && existing.isDirectory {
                    try mergeIndexedDirectory(from: row.id, into: existing.id)
                } else if row.isDirectory {
                    try deleteSubtree(id: existing.id)
                    try moveIndexedRow(id: row.id, parent: destination, name: row.name)
                } else {
                    try deleteSubtree(id: row.id)
                }
            } else {
                try moveIndexedRow(id: row.id, parent: destination, name: row.name)
            }
        }
        try deleteSubtree(id: source)
    }

    public func synchronizeIndexedRoots(roots: [String], previousRoots: [String], createMissingRoots: Bool = true) throws {
        let normalizedRoots: [String] = roots.map(Walk.normalizePath)
        let uniqueRoots: Set<String> = Set(normalizedRoots.filter { $0.hasPrefix("/") })
        let ordered: [String] = uniqueRoots.sorted { (left: String, right: String) -> Bool in
            if left.count == right.count { return left < right }
            return left.count < right.count
        }
        var desired: [String] = []
        for path in ordered where !desired.contains(where: { IndexedVolume.contains($0, path) }) {
            desired.append(path)
        }
        lock.lock()
        defer { lock.unlock() }
        memoryRequiresFullReload = true
        try exec(writer, "BEGIN IMMEDIATE")
        do {
            let oldRoots = try indexedChildren(parent: 0).map { $0.name.isEmpty ? "/" : $0.name }
            let lookupRoots = Set(oldRoots + previousRoots.map(Walk.normalizePath))
            for path in desired {
                let candidates = try lookupRoots.compactMap { try indexedRow(path: path, underRoot: $0) }
                let existing = try child(ofParent: 0, name: path == "/" ? "" : path)
                let id: Int64
                if let row = existing, row.isDirectory {
                    id = row.id
                } else if let row = candidates.first(where: \.isDirectory) {
                    id = row.id
                } else {
                    guard createMissingRoots || oldRoots.contains(where: { IndexedVolume.contains(path, $0) }) else { continue }
                    id = try createIndexedDirectory(parent: 0, name: path == "/" ? "" : path)
                }
                for row in candidates where row.id != id {
                    if row.isDirectory { try mergeIndexedDirectory(from: row.id, into: id) }
                    else { try deleteSubtree(id: row.id) }
                }
                try moveIndexedRow(id: id, parent: 0, name: path == "/" ? "" : path)
            }
            let remaining = try indexedChildren(parent: 0).sorted { $0.name.count < $1.name.count }
            for row in remaining {
                let path = row.name.isEmpty ? "/" : row.name
                if desired.contains(path) { continue }
                guard let root = desired.first(where: { IndexedVolume.contains($0, path) }) else {
                    try deleteSubtree(id: row.id)
                    continue
                }
                let parentPath = (path as NSString).deletingLastPathComponent
                var parent = try createIndexedDirectory(parent: 0, name: root == "/" ? "" : root)
                for component in parentPath.dropFirst(root == "/" ? 1 : root.count).split(separator: "/") {
                    parent = try createIndexedDirectory(parent: parent, name: String(component))
                }
                let name = (path as NSString).lastPathComponent
                if let existing = try child(ofParent: parent, name: name), existing.id != row.id {
                    if existing.isDirectory {
                        try mergeIndexedDirectory(from: existing.id, into: row.id)
                    } else {
                        try deleteSubtree(id: existing.id)
                    }
                }
                try moveIndexedRow(id: row.id, parent: parent, name: name)
            }
            try exec(writer, "COMMIT")
        } catch {
            try? exec(writer, "ROLLBACK")
            throw error
        }
    }

    @discardableResult
    public func removeIndexedSubtree(path: String, roots: [String], preservingSubtreesAt paths: [String] = []) throws -> Bool {
        let path = Walk.normalizePath(path)
        lock.lock()
        defer { lock.unlock() }
        guard let row = try indexedRow(path: path, roots: roots) else { return false }
        let retained = paths.map(Walk.normalizePath).filter { IndexedVolume.contains(path, $0) }
        if retained.contains(path) { return false }
        let ids = try retained.compactMap { try indexedRow(path: $0, roots: roots)?.id }
        guard !ids.isEmpty else { try deleteSubtree(id: row.id); return true }
        let anchors = ids.map(String.init).joined(separator: ",")
        let sql = """
            WITH RECURSIVE target(id) AS (
                SELECT id FROM entries WHERE id = \(row.id)
                UNION SELECT e.id FROM entries e JOIN target t ON e.parent = t.id
            ), descendants(id) AS (
                SELECT id FROM entries WHERE id IN (\(anchors))
                UNION SELECT e.id FROM entries e JOIN descendants d ON e.parent = d.id
            ), ancestors(id, parent) AS (
                SELECT id, parent FROM entries WHERE id IN (\(anchors))
                UNION SELECT e.id, e.parent FROM entries e JOIN ancestors a ON e.id = a.parent
            ) DELETE FROM entries WHERE id IN (SELECT id FROM target)
                AND id NOT IN (SELECT id FROM descendants UNION SELECT id FROM ancestors)
            """
        try exec(writer, sql)
        return sqlite3_changes(writer) > 0
    }

    @discardableResult
    public func relocateIndexedSubtree(from oldPath: String, to newPath: String, roots: [String], replacingEmptyDestination: Bool = false) throws -> Bool {
        let oldPath = Walk.normalizePath(oldPath)
        let newPath = Walk.normalizePath(newPath)
        guard oldPath != newPath else { return false }
        guard oldPath != "/", newPath != "/", !newPath.hasPrefix(oldPath + "/") else {
            throw DatabaseError.invalidQuery("An indexed location cannot be moved into itself.")
        }
        lock.lock()
        defer { lock.unlock() }
        let storedRoots = try indexedChildren(parent: 0).map { $0.name.isEmpty ? "/" : $0.name }
        guard let row = try indexedRow(path: oldPath, roots: storedRoots + roots + [oldPath]), row.isDirectory else { return false }
        let sources = try Set(storedRoots + roots.map(Walk.normalizePath)).compactMap {
            try indexedRow(path: oldPath, underRoot: $0)
        }
        let destination = try indexedRow(path: newPath, roots: storedRoots + roots + [newPath])
        if let destination {
            guard replacingEmptyDestination, destination.isDirectory,
                  try indexedChildren(parent: destination.id).isEmpty else {
                throw DatabaseError.invalidQuery("The reconnected location is already indexed at its new path.")
            }
        }
        let coveringRoots = roots.map(Walk.normalizePath).filter {
            $0 != oldPath && $0 != newPath && ($0 == "/" || newPath.hasPrefix($0 + "/"))
        }
        memoryRequiresFullReload = true
        try exec(writer, "BEGIN IMMEDIATE")
        do {
            for source in sources where source.id != row.id {
                if source.isDirectory && row.isDirectory { try mergeIndexedDirectory(from: source.id, into: row.id) }
                else { try deleteSubtree(id: source.id) }
            }
            if let destination { try deleteSubtree(id: destination.id) }
            let parent: Int64
            let name: String
            if let root = coveringRoots.min(by: { $0.count < $1.count }) {
                var directory = try createIndexedDirectory(parent: 0, name: root == "/" ? "" : root)
                let parentPath = (newPath as NSString).deletingLastPathComponent
                for component in parentPath.dropFirst(root == "/" ? 1 : root.count).split(separator: "/") {
                    directory = try createIndexedDirectory(parent: directory, name: String(component))
                }
                parent = directory
                name = (newPath as NSString).lastPathComponent
            } else {
                parent = 0
                name = newPath
            }
            try moveIndexedRow(id: row.id, parent: parent, name: name)
            try exec(writer, "COMMIT")
        } catch {
            try? exec(writer, "ROLLBACK")
            throw error
        }
        return true
    }

    public func beginBulkLoad() throws {
        lock.lock()
        defer { lock.unlock() }
        memoryRequiresFullReload = true
        pendingMemoryChanges.removeAll()
        bulkMode = true
        try exec(writer, "DROP TRIGGER IF EXISTS entries_ai")
        try exec(writer, "DROP TRIGGER IF EXISTS entries_ad")
        try exec(writer, "DROP TRIGGER IF EXISTS entries_au")
        try exec(writer, "DROP TRIGGER IF EXISTS entries_au_name")
    }

    public func endBulkLoad() throws {
        lock.lock()
        defer { lock.unlock() }
        do {
            try exec(writer, "INSERT INTO entries_fts(entries_fts) VALUES('rebuild')")
            try exec(writer, "INSERT INTO entries_fts(entries_fts) VALUES('optimize')")
        } catch {
            bulkMode = false
            try exec(writer, Self.triggerSQL)
            throw error
        }
        bulkMode = false
        try exec(writer, Self.triggerSQL)
        try exec(writer, "PRAGMA wal_checkpoint(TRUNCATE)")
    }

    public func insert(rows: [IndexRow]) throws {
        guard !rows.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }

        let statement: OpaquePointer
        if bulkMode {
            if fastInsertStatement == nil {
                var prepared: OpaquePointer?
                guard sqlite3_prepare_v2(writer, Self.fastInsertSQL, -1, &prepared, nil) == SQLITE_OK, let p = prepared else {
                    throw DatabaseError.sql(Self.errorMessage(writer), sql: Self.fastInsertSQL)
                }
                fastInsertStatement = p
            }
            statement = fastInsertStatement!
        } else {
            if upsertStatement == nil {
                var prepared: OpaquePointer?
                guard sqlite3_prepare_v2(writer, Self.upsertSQL, -1, &prepared, nil) == SQLITE_OK, let p = prepared else {
                    throw DatabaseError.sql(Self.errorMessage(writer), sql: Self.upsertSQL)
                }
                upsertStatement = p
            }
            statement = upsertStatement!
        }

        try rememberReplacedIDs(rows)
        try exec(writer, "BEGIN IMMEDIATE")
        do {
            for row in rows {
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
                sqlite3_bind_int64(statement, 1, row.id)
                sqlite3_bind_int64(statement, 2, row.parent)
                Self.bindText(statement, 3, row.name)
                sqlite3_bind_int(statement, 4, row.isDir ? 1 : 0)
                sqlite3_bind_int64(statement, 5, row.size)
                sqlite3_bind_int64(statement, 6, Int64(row.modified))
                guard sqlite3_step(statement) == SQLITE_DONE else {
                    throw DatabaseError.sql(Self.errorMessage(writer), sql: Self.upsertSQL)
                }
            }
            try exec(writer, "COMMIT")
        } catch {
            try? exec(writer, "ROLLBACK")
            throw error
        }
    }

    public func deleteSubtree(id: Int64) throws {
        let sql = """
        WITH RECURSIVE sub(id) AS (
            SELECT id FROM entries WHERE id = ?1
            UNION ALL
            SELECT e.id FROM entries e JOIN sub ON e.parent = sub.id
        )
        DELETE FROM entries WHERE id IN (SELECT id FROM sub)
        """
        lock.lock()
        defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(writer, sql, -1, &statement, nil) == SQLITE_OK, let prepared = statement else {
            throw DatabaseError.sql(Self.errorMessage(writer), sql: sql)
        }
        defer { sqlite3_finalize(prepared) }
        sqlite3_bind_int64(prepared, 1, id)
        guard sqlite3_step(prepared) == SQLITE_DONE else {
            throw DatabaseError.sql(Self.errorMessage(writer), sql: sql)
        }
    }

    public func deleteIDs(_ ids: [Int64]) throws {
        guard !ids.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        for chunk in ids.chunked(into: 400) {
            let placeholders = (1...chunk.count).map { "?\($0)" }.joined(separator: ", ")
            let sql = "DELETE FROM entries WHERE id IN (\(placeholders))"
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(writer, sql, -1, &statement, nil) == SQLITE_OK, let prepared = statement else {
                throw DatabaseError.sql(Self.errorMessage(writer), sql: sql)
            }
            defer { sqlite3_finalize(prepared) }
            for (index, id) in chunk.enumerated() {
                sqlite3_bind_int64(prepared, Int32(index + 1), id)
            }
            guard sqlite3_step(prepared) == SQLITE_DONE else {
                throw DatabaseError.sql(Self.errorMessage(writer), sql: sql)
            }
        }
    }

    func child(ofParent parent: Int64, name: String) throws -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        if childLookupStatement == nil {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(writer, Self.childLookupSQL, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw DatabaseError.sql(Self.errorMessage(writer), sql: Self.childLookupSQL)
            }
            childLookupStatement = statement
        }
        let statement = childLookupStatement!
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        defer { sqlite3_reset(statement) }
        sqlite3_bind_int64(statement, 1, parent)
        Self.bindText(statement, 2, name)
        let status = sqlite3_step(statement)
        if status == SQLITE_ROW { return Self.entry(from: statement) }
        guard status == SQLITE_DONE else {
            throw DatabaseError.sql(Self.errorMessage(writer), sql: Self.childLookupSQL)
        }
        return nil
    }

    public func children(ofParent parent: Int64) throws -> [Entry] {
        let sql = "SELECT id, parent, name, is_dir, size, modified FROM entries WHERE parent = ?1"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(reader, sql, -1, &statement, nil) == SQLITE_OK, let prepared = statement else {
            throw DatabaseError.sql(Self.errorMessage(reader), sql: sql)
        }
        defer { sqlite3_finalize(prepared) }
        sqlite3_bind_int64(prepared, 1, parent)
        var entries: [Entry] = []
        while sqlite3_step(prepared) == SQLITE_ROW {
            let id = sqlite3_column_int64(prepared, 0)
            let name = sqlite3_column_text(prepared, 2).map { String(cString: $0) } ?? ""
            let isDir = sqlite3_column_int(prepared, 3) != 0
            let size = sqlite3_column_int64(prepared, 4)
            let modified = sqlite3_column_int64(prepared, 5)
            entries.append(Entry(id: id, path: "", name: name, isDirectory: isDir, size: size, modified: Date(timeIntervalSince1970: Double(modified))))
        }
        return entries
    }

    public func clear(preservingSubtreesAt paths: [String], roots: [String]) throws {
        lock.lock()
        defer { lock.unlock() }
        let ids = try paths.compactMap { try indexedRow(path: Walk.normalizePath($0), roots: roots)?.id }
        guard !ids.isEmpty else { try clear(); return }
        let anchors = ids.map(String.init).joined(separator: ",")
        let sql = """
            WITH RECURSIVE descendants(id) AS (
                SELECT id FROM entries WHERE id IN (\(anchors))
                UNION SELECT e.id FROM entries e JOIN descendants d ON e.parent = d.id
            ), ancestors(id, parent) AS (
                SELECT id, parent FROM entries WHERE id IN (\(anchors))
                UNION SELECT e.id, e.parent FROM entries e JOIN ancestors a ON e.id = a.parent
            ) DELETE FROM entries WHERE id NOT IN (SELECT id FROM descendants UNION SELECT id FROM ancestors)
            """
        memoryRequiresFullReload = true
        pendingMemoryChanges.removeAll()
        try exec(writer, "BEGIN IMMEDIATE")
        do {
            try exec(writer, sql)
            try exec(writer, "COMMIT")
        } catch {
            try? exec(writer, "ROLLBACK")
            throw error
        }
    }

    public func clear() throws {
        lock.lock()
        defer { lock.unlock() }
        memoryRequiresFullReload = true
        pendingMemoryChanges.removeAll()
        try exec(writer, "BEGIN IMMEDIATE")
        do {
            try exec(writer, "DELETE FROM entries")
            try exec(writer, "COMMIT")
        } catch {
            try? exec(writer, "ROLLBACK")
            throw error
        }
        nextIDValue = 1
    }

    @discardableResult
    func compactIfNeeded(minimumFreeBytes: Int64 = 128 * 1024 * 1024,
                         minimumFreeFraction: Double = 0.25) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !bulkMode else { return false }
        let pageSize = try pragmaInteger("page_size")
        let pages = try pragmaInteger("page_count")
        let freePages = try pragmaInteger("freelist_count")
        guard pages > 0, freePages > 0,
              freePages * pageSize >= minimumFreeBytes,
              Double(freePages) / Double(pages) >= minimumFreeFraction else { return false }
        let directory = (path as NSString).deletingLastPathComponent
        let attributes = try FileManager.default.attributesOfFileSystem(forPath: directory)
        guard let available = attributes[.systemFreeSize] as? NSNumber,
              available.int64Value >= pages * pageSize * 2 else { return false }
        sqlite3_finalize(upsertStatement)
        upsertStatement = nil
        sqlite3_finalize(fastInsertStatement)
        fastInsertStatement = nil
        sqlite3_finalize(childLookupStatement)
        childLookupStatement = nil
        try exec(writer, "INSERT INTO entries_fts(entries_fts) VALUES('optimize')")
        try exec(writer, "VACUUM")
        try exec(writer, "PRAGMA wal_checkpoint(TRUNCATE)")
        return true
    }

    private func pragmaInteger(_ name: String) throws -> Int64 {
        let sql = "PRAGMA \(name)"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(writer, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.sql(Self.errorMessage(writer), sql: sql)
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw DatabaseError.sql(Self.errorMessage(writer), sql: sql)
        }
        return sqlite3_column_int64(statement, 0)
    }

    public func count() throws -> Int {
        let sql = "SELECT COUNT(*) FROM entries"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(reader, sql, -1, &statement, nil) == SQLITE_OK, let prepared = statement else {
            throw DatabaseError.sql(Self.errorMessage(reader), sql: sql)
        }
        defer { sqlite3_finalize(prepared) }
        guard sqlite3_step(prepared) == SQLITE_ROW else {
            throw DatabaseError.sql(Self.errorMessage(reader), sql: sql)
        }
        return Int(sqlite3_column_int64(prepared, 0))
    }

    public var isMemoryIndexLoaded: Bool {
        searchLock.lock()
        defer { searchLock.unlock() }
        return memoryRows != nil
    }

    public func search(_ request: SearchRequest, useMemory: Bool = false,
                       cancellation: SearchCancellation = SearchCancellation()) throws -> SearchResult {
        try performSearch(request, useMemory: useMemory, cancellation: cancellation, preparing: false)
    }

    public func prepareSearchIndex(sortKey: SortKey = .name, ascending: Bool = true,
                                   cancellation: SearchCancellation = SearchCancellation()) throws {
        _ = try performSearch(SearchRequest(sortKey: sortKey, ascending: ascending), useMemory: true,
                              cancellation: cancellation, preparing: true)
    }

    private func performSearch(_ request: SearchRequest, useMemory: Bool,
                               cancellation: SearchCancellation, preparing: Bool) throws -> SearchResult {
        searchLock.lock()
        defer { searchLock.unlock() }
        try cancellation.check()
        searchCancellation = cancellation
        sqlite3_progress_handler(searchReader, 1000, { context in
            guard let context else { return 0 }
            return Unmanaged<SearchCancellation>.fromOpaque(context).takeUnretainedValue().isCancelled ? 1 : 0
        }, Unmanaged.passUnretained(cancellation).toOpaque())
        defer {
            sqlite3_progress_handler(searchReader, 0, nil, nil)
            sqlite3_exec(searchReader, "ROLLBACK", nil, nil, nil)
            searchCancellation = nil
            searchPathIndex = nil
        }
        try exec(searchReader, "BEGIN")
        if !useMemory {
            memoryRows = nil
            memoryVersion = -1
            memoryWriterVersion = nil
        }
        let started = CFAbsoluteTimeGetCurrent()
        let useRegex = request.useRegex && !request.text.isEmpty
        if useRegex {
            try regexBox.set(pattern: request.text, caseSensitive: request.matchCase)
        }

        let result: SearchResult
        if preparing {
            try refreshMemoryIndex()
            try memoryRows?.prepareSort(key: request.sortKey, ascending: request.ascending, cancellation: cancellation,
                                        pathIndex: { try self.pathSortIndex() })
            result = SearchResult(entries: [], total: 0, elapsedMS: 0)
        } else if let scope = request.scope, !scope.isUnrestricted {
            var scopedRequest = request
            if request.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !request.sortEmptyResults {
                scopedRequest.sortKey = .modified
                scopedRequest.ascending = false
            }
            result = try filteredSearch(scopedRequest, useMemory: useMemory)
        } else if request.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if request.sortEmptyResults {
                result = try nameSearch(request, useMemory: useMemory,
                                        parsed: ParsedQuery(groups: [ParsedGroup(terms: [])]))
            } else {
                result = try recentItems(request)
            }
        } else if useRegex && request.matchPath {
            result = try scanSearch(request, useRegex: true)
        } else if useRegex {
            result = try regexSearch(request, useMemory: useMemory)
        } else if FilterQuery.containsFilters(request.text) {
            result = try filteredSearch(request, useMemory: useMemory)
        } else if isNameQuery(request), !request.wholeWord {
            result = try nameSearch(request, useMemory: useMemory)
        } else if let match = ftsQueryFor(request) {
            result = try ftsSearch(request, match: match)
        } else {
            result = try scanSearch(request, useRegex: false)
        }

        var versionStatement: OpaquePointer?
        guard sqlite3_prepare_v2(searchReader, "PRAGMA data_version", -1, &versionStatement, nil) == SQLITE_OK,
              let versionStatement else { throw DatabaseError.sql(Self.errorMessage(searchReader), sql: "PRAGMA data_version") }
        defer { sqlite3_finalize(versionStatement) }
        _ = try stepSearch(versionStatement)
        let snapshotVersion = sqlite3_column_int64(versionStatement, 0)
        try cancellation.check()
        let elapsed = (CFAbsoluteTimeGetCurrent() - started) * 1000
        var completed = SearchResult(entries: result.entries, total: result.total, elapsedMS: elapsed)
        completed.snapshotVersion = snapshotVersion
        completed.cacheStatistics = memoryRows?.statistics ?? SearchCacheStatistics()
        completed.cacheStatistics.fullLoads = memoryFullLoads
        completed.cacheStatistics.incrementalRefreshes = memoryIncrementalRefreshes
        return completed
    }

    private func recordMemoryChange(_ id: Int64) {
        lock.lock()
        defer { lock.unlock() }
        guard !memoryRequiresFullReload else { return }
        if pendingMemoryChanges.count >= 50_000 {
            memoryRequiresFullReload = true
            pendingMemoryChanges.removeAll()
        } else {
            pendingMemoryChanges.insert(id)
        }
    }

    private func rememberReplacedIDs(_ rows: [IndexRow]) throws {
        guard !bulkMode, !memoryRequiresFullReload else { return }
        let sql = "SELECT id FROM entries WHERE parent = ?1 AND name = ?2 AND id != ?3"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(writer, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw DatabaseError.sql(Self.errorMessage(writer), sql: sql)
        }
        defer { sqlite3_finalize(statement) }
        for row in rows {
            if memoryRequiresFullReload { break }
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            sqlite3_bind_int64(statement, 1, row.parent)
            Self.bindText(statement, 2, row.name)
            sqlite3_bind_int64(statement, 3, row.id)
            let status = sqlite3_step(statement)
            if status == SQLITE_ROW { recordMemoryChange(sqlite3_column_int64(statement, 0)) }
            else if status != SQLITE_DONE { throw DatabaseError.sql(Self.errorMessage(writer), sql: sql) }
        }
    }

    private func refreshMemoryIndex() throws {
        var holdsWriterLock = lock.try()
        defer { if holdsWriterLock { lock.unlock() } }
        var versionStatement: OpaquePointer?
        guard sqlite3_prepare_v2(searchReader, "PRAGMA data_version", -1, &versionStatement, nil) == SQLITE_OK,
              let versionStatement else { throw DatabaseError.sql(Self.errorMessage(searchReader), sql: "PRAGMA data_version") }
        defer { sqlite3_finalize(versionStatement) }
        _ = try stepSearch(versionStatement)
        let version = sqlite3_column_int64(versionStatement, 0)
        _ = try bareRows("SELECT id, parent, name, is_dir, size, modified FROM entries LIMIT 1")
        if let memoryRows, memoryVersion == version, !memoryRows.needsCompaction { return }
        var changedIDs: Set<Int64>?
        if holdsWriterLock {
            let writerVersion = try pragmaInteger("data_version")
            if memoryRows != nil && !memoryRequiresFullReload && memoryWriterVersion == writerVersion {
                changedIDs = pendingMemoryChanges
            }
            pendingMemoryChanges.removeAll()
            memoryRequiresFullReload = false
            memoryWriterVersion = writerVersion
            lock.unlock()
            holdsWriterLock = false
        } else {
            memoryWriterVersion = nil
        }
        do {
            if let changedIDs, let memoryRows, !memoryRows.needsCompaction {
                var replacements: [Int64: IndexRow] = [:]
                for chunk in Array(changedIDs).chunked(into: 400) {
                    let ids = chunk.map(String.init).joined(separator: ",")
                    for row in try bareRows("SELECT id, parent, name, is_dir, size, modified FROM entries WHERE id IN (\(ids))") {
                        replacements[row.id] = IndexRow(id: row.id, parent: row.parent, name: row.name, isDir: row.isDir,
                                                        size: row.size, modified: row.modified)
                    }
                }
                try memoryRows.apply(changedIDs: changedIDs, replacements: replacements, cancellation: searchCancellation,
                                     pathIndex: { try self.pathSortIndex(memoryIndex: memoryRows) })
                memoryIncrementalRefreshes += 1
            } else {
                memoryRows = nil
                memoryRows = try FilenameIndex(connection: searchReader, step: stepSearch)
                memoryFullLoads += 1
            }
            memoryVersion = version
        } catch {
            memoryRows = nil
            memoryVersion = -1
            memoryWriterVersion = nil
            throw error
        }
    }

    private func stepSearch(_ statement: OpaquePointer) throws -> Int32 {
        try searchCancellation?.check()
        let status = sqlite3_step(statement)
        guard status == SQLITE_ROW || status == SQLITE_DONE else {
            try searchCancellation?.check()
            throw DatabaseError.sql(Self.errorMessage(searchReader), sql: String(cString: sqlite3_sql(statement)))
        }
        return status
    }

    private func pathSortIndex(memoryIndex: FilenameIndex? = nil) throws -> PathSortIndex {
        if let searchPathIndex { return searchPathIndex }
        var index = memoryIndex
        if index == nil, memoryRows != nil {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(searchReader, "PRAGMA data_version", -1, &statement, nil) == SQLITE_OK, let statement else {
                throw DatabaseError.sql(Self.errorMessage(searchReader), sql: "PRAGMA data_version")
            }
            defer { sqlite3_finalize(statement) }
            _ = try stepSearch(statement)
            if memoryVersion == sqlite3_column_int64(statement, 0) { index = memoryRows }
        }
        let directories: [PathSortIndex.Directory]
        if let index {
            let roots = try bareRows("SELECT id, parent, name, is_dir, size, modified FROM entries WHERE parent = 0")
                .map { PathSortIndex.Directory(id: $0.id, parent: $0.parent, name: $0.name) }
            directories = try index.pathDirectories(roots: roots, cancellation: searchCancellation)
        } else {
            directories = try bareRows("SELECT id, parent, name, is_dir, size, modified FROM entries WHERE is_dir = 1 OR parent = 0")
                .map { PathSortIndex.Directory(id: $0.id, parent: $0.parent, name: $0.name) }
        }
        let prepared = try PathSortIndex(directories: directories, cancellation: searchCancellation)
        searchPathIndex = prepared
        return prepared
    }

    private func isNameQuery(_ request: SearchRequest) -> Bool {
        !request.useRegex && !request.matchPath && !SearchQueryParser.parse(request.text).groups.contains {
            $0.terms.contains { $0.hasPathSeparator }
        }
    }

    private func filteredSearch(_ request: SearchRequest, useMemory: Bool) throws -> SearchResult {
        let usesRegex = request.useRegex && !request.text.isEmpty
        let query = try FilterQuery(usesRegex ? "" : request.text, scope: request.scope)
        let usesSQLRecent = request.scope != nil && !request.sortEmptyResults &&
            request.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            query.groups.allSatisfy { group in
                group.terms.isEmpty && !group.filters.contains { filter in
                    if case .extensions = filter.predicate { return true }
                    return false
                }
            }
        if useMemory, !usesSQLRecent, !request.matchPath,
           !query.groups.contains(where: { $0.terms.contains(where: { $0.hasPathSeparator }) }) {
            try refreshMemoryIndex()
            guard let memoryRows else { return SearchResult(entries: [], total: 0, elapsedMS: 0) }
            var loadedScopes: [FolderScope.Key: FolderScope] = [:]
            let folderFilters = try query.groups.map { group in
                try group.filters.compactMap { filter -> FolderScope.Filter? in
                    let paths: [String]
                    let recursive: Bool
                    switch filter.predicate {
                    case .scope(let path, let descendants): paths = [path]; recursive = descendants
                    case .locations(let locations): paths = locations; recursive = true
                    default: return nil
                    }
                    let key = FolderScope.Key(paths: Array(Set(paths)).sorted(), recursive: recursive, matchCase: request.matchCase)
                    let scope: FolderScope
                    if let loaded = loadedScopes[key] { scope = loaded }
                    else {
                        scope = try memoryRows.folderScope(for: key, cancellation: searchCancellation) { try self.loadFolderScope(key) }
                        loadedScopes[key] = scope
                    }
                    return FolderScope.Filter(scope: scope, negated: filter.negated)
                }
            }
            let selected: (rows: [(FilenameIndex.Row, String)], total: Int)
            if usesRegex {
                let literal = Self.longestGuaranteedLiteralRun(in: request.text).flatMap { candidate in
                    candidate.count >= 3 && candidate.allSatisfy(\.isASCII) ? candidate : nil
                }
                selected = try memoryRows.selectRegex(request: request, cancellation: searchCancellation, filteredGroups: query.groups,
                                                     folderFilters: folderFilters, literal: literal,
                                                     pathIndex: { try self.pathSortIndex() }, matchesRegex: regexBox.matches)
            } else {
                selected = try memoryRows.select(request: request, cancellation: searchCancellation, filteredGroups: query.groups,
                                                folderFilters: folderFilters, pathIndex: { try self.pathSortIndex() })
            }
            let paths = try materializePaths(ids: selected.rows.map { $0.0.id })
            let entries = selected.rows.map { row, name in
                Entry(id: row.id, path: paths[row.id] ?? name, name: name, isDirectory: row.isDirectory,
                      size: row.size, modified: Date(timeIntervalSince1970: row.modified))
            }
            return SearchResult(entries: entries, total: selected.total, elapsedMS: 0)
        }
        struct ScopeKey: Hashable {
            let paths: [String]
            let recursive: Bool
        }
        var scopes: [String] = []
        var scopePredicates: [ScopeKey: String] = [:]
        func scopePredicate(paths: [String], recursive: Bool) throws -> String {
            let key = ScopeKey(paths: paths.sorted(), recursive: recursive)
            if let predicate = scopePredicates[key] { return predicate }
            var folders = Set<Int64>()
            var included = Set<Int64>()
            for path in paths {
                let roots = try scopeRoots(path: path, recursive: recursive, matchCase: request.matchCase)
                folders.formUnion(roots.folders)
                included.formUnion(roots.included)
            }
            if folders.isEmpty && included.isEmpty {
                scopePredicates[key] = "0"
                return "0"
            }
            let ids = included.sorted().map(String.init).joined(separator: ",")
            let includedRoots = included.isEmpty ? "" : " OR id IN (\(ids))"
            guard recursive else {
                let parents = folders.sorted().map(String.init).joined(separator: ",")
                let predicate = "parent IN (\(parents))" + includedRoots
                scopePredicates[key] = predicate
                return predicate
            }
            let name = "scope\(scopes.count)"
            scopes.append(Self.recursiveFolderScopeSQL(name, anchors: folders.union(included)))
            let predicate = "parent IN (SELECT id FROM \(name))" + includedRoots
            scopePredicates[key] = predicate
            return predicate
        }
        var conditions: [String] = []
        for group in query.groups {
            var predicates: [String] = []
            for filter in group.filters {
                let predicate: String
                switch filter.predicate {
                case .scope(let path, let recursive):
                    predicate = try scopePredicate(paths: [path], recursive: recursive)
                case .locations(let paths):
                    predicate = try scopePredicate(paths: paths, recursive: true)
                case .directory(let directory): predicate = "is_dir = \(directory ? 1 : 0)"
                case .size(let range): predicate = "is_dir = 0 AND (\(rangeSQL(range, column: "size")))"
                case .modified(let range): predicate = rangeSQL(range, column: "modified")
                case .extensions: continue
                }
                predicates.append(filter.negated ? "NOT (\(predicate))" : "(\(predicate))")
            }
            if !request.matchPath {
                for term in group.terms where !term.isNegated && !term.hasWildcards && !term.hasPathSeparator && term.text.utf8.allSatisfy({ $0 > 0 && $0 < 128 }) {
                    let literal = term.text.replacingOccurrences(of: "'", with: "''")
                        .replacingOccurrences(of: "\\", with: "\\\\")
                        .replacingOccurrences(of: "%", with: "\\%")
                        .replacingOccurrences(of: "_", with: "\\_")
                    predicates.append("(name LIKE '%\(literal)%' ESCAPE '\\' OR length(CAST(name AS BLOB)) != length(name))")
                }
            }
            conditions.append(predicates.isEmpty ? "1" : predicates.joined(separator: " AND "))
        }
        let cte = scopes.isEmpty ? "" : "WITH RECURSIVE " + scopes.joined(separator: ", ") + " "
        if usesSQLRecent {
            return try recentItems(request, cte: cte, predicate: conditions.map { "(\($0))" }.joined(separator: " OR "))
        }
        let matchers = query.groups.map { group in
            group.terms.map { term -> (NameQuery, Bool, String?, Bool) in
                let parsed = ParsedQuery(groups: [ParsedGroup(terms: [ParsedTerm(text: term.text, isNegated: false, isQuoted: term.isQuoted)])])
                return (NameQuery(request, parsed: parsed), request.matchPath || term.hasPathSeparator,
                        term.endsWithPathSeparator && !term.hasWildcards ? term.text : nil, term.isNegated)
            }
        }
        let columns = conditions.enumerated().map { "(\($0.element)) AS g\($0.offset)" }.joined(separator: ", ")
        let allowed = conditions.indices.map { "g\($0)" }.joined(separator: " OR ")
        let sql = cte + "SELECT id, parent, name, is_dir, size, modified, \(columns) FROM entries WHERE name != '' AND (\(allowed))"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(searchReader, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw DatabaseError.sql(Self.errorMessage(searchReader), sql: sql)
        }
        defer { sqlite3_finalize(statement) }
        var parentPrefixes: [Int64: String] = [:]
        func fullPath(for row: BareRow) throws -> String {
            if row.parent == 0 { return row.name }
            let prefix: String
            if let cached = parentPrefixes[row.parent] {
                prefix = cached
            } else {
                prefix = try resolvePath(for: row.parent).map { $0 + "/" } ?? ""
                if parentPrefixes.count == 4_096 { parentPrefixes.removeAll(keepingCapacity: true) }
                parentPrefixes[row.parent] = prefix
            }
            return prefix.isEmpty ? "" : prefix + row.name
        }

        var selected = makeSortedPage(request)
        while try stepSearch(statement) == SQLITE_ROW {
            let row = Self.bareRow(statement)
            guard request.includeHidden || !row.name.hasPrefix("."),
                  request.kind != .files || !row.isDir, request.kind != .folders || row.isDir else { continue }
            var path: String?
            if usesRegex {
                if request.matchPath { path = try fullPath(for: row) }
                guard regexBox.matches(request.matchPath ? path! : row.name) else { continue }
            }
            for (index, group) in query.groups.enumerated() {
                guard sqlite3_column_int(statement, Int32(6 + index)) != 0,
                      group.filters.allSatisfy({ $0.matches(name: row.name, isDirectory: row.isDir, size: row.size, modified: row.modified) }) else { continue }
                var matched = true
                for (matcher, usesPath, prefix, negated) in matchers[index] {
                    if usesPath && path == nil { path = try fullPath(for: row) }
                    let target = usesPath ? path! : row.name
                    let found: Bool
                    if let prefix {
                        found = request.matchCase ? target.hasPrefix(prefix) : target.lowercased().hasPrefix(prefix.lowercased())
                    } else {
                        found = matcher.matches(target)
                    }
                    if negated ? found : !found { matched = false; break }
                }
                if matched { try selected.append(row); break }
            }
        }
        return try result(for: &selected)
    }

    private func rangeSQL(_ range: FilterQuery.NumericRange, column: String) -> String {
        var conditions: [String] = []
        if range.minimum.isFinite { conditions.append("\(column) \(range.includesMinimum ? ">=" : ">") \(range.minimum)") }
        if range.maximum.isFinite { conditions.append("\(column) \(range.includesMaximum ? "<=" : "<") \(range.maximum)") }
        let condition = conditions.isEmpty ? "1" : conditions.joined(separator: " AND ")
        return range.inverted ? "NOT (\(condition))" : condition
    }

    static func recursiveFolderScopeSQL(_ scope: String, anchors: Set<Int64>) -> String {
        let ids = anchors.sorted().map(String.init).joined(separator: ",")
        return """
        \(scope)(id) AS (
            SELECT id FROM entries WHERE id IN (\(ids))
            UNION
            SELECT child.id FROM \(scope) scope
            CROSS JOIN entries child INDEXED BY entries_parent_name
            WHERE child.parent = scope.id AND child.is_dir = 1
        )
        """
    }

    private func loadFolderScope(_ key: FolderScope.Key) throws -> FolderScope {
        var parents = Set<Int64>()
        var included = Set<Int64>()
        for path in key.paths {
            let roots = try scopeRoots(path: path, recursive: key.recursive, matchCase: key.matchCase)
            parents.formUnion(roots.folders)
            included.formUnion(roots.included)
        }
        return FolderScope(parents: parents, included: included)
    }

    private func scopeRoots(path: String, recursive: Bool, matchCase: Bool) throws -> (folders: [Int64], included: [Int64]) {
        func components(_ path: String) -> [String] { path.split(separator: "/").map { matchCase ? String($0) : $0.lowercased() } }
        func directories(parent: Int64) throws -> [(Int64, String)] {
            let sql = "SELECT id, name FROM entries WHERE parent = ?1 AND is_dir = 1"
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(searchReader, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw DatabaseError.sql(Self.errorMessage(searchReader), sql: sql)
            }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, parent)
            var result: [(Int64, String)] = []
            while try stepSearch(statement) == SQLITE_ROW {
                result.append((sqlite3_column_int64(statement, 0), String(cString: sqlite3_column_text(statement, 1))))
            }
            return result
        }
        let target = components(path)
        var folders: [Int64] = []
        var included: [Int64] = []
        for (id, name) in try directories(parent: 0) {
            let root = components(name)
            if root.count > target.count, Array(root.prefix(target.count)) == target {
                if recursive || root.count == target.count + 1 { included.append(id) }
            } else if target.count >= root.count, Array(target.prefix(root.count)) == root {
                var parents = [id]
                for component in target.dropFirst(root.count) {
                    var next: [Int64] = []
                    for parent in parents {
                        for (child, name) in try directories(parent: parent) where (matchCase ? name : name.lowercased()) == component { next.append(child) }
                    }
                    parents = next
                    if parents.isEmpty { break }
                }
                folders.append(contentsOf: parents)
            }
        }
        return (folders, included)
    }

    private func nameSearch(_ request: SearchRequest, useMemory: Bool, parsed: ParsedQuery? = nil) throws -> SearchResult {
        let query = NameQuery(request, parsed: parsed)
        if useMemory {
            try refreshMemoryIndex()
            guard let memoryRows else { return SearchResult(entries: [], total: 0, elapsedMS: 0) }
            let selected = try memoryRows.select(request: request, cancellation: searchCancellation, parsedQuery: parsed,
                                                 pathIndex: { try self.pathSortIndex() })
            let paths = try materializePaths(ids: selected.rows.map { $0.0.id })
            let entries = selected.rows.map { row, name in
                Entry(id: row.id, path: paths[row.id] ?? name, name: name, isDirectory: row.isDirectory,
                      size: row.size, modified: Date(timeIntervalSince1970: row.modified))
            }
            return SearchResult(entries: entries, total: selected.total, elapsedMS: 0)
        }
        let sql = "SELECT id, parent, name, is_dir, size, modified FROM entries WHERE name != ''"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(searchReader, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw DatabaseError.sql(Self.errorMessage(searchReader), sql: sql)
        }
        defer { sqlite3_finalize(statement) }
        var selected = makeSortedPage(request)
        while try stepSearch(statement) == SQLITE_ROW {
            let row = Self.bareRow(statement)
            guard !row.name.isEmpty,
                  request.includeHidden || !row.name.hasPrefix("."),
                  request.kind != .files || !row.isDir,
                  request.kind != .folders || row.isDir else { continue }
            if query.matches(row.name) { try selected.append(row) }
        }
        return try result(for: &selected)
    }

    private func result(for selected: inout SortedPage) throws -> SearchResult {
        try searchCancellation?.check()
        let rows = try selected.page()
        let paths = try materializePaths(ids: rows.map(\.id))
        let entries = rows.map { row in
            Entry(id: row.id, path: paths[row.id] ?? row.name, name: row.name, isDirectory: row.isDir,
                  size: row.size, modified: Date(timeIntervalSince1970: row.modified))
        }
        return SearchResult(entries: entries, total: selected.total, elapsedMS: 0)
    }

    private func makeSortedPage(_ request: SearchRequest) -> SortedPage {
        let direction: ComparisonResult = request.ascending ? .orderedAscending : .orderedDescending
        var paths: PathSortIndex?
        var comparisons = 0
        return SortedPage(request) { left, right in
            comparisons += 1
            if comparisons % 4096 == 0 { try self.searchCancellation?.check() }
            let order: ComparisonResult
            switch request.sortKey {
            case .name: order = left.name.compare(right.name, options: .caseInsensitive)
            case .path:
                if paths == nil { paths = try self.pathSortIndex() }
                order = paths!.compare(leftParent: left.parent, leftName: left.name, rightParent: right.parent, rightName: right.name)
            case .size: order = left.size == right.size ? .orderedSame : (left.size < right.size ? .orderedAscending : .orderedDescending)
            case .kind: order = left.isDir == right.isDir ? .orderedSame : (!left.isDir ? .orderedAscending : .orderedDescending)
            case .modified: order = left.modified == right.modified ? .orderedSame : (left.modified < right.modified ? .orderedAscending : .orderedDescending)
            }
            if order == .orderedSame {
                if request.sortKey != .name {
                    let nameOrder = left.name.compare(right.name, options: .caseInsensitive)
                    if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
                }
                return left.id < right.id
            }
            return order == direction
        }
    }

    private struct SortedPage {
        private let offset: Int
        private let limit: Int
        private let prefixLimit: Int?
        private let precedes: (BareRow, BareRow) throws -> Bool
        private var rows: [BareRow] = []
        private(set) var total = 0

        init(_ request: SearchRequest, precedes: @escaping (BareRow, BareRow) throws -> Bool) {
            offset = max(0, request.offset)
            limit = max(1, min(request.limit, 100_000))
            prefixLimit = offset <= 16_384 - limit ? offset + limit : nil
            self.precedes = precedes
        }

        mutating func append(_ row: BareRow) throws {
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

        mutating func page() throws -> ArraySlice<BareRow> {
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

    private func ftsQueryFor(_ request: SearchRequest) -> String? {
        guard !request.useRegex, !request.matchPath else { return nil }
        let parsed = SearchQueryParser.parse(request.text)
        guard parsed.groups.count == 1, !parsed.groups[0].terms.isEmpty else { return nil }
        for term in parsed.groups[0].terms {
            guard !term.isNegated, !term.hasWildcards, !term.hasPathSeparator else { return nil }
        }
        return parsed.groups[0].terms
            .map { term in
                let escaped = term.text.lowercased().replacingOccurrences(of: "\"", with: "\"\"")
                let star = request.wholeWord ? "" : "*"
                return "\"\(escaped)\"\(star)"
            }
            .joined(separator: " AND ")
    }

    private func recentItems(_ request: SearchRequest, cte: String = "", predicate: String? = nil) throws -> SearchResult {
        var conditions = "name != ''"
        if let predicate { conditions += " AND (\(predicate))" }
        if !request.includeHidden {
            conditions += " AND substr(name, 1, 1) != '.'"
        }
        switch request.kind {
        case .all: break
        case .folders: conditions += " AND is_dir = 1"
        case .files: conditions += " AND is_dir = 0"
        }
        let columns = "id, parent, name, is_dir, size, modified"
        let sort = "ORDER BY modified DESC, id DESC"
        let limit = max(1, min(request.limit, 100_000))
        let offset = max(0, request.offset)
        let page = "\(sort) LIMIT \(limit) OFFSET \(offset)"
        let count = "SELECT count(*) AS total FROM entries WHERE \(conditions)"
        var total = 0
        var rows: [BareRow] = []
        if !cte.isEmpty, offset <= 2_048 - limit {
            let prefixLimit = max(2_048, 4 * (offset + limit))
            let prefix = "SELECT \(columns) FROM entries INDEXED BY entries_modified \(sort) LIMIT \(prefixLimit)"
            let sql = "\(cte.dropLast()), recent_total AS (\(count)), "
                + "recent_page AS (SELECT \(columns) FROM (\(prefix)) WHERE \(conditions) \(page)) "
                + "SELECT \(columns), total FROM recent_total LEFT JOIN recent_page ON true \(sort)"
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(searchReader, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw DatabaseError.sql(Self.errorMessage(searchReader), sql: sql)
            }
            defer { sqlite3_finalize(statement) }
            while try stepSearch(statement) == SQLITE_ROW {
                total = Int(sqlite3_column_int64(statement, 6))
                if sqlite3_column_type(statement, 0) != SQLITE_NULL { rows.append(Self.bareRow(statement)) }
            }
        } else {
            let sql = cte + count
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(searchReader, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw DatabaseError.sql(Self.errorMessage(searchReader), sql: sql)
            }
            defer { sqlite3_finalize(statement) }
            _ = try stepSearch(statement)
            total = Int(sqlite3_column_int64(statement, 0))
        }
        if rows.count < min(limit, max(0, total - offset)) {
            rows = try bareRows(cte + "SELECT \(columns) FROM entries WHERE \(conditions) \(page)")
        }
        let paths = try materializePaths(ids: rows.map(\.id))
        let entries = rows.map { row in
            Entry(id: row.id, path: paths[row.id] ?? row.name, name: row.name, isDirectory: row.isDir, size: row.size, modified: Date(timeIntervalSince1970: row.modified))
        }
        return SearchResult(entries: entries, total: total, elapsedMS: 0)
    }

    private func ftsSearch(_ request: SearchRequest, match: String) throws -> SearchResult {
        var sql = "SELECT entries.id, entries.parent, entries.name, entries.is_dir, entries.size, entries.modified FROM entries "
        sql += "JOIN entries_fts ON entries_fts.rowid = entries.id WHERE entries_fts MATCH ?1"
        if !request.includeHidden {
            sql += " AND substr(entries.name, 1, 1) != '.'"
        }
        switch request.kind {
        case .all: break
        case .folders: sql += " AND entries.is_dir = 1"
        case .files: sql += " AND entries.is_dir = 0"
        }
        if request.sortKey != .path { sql += " ORDER BY \(Self.orderClause(for: request.sortKey, ascending: request.ascending))" }
        if !request.matchCase && request.sortKey != .path {
            sql += " LIMIT \(max(1, min(request.limit, 100_000))) OFFSET \(max(0, request.offset))"
        }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(searchReader, sql, -1, &statement, nil) == SQLITE_OK, let prepared = statement else {
            throw DatabaseError.sql(Self.errorMessage(searchReader), sql: sql)
        }
        defer { sqlite3_finalize(prepared) }
        Self.bindText(prepared, 1, match)

        let sortByPath = request.sortKey == .path
        let caseQuery = request.matchCase ? NameQuery(request) : nil
        let offset = max(0, request.offset)
        let limit = max(1, min(request.limit, 100_000))
        var selected = makeSortedPage(request)
        var rows: [BareRow] = []
        var caseTotal = 0
        while try stepSearch(prepared) == SQLITE_ROW {
            let row = Self.bareRow(prepared)
            if let caseQuery, !caseQuery.matches(row.name) { continue }
            if sortByPath {
                try selected.append(row)
            } else if caseQuery != nil {
                if caseTotal >= offset && rows.count < limit { rows.append(row) }
                caseTotal += 1
            } else {
                rows.append(row)
            }
        }
        if sortByPath { return try result(for: &selected) }
        let total = request.matchCase ? caseTotal : try count(match: match, request: request)
        let paths = try materializePaths(ids: rows.map(\.id))
        let entries = rows.map { row in
            Entry(id: row.id, path: paths[row.id] ?? row.name, name: row.name, isDirectory: row.isDir, size: row.size, modified: Date(timeIntervalSince1970: row.modified))
        }
        return SearchResult(entries: entries, total: total, elapsedMS: 0)
    }

    private func regexSearch(_ request: SearchRequest, useMemory: Bool) throws -> SearchResult {
        if useMemory {
            try refreshMemoryIndex()
            if let memoryRows {
                let run = Self.longestGuaranteedLiteralRun(in: request.text)
                let literal: String? = run.flatMap { candidate in
                    (candidate.count >= 3 && candidate.allSatisfy(\.isASCII)) ? candidate : nil
                }
                let box = regexBox
                let selected = try memoryRows.selectRegex(request: request, cancellation: searchCancellation, literal: literal,
                                                          pathIndex: { try self.pathSortIndex() }) { name in
                    box.matches(name)
                }
                let paths = try materializePaths(ids: selected.rows.map { $0.0.id })
                let entries = selected.rows.map { row, name in
                    Entry(id: row.id, path: paths[row.id] ?? name, name: name, isDirectory: row.isDirectory,
                          size: row.size, modified: Date(timeIntervalSince1970: row.modified))
                }
                return SearchResult(entries: entries, total: selected.total, elapsedMS: 0)
            }
        }

        var selected = makeSortedPage(request)

        if let literal = Self.longestGuaranteedLiteralRun(in: request.text),
           literal.count >= 3,
           literal.allSatisfy({ $0.isASCII }) {
            let escaped = Self.escapeLike(literal.lowercased())
            let unicodeFallback = request.matchCase ? "" : " OR length(CAST(name AS BLOB)) != length(name)"
            var sql = "SELECT id, parent, name, is_dir, size, modified FROM entries WHERE (name LIKE '%\(escaped)%' ESCAPE '\\'\(unicodeFallback))"
            if !request.includeHidden {
                sql += " AND substr(name, 1, 1) != '.'"
            }
            switch request.kind {
            case .all: break
            case .folders: sql += " AND is_dir = 1"
            case .files: sql += " AND is_dir = 0"
            }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(searchReader, sql, -1, &statement, nil) == SQLITE_OK, let prepared = statement else {
                throw DatabaseError.sql(Self.errorMessage(searchReader), sql: sql)
            }
            defer { sqlite3_finalize(prepared) }
            while try stepSearch(prepared) == SQLITE_ROW {
                let row = Self.bareRow(prepared)
                if regexBox.matches(row.name) { try selected.append(row) }
            }
        } else {
            let scanSQL = "SELECT id, parent, name, is_dir, size, modified FROM entries WHERE name != '' ORDER BY id"
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(searchReader, scanSQL, -1, &statement, nil) == SQLITE_OK, let prepared = statement else {
                throw DatabaseError.sql(Self.errorMessage(searchReader), sql: scanSQL)
            }
            defer { sqlite3_finalize(prepared) }
            while try stepSearch(prepared) == SQLITE_ROW {
                let row = Self.bareRow(prepared)
                if !request.includeHidden && row.name.hasPrefix(".") { continue }
                switch request.kind {
                case .all: break
                case .folders where !row.isDir: continue
                case .files where row.isDir: continue
                default: break
                }
                if regexBox.matches(row.name) { try selected.append(row) }
            }
        }

        return try result(for: &selected)
    }

    static func longestGuaranteedLiteralRun(in pattern: String) -> String? {
        let quantifierCharacters = "*+?{"
        let specials = "^$.()[]}"
        let characters = Array(pattern)
        var runs: [(text: String, safe: Bool)] = []
        var current = ""
        var index = 0
        var groupRunStarts: [Int] = []
        var sawAlternation = false
        var sawGroupConstruct = false

        func endRun(safe: Bool = true) {
            if !current.isEmpty {
                runs.append((current, safe))
            }
            current = ""
        }

        while index < characters.count {
            let character = characters[index]
            if character == "\\" {
                guard index + 1 < characters.count else { index += 1; continue }
                let escaped = characters[index + 1]
                if escaped.isLetter || escaped.isNumber {
                    endRun()
                } else {
                    current.append(escaped)
                }
                index += 2
                continue
            }
            if character == "[" {
                endRun()
                var scan = index + 1
                if scan < characters.count && characters[scan] == "^" { scan += 1 }
                if scan < characters.count && characters[scan] == "]" { scan += 1 }
                while scan < characters.count && characters[scan] != "]" {
                    if characters[scan] == "\\" { scan += 1 }
                    scan += 1
                }
                index = min(scan + 1, characters.count)
                continue
            }
            if character == "(" {
                if index + 1 < characters.count && characters[index + 1] == "?" {
                    sawGroupConstruct = true
                }
                endRun()
                groupRunStarts.append(runs.count)
                index += 1
                continue
            }
            if character == "|" {
                sawAlternation = true
                endRun()
                index += 1
                continue
            }
            if quantifierCharacters.contains(character) {
                if !current.isEmpty {
                    current.removeLast()
                }
                endRun()
                if character == "{" {
                    var scan = index + 1
                    while scan < characters.count && characters[scan] != "}" { scan += 1 }
                    index = min(scan + 1, characters.count)
                } else {
                    index += 1
                }
                continue
            }
            if specials.contains(character) {
                let quantifiedGroup = character == ")" && index + 1 < characters.count && quantifierCharacters.contains(characters[index + 1])
                endRun(safe: !quantifiedGroup)
                if character == ")", let start = groupRunStarts.popLast(), quantifiedGroup {
                    for run in start..<runs.count { runs[run].safe = false }
                }
                index += 1
                continue
            }
            if character.isLetter || character.isNumber || character == " " || character == "_" {
                current.append(character)
                index += 1
                continue
            }
            endRun()
            index += 1
        }
        endRun()

        if sawAlternation || sawGroupConstruct { return nil }
        let best = runs.filter(\.safe).map(\.text).max(by: { $0.count < $1.count })
        guard let best, best.count >= 3 else { return nil }
        return best
    }

    private func scanSearch(_ request: SearchRequest, useRegex: Bool) throws -> SearchResult {
        let parsed = SearchQueryParser.parse(request.text)
        let patternCache = PatternCache()
        let matchCase = request.matchCase
        let wholeWord = request.wholeWord

        func termRegex(_ pattern: String, caseSensitive: Bool) -> NSRegularExpression? {
            patternCache.regex(for: pattern, options: caseSensitive ? [] : [.caseInsensitive])
        }

        func termMatches(_ term: ParsedTerm, name: String, fullPath: String) -> Bool {
            let usePath = request.matchPath || term.hasPathSeparator
            if term.hasWildcards {
                var pattern = "^"
                for character in term.text {
                    switch character {
                    case "*": pattern += ".*"
                    case "?": pattern += "."
                    default: pattern += NSRegularExpression.escapedPattern(for: String(character))
                    }
                }
                pattern += "$"
                guard let regex = termRegex(pattern, caseSensitive: matchCase) else { return false }
                let target = usePath ? fullPath : name
                let range = NSRange(target.startIndex..., in: target)
                return regex.firstMatch(in: target, options: [], range: range) != nil
            }

            if term.endsWithPathSeparator {
                let prefix = matchCase ? term.text : term.text.lowercased()
                let subject = matchCase ? fullPath : fullPath.lowercased()
                return subject.hasPrefix(prefix)
            }

            let target = usePath ? fullPath : name

            if wholeWord {
                let escaped = NSRegularExpression.escapedPattern(for: term.text)
                let pattern = "(?<![\\p{L}\\p{N}_])" + escaped + "(?![\\p{L}\\p{N}_])"
                guard let regex = termRegex(pattern, caseSensitive: matchCase) else { return false }
                let range = NSRange(target.startIndex..., in: target)
                return regex.firstMatch(in: target, options: [], range: range) != nil
            }

            let needle = matchCase ? term.text : term.text.lowercased()
            let subject = matchCase ? target : target.lowercased()
            return subject.contains(needle)
        }

        func rowMatches(name: String, fullPath: String) -> Bool {
            parsed.groups.contains { group in
                group.terms.allSatisfy { term in
                    let matched = termMatches(term, name: name, fullPath: fullPath)
                    return term.isNegated ? !matched : matched
                }
            }
        }

        let sql = "SELECT id, parent, name, is_dir, size, modified FROM entries WHERE name != '' ORDER BY id"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(searchReader, sql, -1, &statement, nil) == SQLITE_OK, let prepared = statement else {
            throw DatabaseError.sql(Self.errorMessage(searchReader), sql: sql)
        }
        defer { sqlite3_finalize(prepared) }

        let needsPaths = request.matchPath || parsed.groups.contains { $0.terms.contains { $0.hasPathSeparator } }
        var dirPaths: [Int64: String] = [:]
        var selected = makeSortedPage(request)

        func dirPath(for id: Int64) throws -> String {
            if id == 0 { return "" }
            if let cached = dirPaths[id] { return cached }
            let path = try resolvePath(for: id) ?? ""
            dirPaths[id] = path
            return path
        }

        while try stepSearch(prepared) == SQLITE_ROW {
            let row = Self.bareRow(prepared)
            if !request.includeHidden && row.name.hasPrefix(".") { continue }
            switch request.kind {
            case .all: break
            case .folders where !row.isDir: continue
            case .files where row.isDir: continue
            default: break
            }

            let parentPath = needsPaths ? try dirPath(for: row.parent) : ""
            let fullPath = parentPath.isEmpty ? "/" + row.name : parentPath + "/" + row.name

            let matched = useRegex ? regexBox.matches(fullPath) : rowMatches(name: row.name, fullPath: fullPath)
            guard matched else { continue }
            try selected.append(row)
        }
        return try result(for: &selected)
    }

    private func resolvePath(for id: Int64) throws -> String? {
        let sql = """
        WITH RECURSIVE up(parent, path) AS (
            SELECT parent, name FROM entries WHERE id = ?1
            UNION ALL
            SELECT e.parent, e.name || '/' || up.path FROM entries e JOIN up ON up.parent = e.id
        )
        SELECT path FROM up WHERE parent = 0
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(searchReader, sql, -1, &statement, nil) == SQLITE_OK, let prepared = statement else {
            throw DatabaseError.sql(Self.errorMessage(searchReader), sql: sql)
        }
        defer { sqlite3_finalize(prepared) }
        sqlite3_bind_int64(prepared, 1, id)
        guard try stepSearch(prepared) == SQLITE_ROW else { return nil }
        return sqlite3_column_text(prepared, 0).map { String(cString: $0) }
    }

    private func materializePaths(ids: [Int64]) throws -> [Int64: String] {
        guard !ids.isEmpty else { return [:] }
        var paths: [Int64: String] = [:]
        let sql = """
        WITH RECURSIVE up(origin, parent, path) AS (
            SELECT id, parent, name FROM entries WHERE id IN
        """
        for chunk in ids.chunked(into: 500) {
            let placeholders = (1...chunk.count).map { "?\($0)" }.joined(separator: ", ")
            let fullSQL = """
            \(sql) (\(placeholders))
            UNION ALL
            SELECT up.origin, e.parent, e.name || '/' || up.path FROM entries e JOIN up ON up.parent = e.id
            )
            SELECT origin, path FROM up WHERE parent = 0
            """
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(searchReader, fullSQL, -1, &statement, nil) == SQLITE_OK, let prepared = statement else {
                throw DatabaseError.sql(Self.errorMessage(searchReader), sql: fullSQL)
            }
            defer { sqlite3_finalize(prepared) }
            for (index, id) in chunk.enumerated() {
                sqlite3_bind_int64(prepared, Int32(index + 1), id)
            }
            while try stepSearch(prepared) == SQLITE_ROW {
                let origin = sqlite3_column_int64(prepared, 0)
                let path = sqlite3_column_text(prepared, 1).map { String(cString: $0) } ?? ""
                paths[origin] = path
            }
        }
        return paths
    }

    private func bareRows(_ sql: String) throws -> [(id: Int64, parent: Int64, name: String, isDir: Bool, size: Int64, modified: Double)] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(searchReader, sql, -1, &statement, nil) == SQLITE_OK, let prepared = statement else {
            throw DatabaseError.sql(Self.errorMessage(searchReader), sql: sql)
        }
        defer { sqlite3_finalize(prepared) }
        var rows: [(id: Int64, parent: Int64, name: String, isDir: Bool, size: Int64, modified: Double)] = []
        while try stepSearch(prepared) == SQLITE_ROW {
            rows.append(Self.bareRow(prepared))
        }
        return rows
    }

    private static func bareRow(_ statement: OpaquePointer) -> (id: Int64, parent: Int64, name: String, isDir: Bool, size: Int64, modified: Double) {
        let id = sqlite3_column_int64(statement, 0)
        let parent = sqlite3_column_int64(statement, 1)
        let name = sqlite3_column_text(statement, 2).map { String(cString: $0) } ?? ""
        let isDir = sqlite3_column_int(statement, 3) != 0
        let size = sqlite3_column_int64(statement, 4)
        let modified = sqlite3_column_int64(statement, 5)
        return (id, parent, name, isDir, size, Double(modified))
    }

    private func count(match: String, request: SearchRequest) throws -> Int {
        var sql = "SELECT COUNT(entries.id) FROM entries JOIN entries_fts ON entries_fts.rowid = entries.id WHERE entries_fts MATCH ?1"
        if !request.includeHidden { sql += " AND substr(entries.name, 1, 1) != '.'" }
        switch request.kind {
        case .all: break
        case .folders: sql += " AND entries.is_dir = 1"
        case .files: sql += " AND entries.is_dir = 0"
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(searchReader, sql, -1, &statement, nil) == SQLITE_OK, let prepared = statement else {
            throw DatabaseError.sql(Self.errorMessage(searchReader), sql: sql)
        }
        defer { sqlite3_finalize(prepared) }
        Self.bindText(prepared, 1, match)
        guard try stepSearch(prepared) == SQLITE_ROW else {
            throw DatabaseError.sql(Self.errorMessage(searchReader), sql: sql)
        }
        return Int(sqlite3_column_int64(prepared, 0))
    }

    private static func orderClause(for key: SortKey, ascending: Bool) -> String {
        let direction = ascending ? "ASC" : "DESC"
        switch key {
        case .name: return "entries.name COLLATE NOCASE \(direction), entries.id ASC"
        case .path: return "entries.id \(direction)"
        case .size: return "entries.size \(direction), entries.name COLLATE NOCASE ASC"
        case .kind: return "entries.is_dir \(direction), entries.name COLLATE NOCASE ASC"
        case .modified: return "entries.modified \(direction), entries.name COLLATE NOCASE ASC"
        }
    }
}

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        return stride(from: 0, to: count, by: size).map {
            Array(self[$0..<Swift.min($0 + size, count)])
        }
    }
}
