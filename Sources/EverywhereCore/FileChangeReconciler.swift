import Foundation

final class FileChangeReconciler: IndexEngine {
    enum Source {
        case filesystem
        case spotlight
    }

    func run(paths: [String], source: Source = .filesystem, isCancelled: @escaping @Sendable () -> Bool) throws {
        var parents: [String: Int64] = [:]
        var fallback: [String: Bool] = [:]
        var deletes: [Int64] = []
        for path in paths.sorted() {
            if isCancelled() { return }
            if config.ignores(path: path) { continue }
            guard try config.validateLocation(at: path) else { continue }
            let parent = (path as NSString).deletingLastPathComponent
            let parentID: Int64
            if let cached = parents[parent] {
                parentID = cached
            } else if let ancestor = try db.indexedDirectoryAncestor(path: parent, roots: config.roots) {
                guard ancestor.path == parent else {
                    if source == .spotlight { continue }
                    fallback[ancestor.path] = fallback[ancestor.path] ?? false
                    continue
                }
                parentID = ancestor.id
                parents[parent] = parentID
            } else {
                if source == .spotlight { continue }
                if let root = config.roots.filter({ IndexedVolume.contains($0, path) })
                    .min(by: { $0.count < $1.count }) {
                    fallback[root] = fallback[root] ?? false
                }
                continue
            }
            let name = (path as NSString).lastPathComponent
            let row = try db.child(ofParent: parentID, name: name)
            bump { $0.scannedItems += 1 }
            guard let info = Walk.lstatInfo(path, name: name) else {
                let error = errno
                if source == .spotlight { continue }
                guard try config.validateLocation(at: parent) else { continue }
                guard error == ENOENT || error == ENOTDIR else {
                    bump { $0.skipped += 1 }
                    continue
                }
                if let row {
                    guard !config.protectsUnavailableDescendant(of: path) else { continue }
                    if row.isDirectory { try db.deleteSubtree(id: row.id) }
                    else {
                        deletes.append(row.id)
                        if deletes.count >= config.batchSize {
                            try db.deleteIDs(deletes)
                            deletes.removeAll(keepingCapacity: true)
                        }
                    }
                    bump { $0.deleted += 1 }
                }
                continue
            }
            if source == .spotlight && (!info.isRegular || row?.isDirectory == true) { continue }
            if info.isDir {
                fallback[parent] = true
                continue
            }
            if let row, row.isDirectory {
                guard !config.protectsUnavailableDescendant(of: path) else { continue }
                try db.deleteSubtree(id: row.id)
                bump { $0.deleted += 1 }
            }
            let modified = Double(Int64(info.modified))
            let metadata = IndexedMetadata(item: info, path: path, indexFinderMetadata: config.indexFinderMetadata)
            if let row, !row.isDirectory, row.size == info.size,
               row.modified.timeIntervalSince1970 == modified, row.metadata == metadata { continue }
            var indexRow = IndexRow(id: try row?.id ?? takeID(), parent: parentID, name: name,
                                    isDir: false, size: info.size, modified: modified)
            indexRow.metadata = metadata
            try buffer.add(indexRow)
            bump {
                $0.rows += 1
                $0.files += 1
            }
        }
        if isCancelled() { return }
        try buffer.flush()
        try db.deleteIDs(deletes)
        let recursive = fallback.filter(\.value).map(\.key)
        let shallow = fallback.filter { !$0.value }.map(\.key).filter { path in
            !recursive.contains { IndexedVolume.contains($0, path) }
        }
        for (roots, scanKnown) in [(recursive, true), (shallow, false)] where !roots.isEmpty {
            if isCancelled() { return }
            let reconciler = Reconciler(db: db, config: config, roots: roots,
                                        skipUnchangedDirs: false, scanKnownSubdirectories: scanKnown)
            try reconciler.run(isCancelled: isCancelled)
            bump { $0.add(reconciler.snapshot) }
        }
    }
}
