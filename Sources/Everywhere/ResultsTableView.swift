import SwiftUI
import AppKit
import Quartz
import UniformTypeIdentifiers
import EverywhereCore

struct ResultsTableView: NSViewRepresentable {
    @EnvironmentObject var viewModel: ContentViewModel
    @ObservedObject var pathAliasSettings: PathAliasSettings

    func makeCoordinator() -> Coordinator {
        Coordinator(viewModel: viewModel, pathAliasSettings: pathAliasSettings)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let (scroll, table) = Self.makeScrollableTable()
        table.autosaveName = "EverywhereResults"
        table.autosaveTableColumns = true
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.target = context.coordinator
        table.action = #selector(Coordinator.singleClicked(_:))
        table.doubleAction = #selector(Coordinator.doubleClicked(_:))
        context.coordinator.attach(table: table)
        table.previewItems = { [weak viewModel] in
            guard let viewModel else { return [] }
            return viewModel.selectedEntries.filter { viewModel.isAvailable($0) }
        }
        viewModel.previewSelection = { [weak table, weak viewModel] in
            guard let viewModel, viewModel.requireAvailable(viewModel.selectedEntries) else { return }
            viewModel.rememberSearch()
            table?.togglePreview()
        }
        table.menu = context.coordinator.makeContextMenu()
        return scroll
    }

    static func makeScrollableTable() -> (NSScrollView, FSTableView) {
        let table = FSTableView()
        table.headerView = NSTableHeaderView()
        table.rowHeight = 22
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.setAccessibilityLabel("Search results")

        let specs: [(id: String, title: String, width: CGFloat, minWidth: CGFloat)] = [
            ("name", "Name", 280, 120),
            ("path", "Path", 340, 120),
            ("size", "Size", 90, 60),
            ("kind", "Kind", 100, 60),
            ("modified", "Date Modified", 160, 110)
        ]

        for spec in specs {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(spec.id))
            column.title = spec.title
            column.width = spec.width
            column.minWidth = spec.minWidth
            column.maxWidth = 10_000
            column.resizingMask = .userResizingMask
            if spec.id == "name" || spec.id == "path" {
                column.sortDescriptorPrototype = NSSortDescriptor(key: spec.id, ascending: true, selector: #selector(NSString.compare(_:)))
            } else {
                column.sortDescriptorPrototype = NSSortDescriptor(key: spec.id, ascending: true)
            }
            table.addTableColumn(column)
        }

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        return (scroll, table)
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let table = scrollView.documentView as? FSTableView else { return }
        context.coordinator.sync(table: table)
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        private let viewModel: ContentViewModel
        private let pathAliasSettings: PathAliasSettings
        private weak var tableView: FSTableView?
        private var lastResults: [Entry] = []
        private var lastResultsGeneration: UInt64?
        private var syncingSortDescriptors = false
        private var lastAvailabilityRevision: UInt64 = 0
        private var lastHighlightRequest = SearchRequest()
        private var lastPathAliases: [PathAlias] = []
        private var highlights: SearchHighlights
        private var pendingFirstResultGeneration: UInt64?

        private static let iconCache = NSCache<NSString, NSImage>()

        private static let dateFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .short
            formatter.timeStyle = .short
            return formatter
        }()

        init(viewModel: ContentViewModel, pathAliasSettings: PathAliasSettings) {
            self.viewModel = viewModel
            self.pathAliasSettings = pathAliasSettings
            highlights = SearchHighlights(request: viewModel.displayedRequest)
        }

        func attach(table: FSTableView) {
            tableView = table
            viewModel.focusResults = { [weak self] in self?.focusResults() }
            table.onCancelPendingSelection = { [weak self] in self?.pendingFirstResultGeneration = nil }
            table.onEnter = { [weak self] in
                guard let self, self.canUseDisplayedRows else { return }
                self.viewModel.openSelection(requiringSelection: true)
            }
            table.onMoveToTrash = { [weak self] in
                guard let self, let window = self.tableView?.window else { return }
                self.viewModel.confirmMoveToTrash(self.actionEntries(), in: window)
            }
            table.onCopyFiles = { [weak self] in
                guard let self else { return }
                self.copyFiles(self.actionEntries())
            }
            table.onCopyPaths = { [weak self] in
                guard let self else { return }
                self.viewModel.copyPath(self.actionEntries())
            }
            table.canCopyFiles = { [weak self] in
                guard let self else { return false }
                let entries = self.actionEntries()
                return !entries.isEmpty && entries.allSatisfy { self.viewModel.isAvailable($0) }
            }
            table.canCopyPaths = { [weak self] in
                !(self?.actionEntries().isEmpty ?? true)
            }
        }

