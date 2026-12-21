import AppKit
import EverywhereCore

struct TrashRequest {
    private enum TrashError: LocalizedError {
        case notAFile
        case replaced

        var errorDescription: String? {
            switch self {
            case .notAFile: return "Only files and symbolic links can be moved to the Trash."
            case .replaced: return "The file has changed. Refresh the index and review the file before trying again."
            }
        }
    }

    private struct FileIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
        let created: time_t
        let nanoseconds: Int

        init(_ entry: Entry) throws {
            var info = stat()
            guard lstat(entry.path, &info) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            let kind = info.st_mode & S_IFMT
            guard kind == S_IFREG || kind == S_IFLNK else { throw TrashError.notAFile }
            guard kind != S_IFREG || info.st_size == entry.size,
                  Double(info.st_mtimespec.tv_sec) == entry.modified.timeIntervalSince1970.rounded(.towardZero)
            else { throw TrashError.replaced }
            device = info.st_dev
            inode = info.st_ino
            created = info.st_birthtimespec.tv_sec
            nanoseconds = info.st_birthtimespec.tv_nsec
        }
    }

    struct Outcome {
        var moved: [Entry] = []
        var failures: [String] = []
    }

    private var targets: [(entry: Entry, identity: FileIdentity)] = []
    private(set) var failures: [String] = []

    static func isEligible(_ entry: Entry) -> Bool {
        !entry.isDirectory && entry.path.hasPrefix("/") && !entry.path.contains("\0")
            && !entry.path.split(separator: "/").dropLast().contains {
                $0 == "." || $0 == ".." || $0 == ".Trash" || $0 == ".Trashes"
            }
    }

    init?(_ entries: [Entry]) {
        guard !entries.isEmpty, entries.allSatisfy(Self.isEligible) else { return nil }
        for entry in entries {
            do {
                targets.append((entry, try FileIdentity(entry)))
            } catch {
                failures.append("\(entry.path)\n\(error.localizedDescription)")
            }
        }
    }

    @MainActor
    func confirmationAlert() -> NSAlert? {
        guard !targets.isEmpty else { return nil }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = targets.count == 1
            ? "Move “\(targets[0].entry.name)” to the Trash?"
            : "Move \(targets.count) files to the Trash?"
        var details = targets.map(\.entry.path)
        if !failures.isEmpty {
            details.append(failures.count == 1 ? "One other file will be skipped." : "\(failures.count) other files will be skipped.")
        }
        Self.showDetails(details, in: alert)
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let move = alert.addButton(withTitle: "Move to Trash")
        move.hasDestructiveAction = true
        move.keyEquivalent = ""
        return alert
    }

    func move(after response: NSApplication.ModalResponse, using trash: (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }) -> Outcome {
        guard response == .alertSecondButtonReturn else { return Outcome() }
        var outcome = Outcome(failures: failures)
        for (entry, identity) in targets {
            do {
                guard try identity == FileIdentity(entry) else { throw TrashError.replaced }
                try trash(URL(fileURLWithPath: entry.path, isDirectory: false))
                outcome.moved.append(entry)
            } catch {
                outcome.failures.append("\(entry.path)\n\(error.localizedDescription)")
            }
        }
        return outcome
    }

    @MainActor
    static func showDetails(_ details: [String], in alert: NSAlert) {
        if details.count == 1 {
            alert.informativeText = details[0]
            return
        }
        let scroll = NSTextView.scrollableTextView()
        scroll.frame.size = NSSize(width: 380, height: min(180, 48 * details.count))
        guard let text = scroll.documentView as? NSTextView else { return }
        text.isEditable = false
        text.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        text.string = details.joined(separator: "\n\n")
        alert.accessoryView = scroll
    }
}
