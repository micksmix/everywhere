import Combine
import Darwin
import XCTest
@testable import EverywhereCore

final class FullDiskAccessTests: XCTestCase {
    func testProbeDistinguishesRestrictionsFromMissingFilesAndUnixPermissions() {
        XCTAssertEqual(FullDiskAccess.probe(paths: ["test"], openFile: { _ in EPERM }), .denied)
        for error in [ENOENT, EACCES, EIO, ENOTDIR] {
            XCTAssertEqual(FullDiskAccess.probe(paths: ["test"], openFile: { _ in error }), .unknown)
        }
        XCTAssertEqual(FullDiskAccess.probe(paths: ["denied", "allowed"], openFile: {
            $0 == "denied" ? EPERM : 0
        }), .accessible)
        XCTAssertEqual(FullDiskAccess.probe(paths: ["missing", "denied"], openFile: {
            $0 == "missing" ? ENOENT : EPERM
        }), .denied)
    }

    @MainActor
    func testLaunchPromptForDeniedAccessWithFreshOrSavedIndex() async throws {
        for populated in [false, true] {
            for status in [FullDiskAccessStatus.accessible, .denied, .unknown] {
                let fixture = try AccessFixture()
                defer { fixture.cleanUp() }
                fixture.settings.startupDelay = 3600
                if populated {
                    fixture.settings.roots = ["/"]
                    try TestTree(db: fixture.database).add(path: "/saved.txt")
                }
                let savedCount = try fixture.database.count()
                let check = AccessProbe(status)
                let service = IndexService(settings: fixture.settings, database: fixture.database, accessCheck: { check.check() })
                defer { service.setIndexingEnabled(false) }
                await resolveLaunchAccess(service)
                XCTAssertEqual(service.showsLaunchAccessPrompt, status == .denied)
                XCTAssertEqual(check.calls, 1)
                if status == .denied {
                    XCTAssertEqual(service.phase, .idle)
                    XCTAssertEqual(service.indexedRows, savedCount)
                }
            }
        }
    }

    @MainActor
    func testLaunchProbeDoesNotPromptForNarrowOrDisabledIndexing() async throws {
        for indexingEnabled in [false, true] {
            let fixture = try AccessFixture()
            defer { fixture.cleanUp() }
            fixture.settings.indexingEnabled = indexingEnabled
            fixture.settings.roots = [indexingEnabled ? fixture.directory.path : "/"]
            try TestTree(db: fixture.database).add(path: "/saved.txt")
            let check = AccessProbe(.denied)
            let service = IndexService(settings: fixture.settings, database: fixture.database, accessCheck: { check.check() })
            defer { service.setIndexingEnabled(false) }
            await resolveLaunchAccess(service)
            XCTAssertEqual(check.calls, 1)
            XCTAssertFalse(service.showsLaunchAccessPrompt)
            XCTAssertEqual(service.launchAccessState, .ready)
        }
    }

    @MainActor
    func testPermissionPromptPrecedesLocationSetupAndRechecksWithoutStartingScan() async throws {
        let fixture = try AccessFixture()
        defer { fixture.cleanUp() }
        XCTAssertTrue(fixture.settings.needsLocationSetup)
        let check = AccessProbe(.denied)
        let service = IndexService(settings: fixture.settings, database: fixture.database, accessCheck: { check.check() })
        defer { service.setIndexingEnabled(false) }
        let denied = expectation(description: "Prompt before choosing locations")
        let subscription = service.$launchAccessState.filter { $0 == .needsAccess }.prefix(1).sink { _ in denied.fulfill() }
        service.startIfNeeded()
        service.rebuild()
        await fulfillment(of: [denied], timeout: 5)
        withExtendedLifetime(subscription) {}
        XCTAssertTrue(service.showsLaunchAccessPrompt)
        service.rebuild()
        service.setLive(true)
        XCTAssertEqual(service.phase, .idle)
        XCTAssertFalse(service.live)
        XCTAssertEqual(try fixture.database.count(), 0)
        check.setStatus(.accessible)
        let granted = expectation(description: "Access granted on retry")
        let retrySubscription = service.$launchAccessState.filter { $0 == .ready }.prefix(1).sink { _ in granted.fulfill() }
        service.checkLaunchAccess()
        await fulfillment(of: [granted], timeout: 5)
        withExtendedLifetime(retrySubscription) {}
        XCTAssertFalse(service.showsLaunchAccessPrompt)
        XCTAssertTrue(fixture.settings.needsLocationSetup)
        XCTAssertEqual(service.phase, .idle)
        XCTAssertEqual(try fixture.database.count(), 0)
    }

    @MainActor
    func testPrivacyHintTracksSkipsOnlyWhileAccessIsDeniedAndStaysDismissed() async throws {
        try await runPrivacyHintCase(status: .denied, expectHint: true)
        try await runPrivacyHintCase(status: .accessible, expectHint: false)
        try await runPrivacyHintCase(status: .unknown, expectHint: false)
    }