        private var canUseDisplayedRows: Bool {
            pendingFirstResultGeneration == nil && viewModel.resultsAreCurrent
                && lastResults == viewModel.results && lastHighlightRequest == viewModel.displayedRequest
        }

        private func actionEntries(includingClickedRow: Bool = false) -> [Entry] {
            guard let table = tableView, canUseDisplayedRows else { return [] }
            if includingClickedRow, lastResults.indices.contains(table.clickedRow),
               !table.selectedRowIndexes.contains(table.clickedRow) {
                return [lastResults[table.clickedRow]]
            }
            return table.selectedRowIndexes.compactMap { row in
                lastResults.indices.contains(row) ? lastResults[row] : nil
            }
        }

        private func copyFiles(_ entries: [Entry]) {
            guard !entries.isEmpty, viewModel.requireAvailable(entries) else { return }
            FileClipboard.copyFiles(entries.map(\.path))
        }

        private func focusResults() {
            guard let table = tableView, let window = table.window else { return }
            pendingFirstResultGeneration = nil
            sync(table: table)
            guard window.makeFirstResponder(table) else { return }
            viewModel.selection = []
            table.deselectAll(nil)
            pendingFirstResultGeneration = viewModel.resultsGeneration
            selectFirstResultIfReady(in: table)
        }

        private func selectFirstResultIfReady(in table: FSTableView) {
            guard let generation = pendingFirstResultGeneration else { return }
            guard generation == viewModel.resultsGeneration, table.window?.firstResponder === table else {
                pendingFirstResultGeneration = nil
                return
            }
            guard viewModel.resultsAreCurrent, lastResults == viewModel.results,
                  lastHighlightRequest == viewModel.displayedRequest else { return }
            pendingFirstResultGeneration = nil
            let indexes = viewModel.results.isEmpty ? IndexSet() : IndexSet(integer: 0)
            table.selectRowIndexes(indexes, byExtendingSelection: false)
            if !indexes.isEmpty { table.scrollRowToVisible(0) }
        }

        func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
            DispatchQueue.main.async { [weak self] in
                self?.viewModel.loadMoreResults(after: row)
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            viewModel.results.count
        }

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            guard canUseDisplayedRows, lastResults.indices.contains(row) else { return nil }
            let entry = lastResults[row]
            guard viewModel.isAvailable(entry) else { return nil }
            return NSURL(fileURLWithPath: entry.path, isDirectory: entry.isDirectory)
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0, row < viewModel.results.count, let column = tableColumn else { return nil }
            let entry = viewModel.results[row]
            let columnID = column.identifier.rawValue

            if let cell = tableView.makeView(withIdentifier: column.identifier, owner: self) as? NSTableCellView {
                cell.textField?.attributedStringValue = highlightedText(for: entry, columnID: columnID)
                cell.toolTip = viewModel.isAvailable(entry) ? entry.path : "Offline — reconnect this location to open the item.\n" + entry.path
                if columnID == "name" { cell.imageView?.image = Self.icon(for: entry) }
                return cell
            }

            let text = NSTextField(labelWithString: "")
            text.attributedStringValue = highlightedText(for: entry, columnID: columnID)
            text.lineBreakMode = .byTruncatingMiddle
            text.maximumNumberOfLines = 1
            text.cell?.wraps = false
            text.cell?.isScrollable = false
            text.cell?.usesSingleLineMode = true
            text.translatesAutoresizingMaskIntoConstraints = false
            text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            if columnID == "path" {
                text.textColor = .secondaryLabelColor
            }
            if columnID == "size" || columnID == "modified" {
                text.alignment = .right
            }

