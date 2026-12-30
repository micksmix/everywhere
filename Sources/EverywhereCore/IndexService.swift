import Foundation
import Combine
import CoreServices

struct JournalReplayProgress {
    private(set) var pendingVolumes: Set<String>

    init(volumes: [String] = []) {
        pendingVolumes = Set(volumes)
    }

    mutating func finish(volume: String) -> Bool {
        guard pendingVolumes.remove(volume) != nil else { return false }
        return pendingVolumes.isEmpty
    }
}

struct IndexReconciliationState {
    private var config: IndexConfig?
    private var volumes: [IndexedVolume] = []
    private(set) var baselineFailed = false

    mutating func prepareForRetry() {
        baselineFailed = false
    }

    mutating func beginAttempt(config: IndexConfig, volumes: [IndexedVolume]) {
        self.config = config
        self.volumes = volumes
        baselineFailed = false
    }

    mutating func failBaseline() {
        baselineFailed = true
    }

    func needsReconciliation(config current: IndexConfig, volumes currentVolumes: [IndexedVolume],
                             compareTopology: Bool) -> Bool {
        guard let config else { return true }
        guard config.hasSameLogicalConfiguration(as: current),
              config.skipPathPrefixes == current.skipPathPrefixes,
              config.locationAccess.sorted(by: { $0.path < $1.path })
                == current.locationAccess.sorted(by: { $0.path < $1.path }),
              config.locationIdentities == current.locationIdentities else { return true }
        return compareTopology && (volumes.count != currentVolumes.count
            || !zip(volumes, currentVolumes).allSatisfy { $0.hasSameTopology(as: $1) })
    }
}

public final class IndexService: ObservableObject, @unchecked Sendable {
    public enum Phase: Equatable {
        case waiting
        case idle
        case indexing
        case reconciling
        case finalizing
    }

    @Published public private(set) var countdownSeconds = 0
    @Published public private(set) var phase: Phase = .idle {
        didSet { if phase != .idle { cancelSpotlightRefresh() } }
    }
    @Published public private(set) var progressRows = 0
    @Published public private(set) var progressStats = IndexerStats()
    @Published public private(set) var isPaused = false
    @Published public private(set) var indexedRows = 0
    @Published public private(set) var hasLoadedIndexCount = false
    @Published public private(set) var indexCountError: String?
    @Published public private(set) var indexRevision = 0
    @Published public private(set) var live = false
    @Published public private(set) var lastError: String?
    @Published public private(set) var locationStatuses: [IndexLocationStatus] = []
    private var locationAccess: [IndexLocationAccess] = []
    private var locationRefreshRunning = false
    private var reconciliationState = IndexReconciliationState()
    private var baselineControl: IndexingControl?
    private let locationQueue = DispatchQueue(label: "app.everywhere.locations", qos: .utility)
    private var locationTimer: Timer?
    private var locationSettingsSubscription: AnyCancellable?
    private var settingsMutationSubscription: AnyCancellable?
    private var preparationControl: IndexingControl?
    private var preparationRebuild = false
    var mountedVolumesProvider: @Sendable () -> [IndexedVolume.Mount] = { IndexedVolume.mountedVolumes() }
    var spotlightQuery: SpotlightSearching = SpotlightQuery()
    private var spotlightSearch: SpotlightSearch?
    private var spotlightCancellation: SearchCancellation?
    private var spotlightSettingsSubscription: AnyCancellable?

    public enum LaunchAccessState: Equatable {
        case unchecked
        case checking
        case needsAccess
        case ready
    }

    @Published public private(set) var launchAccessState: LaunchAccessState
    @Published public private(set) var accessCheckMessage: String?
    @Published public private(set) var showsLaunchAccessPrompt = false
    @Published public private(set) var showsPrivacyHint = false
    @Published public private(set) var showsRebuildSuggestion = false
    private let accessCheck: (@Sendable () -> FullDiskAccessStatus)?
    private var privacyHintDismissed = false
    private var rebuildSuggestionDismissed = false

    public static let rebuildRecommendationInterval: TimeInterval = 30 * 24 * 3600

    public let settings: IndexSettings
    public let database: Database

    private var monitors: [FSEventsMonitor] = []
    private var changeHandlers: [ChangeHandler] = []
    private var changeHandlerErrors: [UUID: String] = [:]
    private var monitoringWarning: String?
    private var replayProgress = JournalReplayProgress()
    private var lastFullCheckDate: Date?
    private var activeControl = IndexingControl()
    private let indexingQueue = DispatchQueue(label: "app.everywhere.indexing", qos: .utility)
    private let changesQueue = DispatchQueue(label: "app.everywhere.volume-changes", qos: .utility)
    private var started = false
    private var automaticIndexingAllowed: Bool
    @Published public private(set) var isCompacting = false
    @Published public private(set) var compactionMessage: String?
    private var maintenanceTimer: Timer?
    private var lastMaintenanceCheck: Date?
    private var countdownTimer: Timer?
    private var countdownDeadline: Date?
    private var remainingDelay: TimeInterval = 0

