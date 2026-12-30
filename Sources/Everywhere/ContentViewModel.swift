import AppKit
import Combine
import EverywhereCore
import UniformTypeIdentifiers

final class ContentViewModel: ObservableObject, @unchecked Sendable {
    @Published var isStructuredSearch = false {
        didSet {
            guard isStructuredSearch != oldValue else { return }
            selection = []
            scheduleSearch()
            focusSearch()
        }
    }
    @Published var structuredSearch = StructuredSearch() {
        didSet {
            if isStructuredSearch && structuredSearch != oldValue {
                if structuredSearch.isEmpty { structuredSortEmptyResults = false }
                scheduleSearch()
            }
        }
    }
    @Published var searchText: String = "" {
        didSet {
            if searchText != oldValue {
                if isEmptySearch { sortEmptyResults = false }
                if !navigatingHistory { history.resetNavigation() }
                scheduleSearch()
            }
        }
    }
    let scopeSettings: SearchScopeSettings
    let pathAliasSettings: PathAliasSettings
    @Published private(set) var scopes: [SearchScope] = []
    @Published var selectedScopeID: UUID? {
        didSet {
            if selectedScopeID != oldValue { scheduleSearch() }
        }
    }
    @Published private(set) var displayedRequest = SearchRequest()
    var previewSelection: (() -> Void)?
    var focusResults: (() -> Void)?
    private var history = SearchHistory()
    private var navigatingHistory = false

    @Published private(set) var results: [Entry] = []
    @Published private(set) var resultsAreCurrent = false
    private(set) var resultsGeneration: UInt64 = 0
    @Published var selection: Set<Int64> = []
    @Published private(set) var totalMatches = 0
    @Published private(set) var cacheStatistics = SearchCacheStatistics()
    @Published private(set) var elapsedMS: Double = 0
    @Published var kindFilter: KindFilter = .all {
        didSet {
            if kindFilter != oldValue { scheduleSearch() }
        }
    }
    @Published var showHidden: Bool = true {
        didSet {
            if showHidden != oldValue { scheduleSearch() }
        }
    }
    @Published var matchPath: Bool = false {
        didSet {
            if matchPath != oldValue { scheduleSearch() }
        }
    }
    @Published var useRegex: Bool = false {
        didSet {
            if useRegex != oldValue { scheduleSearch() }
        }
    }
    @Published var matchCase: Bool = false {
        didSet {
            if matchCase != oldValue { scheduleSearch() }
        }
    }
    @Published var wholeWord: Bool = false {
        didSet {
            if wholeWord != oldValue { scheduleSearch() }
        }
    }
    @Published private(set) var searchError: Error?
    @Published private(set) var showsSearchIndicator = false
    @Published private(set) var sortKey: SortKey = .name
    @Published private(set) var sortAscending = true
    private var textSortEmptyResults = false
    private var structuredSortEmptyResults = false
    private var sortEmptyResults: Bool {
        get { isStructuredSearch ? structuredSortEmptyResults : textSortEmptyResults }
        set {
            if isStructuredSearch { structuredSortEmptyResults = newValue }
            else { textSortEmptyResults = newValue }
        }
    }
    @Published var focusToken = 0

    private let defaults: UserDefaults
    private let database: Database
    private let indexService: IndexService
    private var searchTask: Task<Void, Never>?
    private var searchCancellation = SearchCancellation()
    private var searchGeneration: UInt64 = 0
    private var indicatorTask: Task<Void, Never>?
    private var warmTask: Task<Void, Never>?
    private var warmCancellation = SearchCancellation()
    private var resultSnapshot: Int64?
    private var loadedRowCount = 0
    private var pendingTrash: Set<Entry> = []
    private var loadedGeneration: UInt64 = 0
    private var searchInFlight = false
    private var isMovingToTrash = false
    private var pendingIndexRefresh = false
    private var resultsVisible = true
    private var memorySubscription: AnyCancellable?
    private var metadataSubscription: AnyCancellable?
    private var spotlightSubscription: AnyCancellable?
    private var changeSubscription: AnyCancellable?
    private var indexSubscription: AnyCancellable?
    private var scopeSubscription: AnyCancellable?
    private var availabilitySubscription: AnyCancellable?
    @Published private(set) var locationAvailabilityRevision: UInt64 = 0