    @MainActor
    private func runPrivacyHintCase(status: FullDiskAccessStatus, expectHint: Bool) async throws {
        let fixture = try AccessFixture()
        defer { fixture.cleanUp() }
        let root = fixture.directory.appendingPathComponent("files")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("example.txt"))
        let locked = root.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        if FileManager.default.isReadableFile(atPath: locked.path) {
            throw XCTSkip("The process can read directories regardless of their permissions")
        }
        fixture.settings.roots = [root.path]
        fixture.settings.liveUpdates = false
        let check = AccessProbe(status)
        let service = IndexService(settings: fixture.settings, database: fixture.database, accessCheck: { check.check() })
        defer { service.setIndexingEnabled(false) }
        let finished = expectation(description: "Scan completes")
        let scanSubscription = service.$phase.dropFirst().filter { $0 == .idle }.prefix(1).sink { _ in finished.fulfill() }
        service.startIfNeeded()
        await fulfillment(of: [finished], timeout: 10)
        withExtendedLifetime(scanSubscription) {}
        XCTAssertFalse(service.showsLaunchAccessPrompt)
        XCTAssertGreaterThan(service.progressStats.skipped, 0)
        XCTAssertEqual(service.showsPrivacyHint, expectHint)
        XCTAssertEqual(check.calls, 2)
        guard expectHint else { return }
        service.dismissPrivacyHint()
        XCTAssertFalse(service.showsPrivacyHint)
        let rescan = expectation(description: "Rescan after dismissal completes")
        let rescanSubscription = service.$phase.dropFirst().filter { $0 == .idle }.prefix(1).sink { _ in rescan.fulfill() }
        service.rebuild()
        await fulfillment(of: [rescan], timeout: 10)
        withExtendedLifetime(rescanSubscription) {}
        XCTAssertFalse(service.showsPrivacyHint)
        XCTAssertEqual(check.calls, 2)
    }

    @MainActor
    func testLimitedAccessStartsIndexingAndDoesNotPromptAgainThisLaunch() async throws {
        let fixture = try AccessFixture()
        defer { fixture.cleanUp() }
        let root = fixture.directory.appendingPathComponent("files")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("example.txt"))
        fixture.settings.liveUpdates = false
        let check = AccessProbe(.denied)
        let service = IndexService(settings: fixture.settings, database: fixture.database, accessCheck: { check.check() })
        defer { service.setIndexingEnabled(false) }
        await resolveLaunchAccess(service)
        XCTAssertTrue(service.showsLaunchAccessPrompt)
        fixture.settings.roots = [root.path]
        service.rebuild()
        service.setLive(true)
        XCTAssertEqual(service.phase, .idle)
        XCTAssertEqual(try fixture.database.count(), 0)
        let finished = expectation(description: "Limited scan completes")
        let scanSubscription = service.$phase.dropFirst().filter { $0 == .idle }.prefix(1).sink { _ in finished.fulfill() }
        service.continueWithLimitedAccess()
        await fulfillment(of: [finished], timeout: 10)
        withExtendedLifetime(scanSubscription) {}
        XCTAssertFalse(service.showsLaunchAccessPrompt)
        XCTAssertEqual(try fixture.database.search(SearchRequest(text: "example")).total, 1)
        service.startIfNeeded()
        service.checkLaunchAccess()
        XCTAssertEqual(check.calls, 1)
    }

    @MainActor
    func testLimitedAccessChoicePersistsUntilAccessIsDetected() async throws {
        let fixture = try AccessFixture()
        defer { fixture.cleanUp() }
        let check = AccessProbe(.denied)
        let service = IndexService(settings: fixture.settings, database: fixture.database, accessCheck: { check.check() })
        await resolveLaunchAccess(service)
        XCTAssertTrue(service.showsLaunchAccessPrompt)
        service.continueWithLimitedAccess()

        let launches: [(status: FullDiskAccessStatus, showsPrompt: Bool, prefersLimitedAccess: Bool)] = [
            (.denied, false, true),
            (.unknown, false, true),
            (.accessible, false, false),
            (.denied, true, false)
        ]
        for (status, showsPrompt, prefersLimitedAccess) in launches {
            check.setStatus(status)
            let settings = IndexSettings(defaults: fixture.defaults)
            let nextLaunch = IndexService(settings: settings, database: fixture.database, accessCheck: { check.check() })
            await resolveLaunchAccess(nextLaunch)
            XCTAssertEqual(nextLaunch.showsLaunchAccessPrompt, showsPrompt)
            XCTAssertEqual(settings.prefersLimitedAccess, prefersLimitedAccess)
        }
        XCTAssertEqual(check.calls, 5)
    }

    @MainActor
    private func resolveLaunchAccess(_ service: IndexService) async {
        let checked = expectation(description: "Launch access resolved")
        let subscription = service.$launchAccessState.filter { $0 == .ready || $0 == .needsAccess }.prefix(1).sink { _ in checked.fulfill() }
        service.startIfNeeded()
        await fulfillment(of: [checked], timeout: 5)
        withExtendedLifetime(subscription) {}
    }
}

private final class AccessProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var status: FullDiskAccessStatus
    private var count = 0

    init(_ status: FullDiskAccessStatus) { self.status = status }

    var calls: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func setStatus(_ status: FullDiskAccessStatus) {
        lock.lock()
        defer { lock.unlock() }
        self.status = status
    }

    func check() -> FullDiskAccessStatus {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return status
    }
}

private final class AccessFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("everywhere-access-\(UUID())")
    let suite = "EverywhereTests.\(UUID())"
    let defaults: UserDefaults
    let settings: IndexSettings
    let database: Database

    init() throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(directory.appendingPathComponent("storage/index.sqlite").path, forKey: "IndexDatabasePath")
        settings = IndexSettings(defaults: defaults)
        database = try Database(path: settings.indexPath)
    }

    func cleanUp() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }
}