    public init(settings: IndexSettings, database: Database, accessCheck: (@Sendable () -> FullDiskAccessStatus)? = nil) {
        self.settings = settings
        self.database = database
        self.accessCheck = accessCheck
        automaticIndexingAllowed = settings.indexingEnabled
        lastFullCheckDate = IndexCheckpoint.load(databasePath: database.path)?.scannedAt
        launchAccessState = accessCheck == nil ? .ready : .unchecked
        locationSettingsSubscription = settings.$locations.dropFirst()
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.refreshLocationAvailability() }
        spotlightSettingsSubscription = settings.$spotlightRefresh.combineLatest(settings.$indexingEnabled)
            .dropFirst()
            .sink { [weak self] enabled, indexing in
                if !enabled || !indexing { self?.cancelSpotlightRefresh() }
            }
        settingsMutationSubscription = Publishers.MergeMany([
            settings.$locations.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$roots.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$exclusions.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$indexFinderMetadata.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$excludedNamePatterns.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$excludedFolders.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$builtInExcludedFolders.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$builtInExcludedDirectoryNames.dropFirst().map { _ in () }.eraseToAnyPublisher()
        ]).sink { [weak self] _ in
            self?.cancelSpotlightRefresh()
            self?.invalidateLocationPreparation()
        }
        refreshLocationAvailability()
    }

    private func invalidateLocationPreparation() {
        guard let control = preparationControl, activeControl === control else { return }
        let rebuild = preparationRebuild
        control.cancel()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeControl === control, self.automaticIndexingAllowed, self.settings.indexingEnabled else { return }
            self.beginIndexing(rebuild: rebuild, preservingPause: self.isPaused)
        }
    }

    public func locationStatus(for path: String) -> IndexLocationStatus? {
        locationStatuses.first { IndexedVolume.contains($0.path, Walk.normalizePath(path)) }
    }

    public func isAvailable(path: String) -> Bool {
        locationStatus(for: path)?.isAvailable ?? true
    }

    private func cancelSpotlightRefresh() {
        guard let spotlightCancellation else { return }
        spotlightCancellation.cancel()
        self.spotlightCancellation = nil
        spotlightSearch = nil
        spotlightQuery.cancel()
    }

    public func refreshFromSpotlight(for request: SearchRequest) {
        guard started, settings.spotlightRefresh, settings.indexingEnabled, automaticIndexingAllowed,
              phase == .idle, !isPaused, !reconciliationState.baselineFailed,
              launchAccessState == .ready, !settings.needsLocationSetup,
              let search = SpotlightSearch(request) else { return cancelSpotlightRefresh() }
        guard search != spotlightSearch else { return }
        cancelSpotlightRefresh()
        let cancellation = SearchCancellation()
        spotlightCancellation = cancellation
        spotlightSearch = search
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(350)) { [weak self] in
            guard let self, !cancellation.isCancelled else { return }
            var config = self.makeConfig()
            let roots = self.locationStatuses.filter {
                $0.isConfiguredRoot && $0.isAvailable && $0.kind != .network && !config.ignores(path: $0.path)
            }.map(\.path)
            guard !roots.isEmpty else { return }
            let excluded = self.locationStatuses.filter { !$0.isAvailable || $0.kind == .network }.map(\.path)
            config.roots = roots
            self.spotlightQuery.start(search, roots: roots) { [weak self, config] paths in
                guard !paths.isEmpty, !cancellation.isCancelled else { return }
                self?.applySpotlightMatches(paths, search: search, config: config, excluding: excluded, cancellation: cancellation)
            }
        }
    }

    private func applySpotlightMatches(_ paths: [String], search: SpotlightSearch, config: IndexConfig, excluding: [String],
                                       cancellation: SearchCancellation) {
        indexingQueue.async { [weak self, database, changesQueue] in
            guard !cancellation.isCancelled else { return }
            var config = config.preparingFilesystemPaths()
            config.skipPathPrefixes += excluding
            let verified = search.verifiedPaths(paths, config: config, cancellation: cancellation)
            guard !verified.isEmpty, !cancellation.isCancelled else { return }
            do {
                let changed = try changesQueue.sync {
                    let reconciler = FileChangeReconciler(db: database, config: config)
                    try reconciler.run(paths: verified, source: .spotlight, isCancelled: { cancellation.isCancelled })
                    return reconciler.snapshot.rows > 0 && !cancellation.isCancelled
                }
                guard changed else { return }
                let count = try database.count()
                DispatchQueue.main.async { [weak self] in
                    guard let self, !cancellation.isCancelled else { return }
                    self.indexedRows = count
                    self.indexRevision += 1
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self, !cancellation.isCancelled else { return }
                    self.lastError = "Could not refresh Spotlight matches: \(error.localizedDescription)"
                }
            }
        }
    }

    public func noteFilesTrashed(at paths: [String], completion: @escaping () -> Void = {}) {
        guard !paths.isEmpty else { return completion() }
        let config = makeConfig()
        indexingQueue.async { [weak self, database, changesQueue] in
            let reconciler = FileChangeReconciler(db: database, config: config.preparingFilesystemPaths())
            let result = Result {
                try changesQueue.sync {
                    try reconciler.run(paths: paths, isCancelled: { false })
                }
                return try database.count()
            }
            DispatchQueue.main.async { [weak self] in
                completion()
                guard let self else { return }
                switch result {
                case .success(let count):
                    self.indexedRows = count
                    self.hasLoadedIndexCount = true
                    self.indexCountError = nil
                case .failure(let error):
                    self.lastError = "Could not update the index after moving files to the Trash: \(error)"
                }
                self.indexRevision += 1
            }
        }
    }

    public var isBusy: Bool { phase != .idle }
    public var canPause: Bool { phase == .waiting || phase == .indexing || phase == .reconciling }
    public var canCompactIndex: Bool { !isCompacting && (phase == .idle || phase == .waiting) }

    public func compactIndexNow() {
        guard canCompactIndex else { return }
        isCompacting = true
        compactionMessage = nil
        lastMaintenanceCheck = Date()
        let db = database
        indexingQueue.async { [weak self] in
            let message: String
            do {
                let compacted = try db.compactIfNeeded(minimumFreeBytes: 0, minimumFreeFraction: 0)
                message = compacted ? "Index compaction complete." : "No space reclaimed. The index has no unused pages, or there is insufficient temporary disk space."
            } catch {
                message = "Index compaction failed: \(error.localizedDescription)"
            }
            DispatchQueue.main.async { [weak self] in
                self?.compactionMessage = message
                self?.isCompacting = false
            }
        }
    }

    public func togglePause() {
        guard canPause else { return }
        if phase == .waiting {
            if isPaused {
                countdownDeadline = Date()
                isPaused = false
                updateCountdown()
            } else {
                remainingDelay = max(0, countdownDeadline?.timeIntervalSinceNow ?? remainingDelay)
                countdownSeconds = Int(ceil(remainingDelay))
                countdownDeadline = nil
                isPaused = true
            }
            return
        }
        if isPaused {
            activeControl.resume()
        } else {
            activeControl.pause()
        }
        isPaused.toggle()
    }

    deinit {
        cancelSpotlightRefresh()
        countdownTimer?.invalidate()
        maintenanceTimer?.invalidate()
        locationTimer?.invalidate()
        activeControl.cancel()
        monitors.forEach { $0.stop() }
        changeHandlers.forEach { $0.stop() }
    }

    public var indexDirectory: String {
        (database.path as NSString).deletingLastPathComponent
    }

    private var shouldOfferFullDiskAccess: Bool {
        guard settings.indexingEnabled, !settings.prefersLimitedAccess else { return false }
        if settings.needsLocationSetup { return true }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let protectedHomeFolders = ["Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures"]
            .map { home.appendingPathComponent($0).path }
        return settings.roots.contains { path in
            let root = Walk.normalizePath(path)
            return IndexedVolume.contains(root, home.path)
                || protectedHomeFolders.contains { IndexedVolume.contains($0, root) }
        }
    }

    public func checkLaunchAccess() {
        guard let accessCheck, launchAccessState == .unchecked || launchAccessState == .needsAccess else { return }
        launchAccessState = .checking
        accessCheckMessage = nil
        let db = database
        indexingQueue.async { [weak self] in
            let status = accessCheck()
            let indexCount = Result { try db.count() }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                switch indexCount {
                case .success(let count):
                    self.indexedRows = count
                    self.hasLoadedIndexCount = true
                    self.indexCountError = nil
                case .failure(let error):
                    self.indexCountError = "Could not read saved index: \(error)"
                }
                if status == .accessible, self.settings.prefersLimitedAccess {
                    self.settings.prefersLimitedAccess = false
                }
                self.showsLaunchAccessPrompt = status == .denied && self.shouldOfferFullDiskAccess
                if self.showsLaunchAccessPrompt {
                    self.accessCheckMessage = "Protected file access is still restricted. If you enabled Everywhere, quit and reopen the app to apply the change."
                    self.launchAccessState = .needsAccess
                } else {
                    self.launchAccessState = .ready
                    self.startIfNeeded()
                }
            }
        }
    }

    public func continueWithLimitedAccess() {
        guard launchAccessState == .needsAccess else { return }
        settings.prefersLimitedAccess = true
        showsLaunchAccessPrompt = false
        launchAccessState = .ready
        accessCheckMessage = nil
        startIfNeeded()
    }

    public func dismissPrivacyHint() {
        privacyHintDismissed = true
        showsPrivacyHint = false
    }

    public func dismissRebuildSuggestion() {
        rebuildSuggestionDismissed = true
        showsRebuildSuggestion = false
    }

    func updateRebuildSuggestion(now: Date = Date()) {
        guard !rebuildSuggestionDismissed else { return }
        guard started, settings.indexingEnabled, phase == .idle else { return }
        let overdue = settings.lastFullRebuildDate
            .map { now.timeIntervalSince($0) >= Self.rebuildRecommendationInterval } ?? true
        showsRebuildSuggestion = overdue && indexedRows > 0
    }

    /// A walk finished in the idle phase. Skips plus a current denial is the
    /// one combination where Full Disk Access explains what was missed; a
    /// dismissed hint stays dismissed for the session.
    private func noteScanFinished() {
        guard !privacyHintDismissed, progressStats.skipped > 0, let accessCheck else { return }
        if accessCheck() == .denied {
            showsPrivacyHint = true
        }
    }

    public func startIfNeeded() {
        if launchAccessState == .unchecked { checkLaunchAccess() }
        guard launchAccessState == .ready, !started, !settings.needsLocationSetup else { return }
        started = true
        let db = database
        indexingQueue.async { [weak self] in
            do {
                let count = try db.count()
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.indexedRows = count
                    self.hasLoadedIndexCount = true
                    if count == 0 && self.phase == .waiting && !self.isPaused {
                        self.rebuild()
                    }
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    self?.indexCountError = "Could not read saved index: \(error)"
                }
            }
        }
        let locationTimer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            self?.refreshLocationAvailability()
        }
        locationTimer.tolerance = 1
        self.locationTimer = locationTimer
        RunLoop.main.add(locationTimer, forMode: .common)
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            self?.checkScheduledFullCheck()
            self?.compactIndexIfNeeded()
            self?.updateRebuildSuggestion()
        }
        timer.tolerance = 6
        maintenanceTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        scheduleStartup()
    }

    public func checkScheduledFullCheck(now: Date = Date()) {
        guard started, automaticIndexingAllowed, settings.indexingEnabled, launchAccessState == .ready,
              !settings.needsLocationSetup, phase == .idle, !isCompacting,
              !reconciliationState.baselineFailed, scheduledFullCheckIsDue(now: now) else { return }
        reconcileAndMonitor()
    }

    private func scheduledFullCheckIsDue(now: Date) -> Bool {
        guard let interval = settings.fullCheckInterval.seconds else { return false }
        guard let baseline = lastFullCheckDate else { return true }
        return now.timeIntervalSince(baseline) >= interval
    }

    public func refreshLocationAvailability() {
        guard !locationRefreshRunning else { return }
        locationRefreshRunning = true
        let config = makeConfig(includeLocationAccess: false)
        let locations = settings.locations
        let bindings = settings.locationBindings
        let mountedVolumes = mountedVolumesProvider
        let control = activeControl
        locationQueue.async { [weak self] in
            let config = config.preparingFilesystemPaths()
            let mounts = mountedVolumes()
            let resolution = IndexLocationResolver.resolve(locations: locations, bindings: bindings, config: config, mounts: mounts)
            let resolvedConfig = resolution.applying(to: config)
            let volumes = IndexedVolume.discover(config: resolvedConfig, mounts: mounts)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.locationRefreshRunning = false
                guard self.activeControl === control else { return }
                let currentConfig = self.makeConfig(includeLocationAccess: false)
                guard self.settings.locations == locations, self.settings.locationBindings == bindings,
                      currentConfig.hasSameLogicalConfiguration(as: config) else {
                    self.refreshLocationAvailability()
                    return
                }
                let needsReconciliation = self.reconciliationState.needsReconciliation(
                    config: resolvedConfig, volumes: volumes, compareTopology: self.settings.liveUpdates
                )
                self.publishLocations(resolution, committed: false, applyBindings: !self.isBusy)
                let canReplaceReplay = self.phase == .reconciling && !self.isPaused
                    && self.preparationControl == nil && self.baselineControl == nil
                if self.started, self.automaticIndexingAllowed, self.settings.indexingEnabled,
                   self.phase == .idle || canReplaceReplay, !self.isCompacting,
                   !self.settings.needsLocationSetup, needsReconciliation {
                    self.reconcileAndMonitor()
                }
            }
        }
    }

    private func publishLocations(_ resolution: IndexLocationResolution, committed: Bool, applyBindings: Bool = true) {
        var statuses = resolution.statuses
        if !committed {
            for relocation in resolution.relocations {
                if let index = statuses.firstIndex(where: { $0.path == relocation.to }) {
                    statuses[index].path = relocation.from
                    statuses[index].isAvailable = false
                }
            }
        }
        statuses.sort { $0.path.count > $1.path.count }
        if locationStatuses != statuses {
            cancelSpotlightRefresh()
            locationStatuses = statuses
            indexRevision += 1
        }
        if applyBindings && (committed || resolution.relocations.isEmpty) {
            locationAccess = resolution.access
            if settings.locations != resolution.locations || settings.locationBindings != resolution.bindings {
                settings.applyLocationResolution(resolution)
            }
        }
    }

    func compactIndexIfNeeded(now: Date = Date()) {
        guard started, automaticIndexingAllowed, settings.indexingEnabled, phase == .idle, !isCompacting,
              lastMaintenanceCheck.map({ now.timeIntervalSince($0) >= 3600 }) ?? true else { return }
        lastMaintenanceCheck = now
        isCompacting = true
        let db = database
        let control = activeControl
        indexingQueue.async { [weak self] in
            var failure: String?
            if !control.isCancelled {
                do { try db.compactIfNeeded() }
                catch { failure = "Index compaction failed: \(error.localizedDescription)" }
            }
            let message = failure
            DispatchQueue.main.async { [weak self] in
                self?.isCompacting = false
                if !control.isCancelled, let message { self?.lastError = message }
            }
        }
    }

    public func setIndexingEnabled(_ enabled: Bool) {
        automaticIndexingAllowed = enabled
        settings.indexingEnabled = enabled
        cancelCountdown()
        activeControl.cancel()
        stopMonitor()
        isPaused = false
        phase = .idle
        if enabled && started { scheduleStartup() }
    }

    public func restartStartupDelay() {
        guard phase == .waiting else { return }
        let paused = isPaused
        scheduleStartup()
        if paused && phase == .waiting { togglePause() }
    }

    /// Leave the startup countdown and begin the catch-up immediately,
    /// whether the countdown is running or frozen.
    public func startIndexingNow() {
        guard phase == .waiting else { return }
        isPaused = false
        beginCatchUp()
    }

    private func scheduleStartup() {
        cancelCountdown()
        guard launchAccessState == .ready, settings.indexingEnabled, !settings.needsLocationSetup else { return }
        isPaused = false
        remainingDelay = hasLoadedIndexCount && indexedRows == 0 ? 0 : settings.startupDelaySeconds
        countdownDeadline = Date().addingTimeInterval(remainingDelay)
        countdownSeconds = Int(ceil(remainingDelay))
        phase = .waiting
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.updateCountdown()
        }
        countdownTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        updateCountdown()
    }

    func updateCountdown(now: Date = Date()) {
        guard phase == .waiting, !isPaused, let deadline = countdownDeadline else { return }
        remainingDelay = max(0, deadline.timeIntervalSince(now))
        countdownSeconds = Int(ceil(remainingDelay))
        guard remainingDelay == 0 else { return }
        beginCatchUp()
    }

    private func beginCatchUp() {
        reconciliationState.prepareForRetry()
        baselineControl = nil
        cancelCountdown()
        activeControl.cancel()
        let control = IndexingControl()
        activeControl = control
        phase = .reconciling
        preparationControl = control
        preparationRebuild = false
        let db = database
        let config = makeConfig(includeLocationAccess: false)
        let locations = settings.locations
        let bindings = settings.locationBindings
        let mountedVolumes = mountedVolumesProvider
        indexingQueue.async { [weak self] in
            guard control.waitUntilRunning() else { return }
            do {
                let config = config.preparingFilesystemPaths()
                let count = try db.count()
                let mounts = mountedVolumes()
                let resolution = IndexLocationResolver.resolve(locations: locations, bindings: bindings, config: config, mounts: mounts)
                let scanConfig = resolution.applying(to: config)
                let volumes = IndexedVolume.discover(config: scanConfig, mounts: mounts)
                let saved = IndexCheckpoint.load(databasePath: db.path)
                let checkpoint = saved?.isValid(databasePath: db.path, config: scanConfig, volumes: volumes) == true ? saved : nil
                DispatchQueue.main.async { [weak self] in
                    guard let self, !control.isCancelled else { return }
                    guard self.settings.locations == locations, self.settings.locationBindings == bindings,
                          self.makeConfig(includeLocationAccess: false).hasSameLogicalConfiguration(as: config) else {
                        self.beginCatchUp()
                        return
                    }
                    self.preparationControl = nil
                    self.indexedRows = count
                    self.publishLocations(resolution, committed: false)
                    let paused = self.isPaused
                    if count == 0 { self.rebuild() }
                    else if !resolution.relocations.isEmpty || !resolution.unavailablePathsToRemove.isEmpty {
                        self.reconcileAndMonitor()
                    }
                    else if let checkpoint {
                        self.lastFullCheckDate = checkpoint.scannedAt
                        if self.scheduledFullCheckIsDue(now: Date()) { self.reconcileAndMonitor() }
                        else { self.replayChanges(checkpoint, config: scanConfig, volumes: volumes) }
                    }
                    else { self.reconcileAndMonitor() }
                    if paused && self.canPause { self.togglePause() }
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard !control.isCancelled else { return }
                    self?.lastError = String(describing: error)
                    self?.isPaused = false
                    self?.phase = .idle
                }
            }
        }
    }

    private func cancelCountdown() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        countdownDeadline = nil
        countdownSeconds = 0
    }

    private func replayChanges(_ checkpoint: IndexCheckpoint, config: IndexConfig, volumes: [IndexedVolume]) {
        activeControl.cancel()
        stopMonitor()
        activeControl = IndexingControl()
        phase = .reconciling
        isPaused = false
        progressRows = 0
        progressStats = IndexerStats()
        lastError = nil
        if !startMonitor(checkpoint: checkpoint, config: config, volumes: volumes) {
            reconcileAndMonitor()
        }
    }

    public func rebuild() {
        guard launchAccessState == .ready, settings.indexingEnabled, !settings.needsLocationSetup else { return }
        cancelCountdown()
        beginIndexing(rebuild: true)
    }

    private func reconcileAndMonitor() {
        beginIndexing(rebuild: false)
    }

    private func beginIndexing(rebuild: Bool, preservingPause: Bool = false) {
        reconciliationState.prepareForRetry()
        baselineControl = nil
        activeControl.cancel()
        stopMonitor()
        IndexCheckpoint.remove(databasePath: database.path)
        let control = IndexingControl()
        if preservingPause { control.pause() }
        activeControl = control
        isPaused = preservingPause
        if rebuild && showsRebuildSuggestion { showsRebuildSuggestion = false }
        phase = rebuild ? .indexing : .reconciling
        preparationControl = control
        preparationRebuild = rebuild
        progressRows = 0
        progressStats = IndexerStats()
        lastError = nil

        let db = database
        let config = makeConfig(includeLocationAccess: false)
        let locations = settings.locations
        let bindings = settings.locationBindings
        let mountedVolumes = mountedVolumesProvider
        let retired = settings.retiredLocationPaths
        indexingQueue.async { [weak self] in
            guard control.waitUntilRunning() else { return }
            do {
                let config = config.preparingFilesystemPaths()
                let mounts = mountedVolumes()
                let resolution = IndexLocationResolver.resolve(locations: locations, bindings: bindings, config: config, mounts: mounts)
                let scanConfig = resolution.applying(to: config)
                let volumes = IndexedVolume.discover(config: scanConfig, mounts: mounts)
                let checkpoint = IndexCheckpoint(databasePath: db.path, config: scanConfig, volumes: volumes)
                let authorized = DispatchQueue.main.sync { [weak self] in
                    guard let self, !control.isCancelled, self.activeControl === control,
                          self.settings.locations == locations, self.settings.locationBindings == bindings,
                          self.makeConfig(includeLocationAccess: false).hasSameLogicalConfiguration(as: config) else { return false }
                    self.reconciliationState.beginAttempt(config: scanConfig, volumes: volumes)
                    self.settings.recordRetiredLocations(resolution.relocations.map(\.to))
                    return true
                }
                guard authorized, control.waitUntilRunning() else { return }
                let paths = resolution.locations.map(\.path)
                let lookupRoots = Array(Set(config.roots + paths + retired + resolution.relocations.map(\.to))).sorted()
                for relocation in resolution.relocations {
                    guard control.waitUntilRunning() else { return }
                    let destinationIsUnowned = !bindings.contains { $0.path == relocation.to && $0.path != relocation.from }
                    try db.relocateIndexedSubtree(from: relocation.from, to: relocation.to, roots: lookupRoots,
                                                  replacingEmptyDestination: destinationIsUnowned)
                }
                guard control.waitUntilRunning() else { return }
                try db.synchronizeIndexedRoots(roots: paths, previousRoots: lookupRoots)
                let protected = resolution.statuses.filter { $0.isAvailable || $0.keepIndexWhenUnavailable }.map(\.path)
                for path in resolution.unavailablePathsToRemove {
                    guard control.waitUntilRunning() else { return }
                    try db.removeIndexedSubtree(path: path, roots: lookupRoots, preservingSubtreesAt: protected)
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, !control.isCancelled else { return }
                    guard self.settings.locations == locations, self.settings.locationBindings == bindings,
                          self.makeConfig(includeLocationAccess: false).hasSameLogicalConfiguration(as: config) else {
                        self.beginIndexing(rebuild: rebuild, preservingPause: self.isPaused)
                        return
                    }
                    self.preparationControl = nil
                    self.publishLocations(resolution, committed: true)
                    self.settings.acknowledgeRetiredLocations()
                    let monitoring = self.startMonitor(checkpoint: checkpoint, suspended: true, config: scanConfig, volumes: volumes)
                    let preserved = resolution.statuses.filter { !$0.isAvailable && $0.keepIndexWhenUnavailable }.map(\.path)
                    self.runBaseline(rebuild: rebuild, config: scanConfig, checkpoint: checkpoint,
                                     monitoring: monitoring, control: control, preserved: preserved)
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self, !control.isCancelled else { return }
                    control.cancel()
                    self.preparationControl = nil
                    self.reconciliationState.failBaseline()
                    self.lastError = String(describing: error)
                    self.isPaused = false
                    self.phase = .idle
                    self.refreshLocationAvailability()
                }
            }
        }
    }

    private func runBaseline(rebuild: Bool, config: IndexConfig, checkpoint: IndexCheckpoint,
                             monitoring: Bool, control: IndexingControl, preserved: [String]) {
        baselineControl = control
        let db = database
        indexingQueue.async { [weak self] in
            guard control.waitUntilRunning() else { return }
            let progress: @Sendable (IndexerStats) -> Void = { [weak self] stats in
                DispatchQueue.main.async { [weak self] in
                    guard let self, !control.isCancelled else { return }
                    if stats.rows != self.progressStats.rows || stats.deleted != self.progressStats.deleted {
                        self.indexRevision += 1
                    }
                    self.progressRows = stats.rows
                    self.progressStats = stats
                }
            }
            do {
                if rebuild && !preserved.isEmpty {
                    try db.clear(preservingSubtreesAt: preserved, roots: config.roots)
                }
                if rebuild && preserved.isEmpty {
                    try db.clear()
                    try db.beginBulkLoad()
                    do {
                        try FilesystemIndexer(db: db, config: config).run(
                            isCancelled: { !control.waitUntilRunning() }, progress: progress
                        )
                    } catch {
                        try? db.endBulkLoad()
                        throw error
                    }
                    DispatchQueue.main.async { [weak self] in
                        guard !control.isCancelled else { return }
                        self?.phase = .finalizing
                        self?.isPaused = false
                        control.resume()
                    }
                    try db.endBulkLoad()
                    if !control.isCancelled {
                        try db.synchronizeIndexedRoots(roots: config.roots, previousRoots: config.roots, createMissingRoots: false)
                    }
                } else {
                    let reconciler = Reconciler(db: db, config: config, roots: config.roots, skipUnchangedDirs: false)
                    reconciler.skipsDirectoryTimeouts = true
                    try reconciler.run(isCancelled: { !control.waitUntilRunning() }, progress: progress)
                }
                let count = try db.count()
                DispatchQueue.main.async { [weak self] in
                    guard !control.isCancelled else { return }
                    guard let self else { return }
                    self.baselineControl = nil
                    self.indexedRows = count
                    self.indexRevision += 1
                    self.isPaused = false
                    self.lastFullCheckDate = checkpoint.scannedAt
                    if rebuild { self.settings.noteFullRebuild() }
                    if monitoring {
                        do { try checkpoint.save(databasePath: db.path) }
                        catch { self.lastError = String(describing: error) }
                        self.phase = .reconciling
                        self.changeHandlers.forEach { $0.resume() }
                    } else {
                        self.phase = .idle
                        self.noteScanFinished()
                        self.compactIndexIfNeeded()
                    }
                    self.updateRebuildSuggestion()
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self, !control.isCancelled else { return }
                    control.cancel()
                    self.stopMonitor()
                    self.baselineControl = nil
                    self.reconciliationState.failBaseline()
                    IndexCheckpoint.remove(databasePath: db.path)
                    self.lastError = String(describing: error)
                    self.isPaused = false
                    self.phase = .idle
                }
            }
        }
    }

    public func setLive(_ enabled: Bool) {
        settings.liveUpdates = enabled
        guard enabled else {
            if phase == .idle { stopMonitor() }
            return
        }
        guard launchAccessState == .ready, settings.indexingEnabled, !settings.needsLocationSetup else { return }
        if !monitors.isEmpty {
            live = true
            return
        }
        guard phase == .idle else { return }
        beginCatchUp()
    }

    func noteMonitoringUnavailable() {
        monitoringWarning = "Some locations do not support file-system monitoring. They refresh on reconnection and full checks."
        if changeHandlerErrors.isEmpty { lastError = monitoringWarning }
    }

    func makeChangeHandler(volume: IndexedVolume, config: IndexConfig, writer: IndexCheckpointWriter,
                           suspended: Bool = false) -> ChangeHandler {
        let handlerID = UUID()
        let control = activeControl
        let db = database
        return ChangeHandler(db: db, config: config, suspended: suspended, control: control,
            recoveryRoots: volume.roots, queue: changesQueue,
            onCommit: { [weak self] eventID, historyDone, stats in
                guard !control.isCancelled else { return }
                try writer.commit(volume: volume.path, eventID: eventID,
                                  journalEventID: IndexedVolume.currentJournalEventID(device: volume.device))
                let count = historyDone ? try db.count() : nil
                DispatchQueue.main.async { [weak self] in
                    guard let self, !control.isCancelled else { return }
                    if self.changeHandlerErrors.removeValue(forKey: handlerID) != nil {
                        self.lastError = self.changeHandlerErrors.values.first ?? self.monitoringWarning
                    }
                    if let count { self.indexedRows = count }
                    if stats.didChangeIndex { self.indexRevision += 1 }
                    if stats.scannedItems > 0 || stats.scannedDirectories > 0 || stats.skipped > 0 {
                        var progress = self.progressStats
                        progress.scannedItems += stats.scannedItems
                        progress.scannedDirectories += stats.scannedDirectories
                        progress.skipped += stats.skipped
                        self.progressStats = progress
                    }
                    if historyDone {
                        guard self.replayProgress.finish(volume: volume.path) else { return }
                        self.isPaused = false
                        self.phase = .idle
                        self.live = self.settings.liveUpdates
                        if !self.settings.liveUpdates { self.stopMonitor() }
                        self.noteScanFinished()
                        self.compactIndexIfNeeded()
                        self.updateRebuildSuggestion()
                    }
                }
            }, onError: { [weak self] error in
                DispatchQueue.main.async { [weak self] in
                    guard let self, !control.isCancelled else { return }
                    let message = String(describing: error)
                    self.changeHandlerErrors[handlerID] = message
                    self.lastError = message
                }
            })
    }

    private func startMonitor(checkpoint: IndexCheckpoint, suspended: Bool = false,
                              config: IndexConfig, volumes: [IndexedVolume]) -> Bool {
        guard monitors.isEmpty else { return true }
        let db = database
        reconciliationState.beginAttempt(config: config, volumes: volumes)
        guard !volumes.isEmpty, Set(volumes.map(\.path)) == Set(checkpoint.volumeCursors.keys) else { return false }
        replayProgress = JournalReplayProgress(volumes: volumes.map(\.path))
        let writer = IndexCheckpointWriter(checkpoint, databasePath: db.path)
        for volume in volumes {
            guard let cursor = checkpoint.volumeCursors[volume.path] else { return false }
            let handler = makeChangeHandler(volume: volume, config: config, writer: writer, suspended: suspended)
            let since = suspended || volume.journalIdentity == nil ? UInt64(kFSEventStreamEventIdSinceNow) : cursor.eventID
            let monitor = FSEventsMonitor(volume: volume, since: since) { events in
                handler.ingest(events: events)
            }
            guard monitor.start() else {
                monitor.stop()
                handler.stop(cancelControl: false)
                noteMonitoringUnavailable()
                if suspended {
                    _ = replayProgress.finish(volume: volume.path)
                    continue
                }
                monitors.forEach { $0.stop() }
                changeHandlers.forEach { $0.stop(cancelControl: false) }
                monitors = []
                changeHandlers = []
                replayProgress = JournalReplayProgress()
                return false
            }
            monitors.append(monitor)
            changeHandlers.append(handler)
            if suspended || volume.journalIdentity == nil {
                handler.ingest(events: [FileSystemEvent(path: "", id: cursor.eventID,
                                                       flags: UInt32(kFSEventStreamEventFlagHistoryDone))])
            }
        }
        live = settings.liveUpdates && !monitors.isEmpty
        return !monitors.isEmpty
    }

    private func stopMonitor() {
        monitors.forEach { $0.stop() }
        monitors = []
        changeHandlers.forEach { $0.stop() }
        changeHandlers = []
        changeHandlerErrors = [:]
        monitoringWarning = nil
        replayProgress = JournalReplayProgress()
        live = false
    }

    func makeConfig(includeLocationAccess: Bool = true) -> IndexConfig {
        let canonicalRoots = settings.roots.map(Walk.normalizePath)
        var prefixes = settings.builtInExcludedFolders.filter { prefix in
            !canonicalRoots.contains { IndexedVolume.contains(prefix, $0) }
        }
        prefixes.append(indexDirectory)
        for folder in settings.excludedFolders {
            prefixes.append(Walk.normalizePath(folder))
        }
        var seenPrefixes = Set<String>()
        prefixes = prefixes.filter { seenPrefixes.insert($0).inserted }
        var config = IndexConfig(
            roots: settings.roots,
            exclusions: settings.exclusions,
            namePatterns: settings.excludedNamePatterns,
            skipPathPrefixes: prefixes,
            skipDirNames: settings.builtInExcludedDirectoryNames,
            indexFinderMetadata: settings.indexFinderMetadata
        )
        config.defaultSkipPathPrefixes = settings.builtInExcludedFolders
        config.explicitSkipPathPrefixes = [indexDirectory] + settings.excludedFolders
        if includeLocationAccess {
            config.locationAccess = locationAccess
            config.locationIdentities = settings.locationBindings.map { binding in
                let keep = settings.locations.first(where: { $0.id == binding.rootID })?.keepIndexWhenUnavailable ?? true
                return "\(binding.path)\u{0}\(binding.volumeIdentity)\u{0}\(keep)"
            }.sorted()
        }
        return config
    }
}