    init(database: Database, indexService: IndexService, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        history = SearchHistory(entries: defaults.stringArray(forKey: "SearchHistory") ?? [])
        sortKey = SortKey(rawValue: defaults.string(forKey: "ResultsSortKey") ?? "") ?? .name
        sortAscending = defaults.object(forKey: "ResultsSortAscending") == nil || defaults.bool(forKey: "ResultsSortAscending")
        self.database = database
        self.indexService = indexService
        scopeSettings = SearchScopeSettings(defaults: defaults)
        pathAliasSettings = PathAliasSettings(defaults: defaults)
        scopes = scopeSettings.orderedScopes
        selectedScopeID = scopeSettings.defaultScopeID
        scheduleSearch()
        scopeSubscription = scopeSettings.$scopes
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.scopes = self.scopeSettings.orderedScopes
                if !self.scopes.contains(where: { $0.id == self.selectedScopeID }) {
                    self.selectedScopeID = nil
                }
                self.scheduleSearch()
            }
        memorySubscription = AppPreferences.shared.$keepSearchIndexInMemory
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleSearch() }
        metadataSubscription = indexService.settings.$indexFinderMetadata
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.isStructuredSearch, self.structuredSearch.needsFinderMetadata else { return }
                self.scheduleSearch()
            }
        spotlightSubscription = indexService.settings.$spotlightRefresh
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in
                guard let self, enabled else { return }
                self.indexService.refreshFromSpotlight(for: self.currentRequest())
            }
        changeSubscription = indexService.$indexRevision
            .dropFirst()
            .debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
            .throttle(for: .milliseconds(500), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.refreshIndexResults() }
        var locationPaths = indexService.locationStatuses.reduce(into: [UUID: String]()) { $0[$1.id] = $1.path }
        availabilitySubscription = indexService.$locationStatuses.dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] statuses in
                guard let self else { return }
                var moves: [String: String] = [:]
                for status in statuses {
                    if let previous = locationPaths[status.id], previous != status.path {
                        moves[previous] = status.path
                    }
                    locationPaths[status.id] = status.path
                }
                self.scopeSettings.relocateFolders(using: moves)
                self.locationAvailabilityRevision &+= 1
            }
        indexSubscription = indexService.$phase
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] phase in
                if phase == .idle {
                    self?.refreshIndexResults()
                } else if phase != .waiting {
                    self?.cancelMemoryPreparation()
                }
            }
    }

    deinit {
        searchTask?.cancel()
        searchCancellation.cancel()
        warmTask?.cancel()
        warmCancellation.cancel()
        indicatorTask?.cancel()
    }

    var sortDescriptors: [NSSortDescriptor] {
        let recent = isEmptySearch && !sortEmptyResults
        let key: SortKey = recent ? .modified : sortKey
        let ascending = recent ? false : sortAscending
        let selector: Selector? = (key == .name || key == .path) ? #selector(NSString.compare(_:)) : nil
        return [NSSortDescriptor(key: key.rawValue, ascending: ascending, selector: selector)]
    }

    private var isEmptySearch: Bool {
        isStructuredSearch ? structuredSearch.isEmpty : searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isBrowsingEntireIndex: Bool {
        isEmptySearch && selectedScopeID == nil && (isStructuredSearch || (kindFilter == .all && showHidden))
    }

    var showsNoMatches: Bool {
        resultsAreCurrent && results.isEmpty && !isBrowsingEntireIndex && indexService.phase == .idle
    }

    func apply(sortDescriptors: [NSSortDescriptor]) {
        guard let first = sortDescriptors.first,
              let key = first.key.flatMap(SortKey.init(rawValue:)) else { return }
        let changed = key != sortKey || first.ascending != sortAscending || (isEmptySearch && !sortEmptyResults)
        if isEmptySearch { sortEmptyResults = true }
        sortKey = key
        sortAscending = first.ascending
        defaults.set(key.rawValue, forKey: "ResultsSortKey")
        defaults.set(first.ascending, forKey: "ResultsSortAscending")
        if changed { scheduleSearch() }
    }

    func focusSearch() {
        focusToken += 1
    }

    func rememberSearch() {
        guard !isStructuredSearch else { return }
        history.record(searchText)
        defaults.set(history.entries, forKey: "SearchHistory")
    }

    func navigateHistory(backward: Bool) {
        guard !isStructuredSearch else { return }
        let value = backward ? history.previous(current: searchText) : history.next()
        guard let value else { return }
        navigatingHistory = true
        searchText = value
        navigatingHistory = false
    }

    func clearHistory() {
        history = SearchHistory()
        defaults.removeObject(forKey: "SearchHistory")
    }

    func clearSearch() {
        sortEmptyResults = false
        if isStructuredSearch {
            structuredSearch = StructuredSearch()
        } else {
            if searchText.isEmpty { scheduleSearch() }
            searchText = ""
        }
        selection = []
        focusSearch()
    }

    private func currentRequest() -> SearchRequest {
        let scope = scopes.first { $0.id == selectedScopeID }
        if isStructuredSearch {
            return SearchRequest(matchCase: structuredSearch.caseSensitive,
                                 sortKey: sortKey, ascending: sortAscending, sortEmptyResults: sortEmptyResults,
                                 limit: 200, scope: scope, structured: structuredSearch, referenceDate: Date())
        }
        return SearchRequest(
            text: searchText, kind: kindFilter, includeHidden: showHidden,
            matchPath: matchPath, useRegex: useRegex, matchCase: matchCase, wholeWord: wholeWord,
            sortKey: sortKey,
            ascending: sortAscending,
            sortEmptyResults: sortEmptyResults,
            limit: 200,
            scope: scope
        )
    }

    func setResultsVisible(_ visible: Bool) {
        guard visible != resultsVisible else { return }
        resultsVisible = visible
        if !visible {
            cancelMemoryPreparation()
        } else if pendingIndexRefresh {
            refreshIndexResults()
        } else {
            prepareMemorySearch()
        }
    }

    private func refreshIndexResults() {
        if !resultsVisible || searchInFlight {
            pendingIndexRefresh = true
        } else {
            scheduleSearch()
        }
    }

    private func finishSearch() {
        searchInFlight = false
        indicatorTask?.cancel()
        indicatorTask = nil
        if showsSearchIndicator { showsSearchIndicator = false }
        if pendingIndexRefresh {
            refreshIndexResults()
        } else {
            prepareMemorySearch()
        }
    }

    func loadMoreResults(after row: Int) {
        guard !searchInFlight, loadedGeneration == searchGeneration,
              row >= results.count - 40, results.count < totalMatches else { return }
        scheduleSearch(offset: loadedRowCount)
    }

    private func prepareMemorySearch() {
        guard resultsVisible, AppPreferences.shared.keepSearchIndexInMemory, warmTask == nil, !searchInFlight,
              indexService.phase == .idle || indexService.phase == .waiting else { return }
        let cancellation = SearchCancellation()
        warmCancellation = cancellation
        let db = database
        let key = sortKey
        let ascending = sortAscending
        warmTask = Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled else { return }
            try? db.prepareSearchIndex(sortKey: key, ascending: ascending, cancellation: cancellation)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.warmCancellation === cancellation else { return }
                self.warmTask = nil
            }
        }
    }

    private func cancelMemoryPreparation() {
        warmTask?.cancel()
        warmCancellation.cancel()
        warmTask = nil
    }

    private func scheduleSearch(offset: Int = 0) {
        if offset == 0 {
            resultsGeneration &+= 1
            resultsAreCurrent = false
            if searchError != nil { searchError = nil }
        }
        let useMemory = AppPreferences.shared.keepSearchIndexInMemory
        cancelMemoryPreparation()
        searchInFlight = true
        pendingIndexRefresh = false
        searchTask?.cancel()
        searchCancellation.cancel()
        indicatorTask?.cancel()
        showsSearchIndicator = false
        indicatorTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            self?.showsSearchIndicator = true
        }
        let cancellation = SearchCancellation()
        searchCancellation = cancellation
        searchGeneration &+= 1
        let generation = searchGeneration
        var request = offset == 0 ? currentRequest() : displayedRequest
        request.offset = offset
        if offset == 0 && indexService.settings.spotlightRefresh {
            indexService.refreshFromSpotlight(for: request)
        }
        let missingMetadata = request.structured?.needsFinderMetadata == true && !indexService.settings.indexFinderMetadata
        let started = CFAbsoluteTimeGetCurrent()
        let db = database
        searchTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard !Task.isCancelled else { return }
            do {
                if missingMetadata {
                    throw DatabaseError.invalidQuery("Turn on “Index Finder tags and last opened dates” in Settings → Indexing to use these criteria.")
                }
                let result = try db.search(request, useMemory: useMemory, cancellation: cancellation)
                guard !Task.isCancelled else { return }
                DispatchQueue.main.async {
                    guard let self, generation == self.searchGeneration else { return }
                    if offset > 0 && self.resultSnapshot != result.snapshotVersion {
                        self.scheduleSearch()
                        return
                    }
                    self.displayedRequest = request
                    self.apply(result, append: offset > 0)
                    self.loadedGeneration = generation
                    self.resultsAreCurrent = true
                    self.elapsedMS = (CFAbsoluteTimeGetCurrent() - started) * 1000
                    self.finishSearch()
                    if !self.pendingTrash.isEmpty, !result.entries.isEmpty,
                       result.entries.allSatisfy(self.pendingTrash.contains) {
                        self.loadMoreResults(after: self.results.count)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                DispatchQueue.main.async {
                    guard let self, generation == self.searchGeneration else { return }
                    self.resultsAreCurrent = false
                    self.selection = []
                    self.results = []
                    self.totalMatches = 0
                    self.searchError = error
                    self.finishSearch()
                }
            }
        }
    }

    private func apply(_ result: SearchResult, append: Bool) {
        let entries = pendingTrash.isEmpty ? result.entries : result.entries.filter { !pendingTrash.contains($0) }
        if append {
            results.append(contentsOf: entries)
        } else {
            selection.formIntersection(Set(entries.map(\.id)))
            results = entries
        }
        loadedRowCount = displayedRequest.offset + result.entries.count
        resultSnapshot = result.snapshotVersion
        totalMatches = result.total - (loadedRowCount - results.count)
        elapsedMS = result.elapsedMS
        cacheStatistics = result.cacheStatistics
        searchError = nil
    }

    var selectedEntries: [Entry] {
        if !selection.isEmpty {
            return results.filter { selection.contains($0.id) }
        }
        return results.first.map { [$0] } ?? []
    }

    func openSelection(requiringSelection: Bool = false) {
        guard resultsAreCurrent, !requiringSelection || !selection.isEmpty else { return }
        rememberSearch()
        confirmAndOpen(selectedEntries)
    }

    func isAvailable(_ entry: Entry) -> Bool {
        indexService.isAvailable(path: entry.path)
    }

    @discardableResult
    func requireAvailable(_ entries: [Entry]) -> Bool {
        guard let offline = entries.first(where: { !isAvailable($0) }) else { return true }
        let alert = NSAlert()
        alert.messageText = "Location unavailable"
        alert.informativeText = "Reconnect the volume or network share for “\(offline.name)” and wait for its location to become available. Its last indexed metadata and path remain searchable."
        alert.addButton(withTitle: "OK")
        if let window = hostWindow { alert.beginSheetModal(for: window) } else { alert.runModal() }
        return false
    }

    func canMoveToTrash(_ entries: [Entry]) -> Bool {
        !isMovingToTrash && !entries.isEmpty && entries.allSatisfy { TrashRequest.isEligible($0) && isAvailable($0) }
    }

    func confirmMoveToTrash(_ entries: [Entry], in window: NSWindow) {
        guard canMoveToTrash(entries), window.attachedSheet == nil else { return }
        isMovingToTrash = true
        Task { @MainActor in
            defer { isMovingToTrash = false }
            let request = await Task.detached(priority: .userInitiated) { TrashRequest(entries) }.value
            guard let request, window.isVisible, window.attachedSheet == nil, requireAvailable(entries) else { return }
            var failures = request.failures
            if let confirmation = request.confirmationAlert() {
                let response = await confirmation.beginSheetModal(for: window)
                guard response == .alertSecondButtonReturn, requireAvailable(entries) else { return }
                let outcome = await Task.detached(priority: .userInitiated) { request.move(after: response) }.value
                if !outcome.moved.isEmpty { removeTrashedResults(outcome.moved) }
                failures = outcome.failures
            }
            if !failures.isEmpty {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = failures.count == 1
                    ? "Couldn’t move one file to the Trash"
                    : "Couldn’t move \(failures.count) files to the Trash"
                TrashRequest.showDetails(failures, in: alert)
                _ = await alert.beginSheetModal(for: window)
            }
        }
    }

    private func removeTrashedResults(_ entries: [Entry]) {
        let moved = Set(entries)
        pendingTrash.formUnion(moved)
        indexService.noteFilesTrashed(at: entries.map(\.path)) { [weak self] in
            self?.pendingTrash.subtract(moved)
        }
        let removed = results.filter { moved.contains($0) }
        guard !removed.isEmpty else { return }
        selection.subtract(removed.map(\.id))
        results.removeAll { moved.contains($0) }
        totalMatches -= removed.count
        if results.isEmpty { loadMoreResults(after: 0) }
    }

    func confirmAndOpen(_ entries: [Entry]) {
        guard requireAvailable(entries) else { return }
        let targets = Array(entries.prefix(10))
        guard !targets.isEmpty else { return }
        guard AppPreferences.shared.confirmBeforeOpening, let window = hostWindow else {
            for entry in targets { Self.open(entry) }
            return
        }
        let alert = NSAlert()
        if targets.count == 1 {
            alert.messageText = "Open “\(targets[0].name)”?"
            alert.informativeText = targets[0].path
        } else {
            let suffix = entries.count > targets.count ? " of \(entries.count) selected" : ""
            alert.messageText = "Open \(targets.count) items\(suffix)?"
            alert.informativeText = targets.prefix(5).map(\.path).joined(separator: "\n")
        }
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .informational
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don’t Ask Again"
        alert.beginSheetModal(for: window) { response in
            if alert.suppressionButton?.state == .on {
                AppPreferences.shared.confirmBeforeOpening = false
            }
            guard response == .alertFirstButtonReturn, self.requireAvailable(targets) else { return }
            for entry in targets { Self.open(entry) }
        }
    }

    private var hostWindow: NSWindow? {
        NSApp.mainWindow ?? NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible && $0.level == .normal }
    }

    static func open(_ entry: Entry) {
        NSWorkspace.shared.open(URL(fileURLWithPath: entry.path))
    }

    func revealSelection() {
        guard requireAvailable(selectedEntries) else { return }
        rememberSearch()
        let urls = selectedEntries.map { URL(fileURLWithPath: $0.path) }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func showInfo(_ entries: [Entry]) {
        guard requireAvailable(entries) else { return }
        let urls = entries.prefix(10).map { URL(fileURLWithPath: $0.path) as NSURL }
        guard !urls.isEmpty else { return }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        if !pasteboard.writeObjects(urls) || !NSPerformService("Finder/Show Info", pasteboard) {
            let alert = NSAlert()
            alert.messageText = "Could not open Get Info"
            alert.informativeText = "The item may no longer exist, or Finder’s Get Info service may be unavailable."
            alert.runModal()
        }
    }

    func openInTerminal(_ entries: [Entry]) {
        guard requireAvailable(entries) else { return }
        let workspace = NSWorkspace.shared
        let selectedPath = AppPreferences.shared.terminalPath
        guard let terminal = selectedPath.isEmpty
            ? workspace.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
            : URL(fileURLWithPath: selectedPath) else {
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        for entry in entries.prefix(5) {
            let directory = entry.isDirectory
                ? URL(fileURLWithPath: entry.path)
                : URL(fileURLWithPath: entry.path).deletingLastPathComponent()
            workspace.open([directory], withApplicationAt: terminal, configuration: configuration) { _, error in
                guard let error else { return }
                DispatchQueue.main.async { NSAlert(error: error).runModal() }
            }
        }
    }

    func copyPath(_ entries: [Entry], to pasteboard: NSPasteboard = .general) {
        let paths = entries.map(\.path).joined(separator: "\n")
        guard !paths.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.setString(paths, forType: .string)
    }

    func copyName(_ entries: [Entry]) {
        let names = entries.map(\.name).joined(separator: "\n")
        guard !names.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(names, forType: .string)
    }
}