            let cell = NSTableCellView()
            cell.identifier = column.identifier
            cell.toolTip = viewModel.isAvailable(entry) ? entry.path : "Offline — reconnect this location to open the item.\n" + entry.path
            cell.textField = text
            if columnID == "name" {
                let iconView = NSImageView(image: Self.icon(for: entry))
                iconView.translatesAutoresizingMaskIntoConstraints = false
                cell.imageView = iconView
                cell.addSubview(iconView)
                cell.addSubview(text)
                NSLayoutConstraint.activate([
                    iconView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                    iconView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    iconView.widthAnchor.constraint(equalToConstant: 16),
                    iconView.heightAnchor.constraint(equalToConstant: 16),
                    text.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
                    text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                    text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
                ])
            } else {
                cell.addSubview(text)
                NSLayoutConstraint.activate([
                    text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                    text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                    text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
                ])
            }
            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard let table = notification.object as? NSTableView else { return }
            viewModel.selection = selectedIDs(in: table)
            (table as? FSTableView)?.refreshPreview()
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !syncingSortDescriptors else { return }
            viewModel.apply(sortDescriptors: tableView.sortDescriptors)
        }

        private func highlightedText(for entry: Entry, columnID: String) -> NSAttributedString {
            let offline = !viewModel.isAvailable(entry)
            let isPath = columnID == "path"
            let (value, sourcePrefixLength, displayPrefixLength) = isPath
                ? pathAliasSettings.presentation(for: entry.path)
                : (displayText(for: entry, columnID: columnID) + (offline && columnID == "name" ? " (Offline)" : ""), 0, 0)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingMiddle
            paragraph.alignment = columnID == "size" || columnID == "modified" ? .right : .left
            let result = NSMutableAttributedString(string: value, attributes: [.paragraphStyle: paragraph,
                .foregroundColor: offline || isPath ? NSColor.secondaryLabelColor : NSColor.labelColor])
            guard columnID == "name" || isPath else { return result }
            for range in highlights.ranges(in: isPath ? entry.path : value, path: isPath) {
                let start = max(range.location, sourcePrefixLength)
                let end = NSMaxRange(range)
                guard end > start else { continue }
                let displayRange = NSRange(location: start - sourcePrefixLength + displayPrefixLength, length: end - start)
                result.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize), range: displayRange)
            }
            return result
        }

        private func displayText(for entry: Entry, columnID: String) -> String {
            switch columnID {
            case "name": return entry.name
            case "size":
                if entry.isDirectory && lastHighlightRequest.structured?.calculateFolderSizes != true { return "" }
                return ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)
            case "kind": return entry.kind
            case "modified": return Self.dateFormatter.string(from: entry.modified)
            default: return ""
            }
        }

        static func icon(for entry: Entry) -> NSImage {
            let extensionKey = (entry.name as NSString).pathExtension.lowercased()
            let key = (entry.isDirectory ? "__folder" : "ext:\(extensionKey)") as NSString
            if let cached = iconCache.object(forKey: key) { return cached }
            let base: NSImage
            if entry.isDirectory {
                base = NSWorkspace.shared.icon(for: .folder)
            } else {
                let ext = (entry.name as NSString).pathExtension
                let type = ext.isEmpty ? UTType.data : (UTType(filenameExtension: ext) ?? UTType.data)
                base = NSWorkspace.shared.icon(for: type)
            }
            let sized = base.copy() as! NSImage
            sized.size = NSSize(width: 16, height: 16)
            iconCache.setObject(sized, forKey: key)
            return sized
        }

        private func selectedIDs(in table: NSTableView) -> Set<Int64> {
            var ids = Set<Int64>()
            for row in table.selectedRowIndexes where row < viewModel.results.count && row >= 0 {
                ids.insert(viewModel.results[row].id)
            }
            return ids
        }

        private func targetEntries() -> [Entry] {
            guard let table = tableView else { return [] }
            let row = table.clickedRow
            if row >= 0 && row < viewModel.results.count {
                let entry = viewModel.results[row]
                if viewModel.selection.contains(entry.id) {
                    return viewModel.selectedEntries
                }
                return [entry]
            }
            return viewModel.selectedEntries
        }

        func makeContextMenu() -> NSMenu {
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.delegate = self

            let open = NSMenuItem(title: "Open", action: #selector(openFromMenu(_:)), keyEquivalent: "")
            open.target = self
            menu.addItem(open)

            let openWith = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
            let openWithMenu = NSMenu(title: "Open With")
            openWithMenu.autoenablesItems = false
            openWith.submenu = openWithMenu
            menu.addItem(openWith)

            let openInTerminal = NSMenuItem(
                title: "Open in Terminal",
                action: #selector(openInTerminalFromMenu(_:)),
                keyEquivalent: ""
            )
            openInTerminal.target = self
            menu.addItem(openInTerminal)

            let reveal = NSMenuItem(title: "Show in Finder", action: #selector(revealFromMenu(_:)), keyEquivalent: "")
            reveal.target = self
            menu.addItem(reveal)

            let preview = NSMenuItem(title: "Quick Look", action: #selector(previewFromMenu(_:)), keyEquivalent: "")
            preview.target = self
            menu.addItem(preview)

            let info = NSMenuItem(title: "Get Info", action: #selector(showInfoFromMenu(_:)), keyEquivalent: "")
            info.target = self
            menu.addItem(info)

            menu.addItem(.separator())

            let copyFiles = NSMenuItem(title: "Copy Files", action: #selector(copyFilesFromMenu(_:)), keyEquivalent: "c")
            copyFiles.keyEquivalentModifierMask = .command
            copyFiles.target = self
            menu.addItem(copyFiles)

            let copyName = NSMenuItem(title: "Copy Name", action: #selector(copyNameFromMenu(_:)), keyEquivalent: "")
            copyName.target = self
            menu.addItem(copyName)

            let copyPath = NSMenuItem(title: "Copy Path", action: #selector(copyPathFromMenu(_:)), keyEquivalent: "c")
            copyPath.keyEquivalentModifierMask = [.command, .shift]
            copyPath.target = self
            menu.addItem(copyPath)

            menu.addItem(.separator())

            let trash = NSMenuItem(title: "Move to Trash…", action: #selector(moveToTrashFromMenu(_:)), keyEquivalent: "\u{8}")
            trash.keyEquivalentModifierMask = .command
            trash.target = self
            menu.addItem(trash)

            return menu
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            let entries = targetEntries()
            let available = entries.allSatisfy { viewModel.isAvailable($0) }
            let targets = actionEntries(includingClickedRow: true)
            for item in menu.items {
                if item.action == #selector(moveToTrashFromMenu(_:)) {
                    item.isEnabled = viewModel.canMoveToTrash(targets)
                    item.representedObject = item.isEnabled ? targets : nil
                } else if item.action == #selector(copyFilesFromMenu(_:)) {
                    item.title = targets.count == 1 ? "Copy File" : "Copy Files"
                    item.isEnabled = !targets.isEmpty && targets.allSatisfy { viewModel.isAvailable($0) }
                } else {
                    let copiesMetadata = item.action == #selector(copyNameFromMenu(_:)) || item.action == #selector(copyPathFromMenu(_:))
                    item.isEnabled = !entries.isEmpty && (available || copiesMetadata)
                }
            }
            if let openWithItem = menu.item(withTitle: "Open With"), let submenu = openWithItem.submenu {
                rebuildOpenWithMenu(submenu, for: available ? entries.first : nil)
                openWithItem.isEnabled = available && entries.count == 1
            }
        }

        private func rebuildOpenWithMenu(_ submenu: NSMenu, for entry: Entry?) {
            submenu.removeAllItems()
            guard let entry else { return }
            let url = URL(fileURLWithPath: entry.path)
            var appURLs = NSWorkspace.shared.urlsForApplications(toOpen: url)
            if let defaultApp = NSWorkspace.shared.urlForApplication(toOpen: url) {
                appURLs.removeAll { $0 == defaultApp }
                appURLs.insert(defaultApp, at: 0)
            }
            for appURL in appURLs.prefix(12) {
                let displayName = FileManager.default.displayName(atPath: appURL.path)
                let item = NSMenuItem(title: displayName, action: #selector(openWithApp(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = appURL.path
                let icon = NSWorkspace.shared.icon(forFile: appURL.path)
                icon.size = NSSize(width: 16, height: 16)
                item.image = icon
                submenu.addItem(item)
            }
            if submenu.items.isEmpty {
                let none = NSMenuItem(title: "No Applications", action: nil, keyEquivalent: "")
                none.isEnabled = false
                submenu.addItem(none)
            }
        }

        @objc func singleClicked(_ sender: Any?) {}

        @objc func doubleClicked(_ sender: Any?) {
            viewModel.openSelection()
        }

        @objc private func openFromMenu(_ sender: Any?) {
            viewModel.confirmAndOpen(targetEntries())
        }

        @objc private func revealFromMenu(_ sender: Any?) {
            guard viewModel.requireAvailable(targetEntries()) else { return }
            let urls = targetEntries().map { URL(fileURLWithPath: $0.path) }
            guard !urls.isEmpty else { return }
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        }

        @objc private func previewFromMenu(_ sender: Any?) {
            guard let table = tableView else { return }
            let targets = targetEntries()
            guard viewModel.requireAvailable(targets) else { return }
            viewModel.selection = Set(targets.map(\.id))
            table.togglePreview(entries: targets)
        }

        @objc private func showInfoFromMenu(_ sender: Any?) {
            viewModel.showInfo(targetEntries())
        }

        @objc private func openInTerminalFromMenu(_ sender: Any?) {
            viewModel.openInTerminal(targetEntries())
        }

        @objc private func openWithApp(_ sender: NSMenuItem) {
            guard viewModel.requireAvailable(targetEntries()) else { return }
            guard let appPath = sender.representedObject as? String else { return }
            let appURL = URL(fileURLWithPath: appPath)
            let configuration = NSWorkspace.OpenConfiguration()
            for entry in targetEntries().prefix(5) {
                let url = URL(fileURLWithPath: entry.path)
                NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: configuration)
            }
        }

        @objc private func moveToTrashFromMenu(_ sender: NSMenuItem) {
            guard let window = tableView?.window, canUseDisplayedRows,
                  let targets = sender.representedObject as? [Entry],
                  Set(targets).isSubset(of: lastResults) else { return }
            viewModel.confirmMoveToTrash(targets, in: window)
        }

        @objc private func copyFilesFromMenu(_ sender: Any?) {
            copyFiles(actionEntries(includingClickedRow: true))
        }

        @objc private func copyNameFromMenu(_ sender: Any?) {
            viewModel.copyName(targetEntries())
        }

        @objc private func copyPathFromMenu(_ sender: Any?) {
            viewModel.copyPath(targetEntries())
        }

        func sync(table: FSTableView) {
            if tableView == nil { tableView = table }

            let sortKey = viewModel.sortDescriptors.map { "\($0.key ?? "-"):\($0.ascending)" }.joined(separator: "|")
            let tableSortKey = table.sortDescriptors.map { "\($0.key ?? "-"):\($0.ascending)" }.joined(separator: "|")
            if sortKey != tableSortKey {
                syncingSortDescriptors = true
                table.sortDescriptors = viewModel.sortDescriptors
                syncingSortDescriptors = false
            }

            let pathAliases = pathAliasSettings.aliases
            let request = viewModel.displayedRequest
            if lastResults != viewModel.results || lastHighlightRequest != request
                || lastAvailabilityRevision != viewModel.locationAvailabilityRevision || lastPathAliases != pathAliases {
                let highlightsMatch = highlights.isCompatible(with: request)
                let previousCount = lastResults.count
                let currentCount = viewModel.results.count
                let isPageAppend = viewModel.resultsAreCurrent && lastResultsGeneration == viewModel.resultsGeneration
                    && previousCount > 0 && previousCount < currentCount && request.offset == previousCount
                    && table.numberOfRows == previousCount && highlightsMatch
                    && lastAvailabilityRevision == viewModel.locationAvailabilityRevision && lastPathAliases == pathAliases
                lastAvailabilityRevision = viewModel.locationAvailabilityRevision
                lastPathAliases = pathAliases
                if !highlightsMatch {
                    highlights = SearchHighlights(request: request)
                }
                lastHighlightRequest = request
                let previouslySelected = viewModel.selection
                lastResults = viewModel.results
                if isPageAppend {
                    table.insertRows(at: IndexSet(integersIn: previousCount..<currentCount), withAnimation: [])
                } else {
                    table.reloadData()
                    let indexes = selectionIndexes(for: previouslySelected)
                    table.selectRowIndexes(indexes, byExtendingSelection: false)
                    table.refreshPreview()
                }
            }
            if viewModel.resultsAreCurrent {
                lastResultsGeneration = viewModel.resultsGeneration
            }
            let selection = viewModel.selection
            if table.selectedRowIndexes.count != selection.count || selectedIDs(in: table) != selection {
                table.selectRowIndexes(selectionIndexes(for: selection), byExtendingSelection: false)
            }
            if pendingFirstResultGeneration != nil {
                DispatchQueue.main.async { [weak self, weak table] in
                    guard let self, let table else { return }
                    self.selectFirstResultIfReady(in: table)
                }
            }
        }

        private func selectionIndexes(for selection: Set<Int64>) -> IndexSet {
            guard !selection.isEmpty else { return [] }
            var indexes = IndexSet()
            for (index, entry) in viewModel.results.enumerated() where selection.contains(entry.id) {
                indexes.insert(index)
            }
            return indexes
        }
    }
}

final class FSTableView: NSTableView, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    var previewItems: (() -> [Entry])?
    private var previewURLs: [NSURL] = []
    private weak var previewPanel: QLPreviewPanel?

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        previewPanel = panel
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
        previewPanel = nil
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURLs.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        guard previewURLs.indices.contains(index) else { return nil }
        return previewURLs[index]
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        if [49, 53].contains(event.keyCode) { panel.orderOut(nil); return true }
        if [125, 126].contains(event.keyCode) { keyDown(with: event); return true }
        return false
    }

    func togglePreview(entries: [Entry]? = nil) {
        if let panel = previewPanel, panel.isVisible { panel.orderOut(nil); return }
        previewURLs = (entries ?? previewItems?() ?? []).map { NSURL(fileURLWithPath: $0.path) }
        guard !previewURLs.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        window?.makeFirstResponder(self)
        panel.updateController()
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    func refreshPreview() {
        guard let panel = previewPanel, panel.isVisible else { return }
        previewURLs = (previewItems?() ?? []).map { NSURL(fileURLWithPath: $0.path) }
        if previewURLs.isEmpty { panel.orderOut(nil) } else { panel.reloadData() }
    }

    var onEnter: (() -> Void)?
    var onCancelPendingSelection: (() -> Void)?
    var onMoveToTrash: (() -> Void)?
    var onCopyFiles: (() -> Void)?
    var onCopyPaths: (() -> Void)?
    var canCopyFiles: (() -> Bool)?
    var canCopyPaths: (() -> Bool)?

    @objc func copy(_ sender: Any?) {
        onCopyFiles?()
    }

    @objc func copyPaths(_ sender: Any?) {
        onCopyPaths?()
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) { return canCopyFiles?() == true }
        if item.action == #selector(copyPaths(_:)) { return canCopyPaths?() == true }
        return super.validateUserInterfaceItem(item)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 51 && modifiers == .command {
                if !event.isARepeat { onMoveToTrash?() }
                return true
            }
            if modifiers == [.command, .shift] && event.charactersIgnoringModifiers?.lowercased() == "c" {
                copyPaths(nil)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onCancelPendingSelection?() }
        return resigned
    }

    override func mouseDown(with event: NSEvent) {
        onCancelPendingSelection?()
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            togglePreview()
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if modifiers.isEmpty {
                if !event.isARepeat { onEnter?() }
                return
            }
        }
        super.keyDown(with: event)
    }
}
