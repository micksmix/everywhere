import CoreServices
import Foundation

struct IndexedMetadata: Equatable, Hashable, Sendable {
    var created: Int64?
    var flags: Int32 = 0
    var tags: [String]?
    var lastOpened: Int64?

    static let symlink: Int32 = 1
    static let executable: Int32 = 2
    static let alias: Int32 = 4
    static let hidden: Int32 = 8
    static let package: Int32 = 16

    var isSymlink: Bool { flags & Self.symlink != 0 }
    var isExecutable: Bool { flags & Self.executable != 0 }
    var isAlias: Bool { flags & Self.alias != 0 }
    var isHidden: Bool { flags & Self.hidden != 0 }
    var isPackage: Bool { flags & Self.package != 0 }
}

extension IndexedMetadata {
    init(item: DirectoryReader.Item, path: String, indexFinderMetadata: Bool) {
        self.init(created: item.created)
        if item.isSymlink { flags |= Self.symlink }
        if item.isRegular && item.accessMask & 0o111 != 0 { flags |= Self.executable }
        if item.isRegular && item.finderFlags & 0x8000 != 0 { flags |= Self.alias }
        if item.fileFlags & UInt32(UF_HIDDEN) != 0 || item.finderFlags & 0x4000 != 0 { flags |= Self.hidden }
        if item.isDir && item.finderFlags & 0x2000 != 0 { flags |= Self.package }

        guard indexFinderMetadata, item.isRegular || item.isDir else { return }
        autoreleasepool {
            let url = URL(fileURLWithPath: path, isDirectory: item.isDir)
            if let values = try? url.resourceValues(forKeys: [.tagNamesKey]) {
                tags = values.tagNames ?? []
            }
            if let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL),
               let date = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date {
                lastOpened = Int64(exactly: date.timeIntervalSince1970.rounded(.towardZero))
            }
        }
    }
}
