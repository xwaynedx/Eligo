import AppKit
import CoreGraphics
import Darwin
import XCTest
@testable import Eligo

@MainActor
final class NSWorkspaceOpenerIntegrationTests: XCTestCase {
    // Share the registered app, never its processes or their launch receipts.
    private static var sharedFixture: WorkspaceForwardingFixture?

    private func makeWorkspaceForwardingFixture() async throws -> WorkspaceForwardingFixture {
        if let existing = Self.sharedFixture {
            try await existing.prepareForReuse()
            return existing
        }
        let fixture = try await WorkspaceForwardingFixture(showsWindows: false)
        Self.sharedFixture = fixture
        return fixture
    }

    override nonisolated func tearDown() async throws {
        try await Self.sharedFixture?.stopApplications()
        try await super.tearDown()
    }

    override class func tearDown() {
        MainActor.assumeIsolated {
            if let fixture = sharedFixture {
                do { try fixture.unregister() }
                catch { XCTFail("Failed to unregister shared fixture: \(error)") }
                sharedFixture = nil
            }
        }
        super.tearDown()
    }

    func testColdLaunchForwardsCompleteOrderedArgumentsAndApplicationIdentity() async throws {
        let fixture = try await makeWorkspaceForwardingFixture()
        let arguments = ["--incognito", "--", "https://fixture.invalid/cold?request=\(UUID().uuidString)"]

        let result = try await openWorkspaceFixture(fixture.appURL, arguments: arguments, newInstance: true)
        let app = try XCTUnwrap(result.get())
        let record = try await fixture.record(for: app)

        XCTAssertEqual(record.arguments, arguments, "Cold launch must forward the complete ordered argv")
        XCTAssertEqual(record.bundleIdentifier, fixture.bundleIdentifier)
        XCTAssertEqual(record.processIdentifier, app.processIdentifier)
        XCTAssertFalse(record.launchID.isEmpty)
        XCTAssertFalse(app.isTerminated)
        XCTAssertEqual(app.bundleURL?.resolvingSymlinksInPath(), fixture.appURL.resolvingSymlinksInPath())
        workspaceFixtureEvent("cold.accepted", ["pid": app.processIdentifier, "argv": record.arguments, "launchID": record.launchID])
    }

    func testWarmLaunchCreatesDistinctInstanceReceivingThisRequestsArguments() async throws {
        let fixture = try await makeWorkspaceForwardingFixture()
        let firstArguments = ["--incognito", "--", "https://fixture.invalid/first?request=\(UUID().uuidString)"]
        let firstResult = try await openWorkspaceFixture(fixture.appURL, arguments: firstArguments, newInstance: false)
        let first = try XCTUnwrap(firstResult.get())
        let firstRecord = try await fixture.record(for: first)
        XCTAssertEqual(firstRecord.arguments, firstArguments)
        XCTAssertFalse(first.isTerminated)
        let unbound = LaunchTargetInfo(bundleIdentifier: fixture.bundleIdentifier, isColdLaunch: true, discoveryURL: fixture.appURL)
        let system = WorkspaceActivationSystem()
        XCTAssertEqual(system.findApplication(for: unbound, excludingPID: nil)?.processIdentifier, first.processIdentifier)
        let differentInstall = LaunchTargetInfo(bundleIdentifier: fixture.bundleIdentifier, isColdLaunch: true,
                                               discoveryURL: fixture.appURL.appendingPathComponent("Other.app"))
        XCTAssertNil(system.findApplication(for: differentInstall, excludingPID: nil))

        let secondArguments = ["--incognito", "--", "https://fixture.invalid/second?request=\(UUID().uuidString)"]
        let secondResult = try await openWorkspaceFixture(fixture.appURL, arguments: secondArguments, newInstance: true)
        let second = try XCTUnwrap(secondResult.get())
        let secondRecord = try await fixture.record(for: second)

        XCTAssertNotEqual(second.processIdentifier, first.processIdentifier, "Warm launch must create a new process")
        XCTAssertNotEqual(secondRecord.launchID, firstRecord.launchID, "Warm launch must not reuse the first record")
        XCTAssertEqual(secondRecord.arguments, secondArguments, "Warm launch must receive this request's ordered argv")
        XCTAssertEqual(secondRecord.bundleIdentifier, fixture.bundleIdentifier)
        XCTAssertEqual(secondRecord.processIdentifier, second.processIdentifier)
        XCTAssertFalse(first.isTerminated)
        XCTAssertFalse(second.isTerminated)
        XCTAssertNil(system.findApplication(for: unbound, excludingPID: nil))
        workspaceFixtureEvent("warm.observed", [
            "firstPID": first.processIdentifier, "secondPID": second.processIdentifier,
            "firstLaunchID": firstRecord.launchID, "secondLaunchID": secondRecord.launchID,
            "firstArguments": firstRecord.arguments, "secondArguments": secondRecord.arguments
        ])
    }

    func testWarmChromiumNilReplyExcludesTheOldInstanceUntilANewProcessRegisters() async throws {
        for scenario in ["registers", "forwards", "neverRegisters"] {
            let fixture = try await makeWorkspaceForwardingFixture()
            let started = try await openWorkspaceFixture(fixture.appURL, arguments: [], newInstance: false)
            let old = try XCTUnwrap(started.get())
            _ = try await fixture.record(for: old)
            let workspace = DeferredNilWorkspace()
            let browser = Browser(name: "Chromium fixture", bundleIdentifier: "com.google.Chrome", appURL: fixture.appURL, priority: 0)
            let launcher = BrowserLauncher(workspace: workspace, runningApplications: { _ in [old] })
            var outcome: LaunchOutcome?
            launcher.open(URL(string: "https://fixture.invalid/\(scenario)")!, in: OpenDestination(browser: browser, mode: .privateBrowsing)) {
                outcome = $0
            }
            guard case let .accepted(target) = outcome else { return XCTFail("Expected controlled nil acceptance") }
            XCTAssertEqual(target.excludedDiscoveryPIDs, [old.processIdentifier])
            // Use the production lookup against real registered processes. Only the
            // fixture bundle ID substitutes for the installed Chrome bundle ID.
            let discovery = WorkspaceActivationSystem(runningApplications: { identifier in
                XCTAssertEqual(identifier, browser.id)
                return NSRunningApplication.runningApplications(withBundleIdentifier: fixture.bundleIdentifier)
            })
            XCTAssertNil(discovery.findApplication(for: target, excludingPID: nil), "A is already visible at the first lookup")
            let system = RecordingDiscoveryActivationSystem(discovery: discovery)
            let clock = ActivationTestClock()
            let activator = NSRunningApplicationActivator(system: system, now: { clock.now }, schedule: clock.schedule)
            var settlements: [ActivationSettlement] = []
            activator.activate(target, token: ActivationToken()) { settlements.append($0) }
            system.events.emit(.activated(bundleIdentifier: browser.id, processIdentifier: old.processIdentifier))
            clock.advance(to: 0.1)
            XCTAssertTrue(system.events.yieldedProcessIdentifiers.isEmpty)
            XCTAssertTrue(settlements.isEmpty, "An old-instance activation must not settle an unidentified new launch")

            if scenario == "neverRegisters" {
                clock.advance(to: 2.5)
                XCTAssertEqual(settlements, [.settleTimedOut])
                XCTAssertTrue(system.events.yieldedProcessIdentifiers.isEmpty)
            } else {
                let launched = try await openWorkspaceFixture(fixture.appURL, arguments: workspace.arguments, newInstance: true)
                let new = try XCTUnwrap(launched.get())
                let record = try await fixture.record(for: new)
                XCTAssertEqual(record.arguments, workspace.arguments)
                XCTAssertNotEqual(new.processIdentifier, old.processIdentifier)
                XCTAssertEqual(discovery.findApplication(for: target, excludingPID: nil)?.processIdentifier, new.processIdentifier)
                system.events.emit(.changed)
                XCTAssertEqual(system.events.yieldedProcessIdentifiers, [new.processIdentifier])
                system.events.emit(.activated(bundleIdentifier: browser.id, processIdentifier: old.processIdentifier))
                XCTAssertTrue(settlements.isEmpty)
                if scenario == "forwards" {
                    XCTAssertTrue(new.terminate())
                    let exited = try await waitUntil(timeout: 3) { new.isTerminated }
                    XCTAssertTrue(exited)
                    system.events.emit(.terminated(bundleIdentifier: browser.id, processIdentifier: new.processIdentifier))
                    XCTAssertEqual(system.events.yieldedProcessIdentifiers, [new.processIdentifier, old.processIdentifier])
                    system.events.emit(.activated(bundleIdentifier: browser.id, processIdentifier: old.processIdentifier))
                } else {
                    system.events.emit(.activated(bundleIdentifier: browser.id, processIdentifier: new.processIdentifier))
                }
                XCTAssertEqual(settlements, [.activated])
            }
            system.events.emit(.activated(bundleIdentifier: browser.id, processIdentifier: old.processIdentifier))
            clock.advance(to: 20)
            XCTAssertEqual(settlements.count, 1)
            XCTAssertEqual(workspace.requests, 1, "Discovery must never issue another URL delivery")
            XCTAssertFalse(old.isTerminated)
            workspaceFixtureEvent("nil-identity.checked", ["scenario": scenario, "oldPID": old.processIdentifier,
                "activationPIDs": system.events.yieldedProcessIdentifiers, "settlement": String(describing: settlements[0]),
                "nilReplyInjected": true, "requests": workspace.requests])
        }
    }

    func testWarmChromiumPrivateForwarderCanExitWithoutFailingTheWindowHost() async throws {
        let fixture = try await makeWorkspaceForwardingFixture()
        let started = try await openWorkspaceFixture(fixture.appURL, arguments: [], newInstance: false)
        let resident = try XCTUnwrap(started.get())
        _ = try await fixture.record(for: resident)
        let browser = Browser(name: "Chromium fixture", bundleIdentifier: "com.google.Chrome", appURL: fixture.appURL, priority: 0)
        let launcher = BrowserLauncher(runningApplications: { _ in [resident] })
        let url = try XCTUnwrap(URL(string: "https://fixture.invalid/private?request=" + UUID().uuidString))
        let outcome = await withCheckedContinuation { continuation in
            launcher.open(url, in: OpenDestination(browser: browser, mode: .privateBrowsing)) { continuation.resume(returning: $0) }
        }
        guard case let .accepted(target) = outcome else { return XCTFail("Expected LaunchServices acceptance") }
        let forwarder = try XCTUnwrap(target.application)
        XCTAssertNotEqual(forwarder.processIdentifier, resident.processIdentifier)
        let record = try await fixture.record(for: forwarder)
        XCTAssertEqual(record.arguments, ["--incognito", "--", url.absoluteString])
        XCTAssertEqual(target.forwardingRecipients.map(\.processIdentifier), [resident.processIdentifier])

        XCTAssertTrue(forwarder.terminate())
        let exited = try await waitUntil(timeout: 3) { forwarder.isTerminated }
        XCTAssertTrue(exited)
        for exitTime in [1.95, 2.1] {
            for stateChangedFirst in [true, false] {
                let system = ControlledActivationSystem()
                system.application = ControlledActivationApplication(processIdentifier: forwarder.processIdentifier)
                let clock = ActivationTestClock()
                let activator = NSRunningApplicationActivator(system: system, now: { clock.now }, schedule: clock.schedule)
                var results: [ActivationSettlement] = []
                activator.activate(target, token: ActivationToken()) { results.append($0) }
                system.emit(.activated(bundleIdentifier: browser.id, processIdentifier: resident.processIdentifier))
                XCTAssertTrue(results.isEmpty, "The returned PID owns the request until its exit is observed")
                clock.advance(to: exitTime)
                system.application?.isTerminated = stateChangedFirst
                if stateChangedFirst { system.emit(.changed) }
                system.emit(.terminated(bundleIdentifier: browser.id, processIdentifier: forwarder.processIdentifier))
                let expected = exitTime < 2 ? [forwarder.processIdentifier, resident.processIdentifier] : [forwarder.processIdentifier]
                XCTAssertEqual(system.yieldedProcessIdentifiers, expected)
                XCTAssertTrue(results.isEmpty)
                if stateChangedFirst {
                    clock.advance(to: 2.5)
                    XCTAssertEqual(results, [.settleTimedOut])
                } else {
                    system.emit(.activated(bundleIdentifier: browser.id, processIdentifier: resident.processIdentifier))
                    XCTAssertEqual(results, [.activated])
                }
            }
        }
        // The recipient can announce activation before Workspace publishes the forwarder's exit notification.
        let system = ControlledActivationSystem()
        system.application = ControlledActivationApplication(processIdentifier: forwarder.processIdentifier)
        let activator = NSRunningApplicationActivator(system: system)
        var result: ActivationSettlement?
        activator.activate(target, token: ActivationToken()) { result = $0 }
        system.application?.isTerminated = true
        system.emit(.activated(bundleIdentifier: browser.id, processIdentifier: resident.processIdentifier))
        XCTAssertEqual(result, .activated)
        XCTAssertEqual(system.yieldedProcessIdentifiers, [forwarder.processIdentifier])
        XCTAssertFalse(resident.isTerminated)
    }

    func testMissingApplicationReportsFailureWithoutAnApplication() async throws {
        try requireDesktopSession()
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("EligoMissingWorkspaceFixture-\(UUID().uuidString).app")
        let result = try await openWorkspaceFixture(missing, arguments: ["--incognito", "--", "https://fixture.invalid/missing"], newInstance: true)
        guard case let .failure(error) = result else { return XCTFail("Expected LaunchServices rejection") }
        workspaceFixtureEvent("missing.rejected", ["domain": error.domain, "code": error.code, "success": false, "applicationIsNil": true])
    }

    func testExternalToolTimeoutIsBoundedAndReapsProcess() throws {
        let start = ContinuousClock.now
        do {
            try WorkspaceFixtureTools.run("/bin/sh", ["-c", "sleep 30 & wait"], timeout: 0.05)
            XCTFail("A hanging fixture tool must time out")
        } catch WorkspaceFixtureError.toolTimedOut(let pid, let command, let timeout) {
            XCTAssertEqual(command, ["/bin/sh", "-c", "sleep 30 & wait"])
            XCTAssertEqual(timeout, 0.05)
            XCTAssertGreaterThan(pid, 0)
            XCTAssertFalse(workspaceProcessExists(pid))
            XCTAssertFalse(workspaceProcessGroupExists(pid), "A timed-out compiler's child processes must also exit")
            // Timeout + TERM/KILL/group waits can total 4.05s before scheduling overhead.
            XCTAssertLessThan(start.duration(to: .now), .seconds(6))
            workspaceFixtureEvent("tool.timeoutVerified", ["pid": pid, "reaped": true, "childGroupGone": true])
        }
    }

    func testNormalURLReturnsTheReceivingFixtureProcess() async throws {
        let fixture = try await makeWorkspaceForwardingFixture()
        let file = fixture.appURL.appendingPathComponent("Contents/Info.plist")
        let completed = expectation(description: "Normal URL recipient")
        completed.assertForOverFulfill = true
        var recipient: NSRunningApplication?
        NSWorkspaceOpener().openURLs([file], withApplicationAt: fixture.appURL) { reply in
            XCTAssertTrue(Thread.isMainThread)
            if case let .success(application) = reply { recipient = application }
            else { XCTFail("Expected a receiving application") }
            completed.fulfill()
        }
        let wait = await XCTWaiter.fulfillment(of: [completed], timeout: 10)
        XCTAssertEqual(wait, .completed)
        let app = try XCTUnwrap(recipient)
        let record = try await fixture.record(for: app)
        XCTAssertEqual(record.bundleIdentifier, fixture.bundleIdentifier)
        XCTAssertEqual(record.processIdentifier, app.processIdentifier)
        let received = try await fixture.receivedURLs(for: app)
        XCTAssertEqual(received.map { $0.resolvingSymlinksInPath() }, [file.resolvingSymlinksInPath()])
    }

    func testMissingApplicationForURLsReportsFailure() async throws {
        try requireDesktopSession()
        let identity = UUID().uuidString
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("EligoMissingWorkspaceFixture-\(identity).app")
        let url = try XCTUnwrap(URL(string: "eligo-fixture-\(identity.lowercased())://missing"))
        let completed = expectation(description: "Real NSWorkspace URL-open failure callback")
        completed.assertForOverFulfill = true
        var result: Result<NSRunningApplication?, NSError>?
        var callbackCount = 0
        NSWorkspaceOpener().openURLs([url], withApplicationAt: missing) { reply in
            XCTAssertTrue(Thread.isMainThread)
            callbackCount += 1
            result = reply
            completed.fulfill()
        }
        let wait = await XCTWaiter.fulfillment(of: [completed], timeout: 10)
        XCTAssertEqual(wait, .completed)
        XCTAssertEqual(callbackCount, 1)
        guard case let .failure(error) = try XCTUnwrap(result) else { return XCTFail("Expected URL-open rejection") }
        workspaceFixtureEvent("missingURLs.rejected", ["success": false, "domain": error.domain, "code": error.code, "callbackCount": callbackCount])
    }

    func testRegistryReadbackRejectsUnknownOrIncompleteRecords() throws {
        let separator = "\n--------------------------------------------------------------------------------\n"
        let identifier = "test.eligo.nsworkspace.parser"
        let record = separator + "identifier: " + identifier + "\npath: /tmp/fixture.app\n"
        XCTAssertEqual(try WorkspaceForwardingFixture.registrationPaths(in: record, for: identifier), ["/tmp/fixture.app"])
        XCTAssertEqual(try WorkspaceForwardingFixture.registrationPaths(in: record, for: "different.identifier"), [])
        XCTAssertThrowsError(try WorkspaceForwardingFixture.registrationPaths(in: "unknown registry output", for: identifier))
        XCTAssertThrowsError(try WorkspaceForwardingFixture.registrationPaths(in: separator + "path: /tmp/fixture.app\n", for: identifier))
        let incomplete = record + separator + "identifier: " + identifier + "\n"
        XCTAssertThrowsError(try WorkspaceForwardingFixture.registrationPaths(in: incomplete, for: identifier))
    }

}

@MainActor
private final class DeferredNilWorkspace: WorkspaceOpening {
    var arguments: [String] = []
    var requests = 0
    func openURLs(_ urls: [URL], withApplicationAt applicationURL: URL, completion: @escaping WorkspaceCompletion) {
        XCTFail("Private delivery must not fall back to Normal")
    }
    func openApplication(at applicationURL: URL, arguments: [String], createsNewApplicationInstance: Bool,
                         completion: @escaping WorkspaceCompletion) {
        XCTAssertTrue(createsNewApplicationInstance)
        self.arguments = arguments
        requests += 1
        completion(.success(nil))
    }
}

@MainActor
private final class RecordingDiscoveryActivationSystem: ApplicationActivationSystem {
    let discovery: WorkspaceActivationSystem
    let events = ControlledActivationSystem()
    var isSourceActive: Bool { events.isSourceActive }
    init(discovery: WorkspaceActivationSystem) { self.discovery = discovery }
    func findApplication(for target: LaunchTargetInfo, excludingPID: pid_t?) -> (any ActivationApplication)? {
        discovery.findApplication(for: target, excludingPID: excludingPID)
    }
    func yieldActivation(to application: any ActivationApplication) { events.yieldActivation(to: application) }
    func observe(_ action: @escaping @MainActor @Sendable (ApplicationActivationEvent) -> Void) -> () -> Void { events.observe(action) }
}

@MainActor
private func requireDesktopSession() throws {
    guard CGSessionCopyCurrentDictionary() != nil else {
        workspaceFixtureEvent("environment.unavailable", ["reason": "No WindowServer session; skip is not desktop acceptance"])
        throw XCTSkip("Real NSWorkspace integration requires a macOS graphical session; not acceptance proof")
    }
}

@MainActor
extension XCTestCase {
    func makeWorkspaceForwardingFixture(showsWindows: Bool) async throws -> WorkspaceForwardingFixture {
        let fixture = try await WorkspaceForwardingFixture(showsWindows: showsWindows)
        addTeardownBlock { try await fixture.cleanup() }
        return fixture
    }

    func openWorkspaceFixture(_ url: URL, arguments: [String], newInstance: Bool) async throws -> Result<NSRunningApplication?, NSError> {
        let completed = expectation(description: "Real NSWorkspace callback")
        completed.assertForOverFulfill = true
        var result: Result<NSRunningApplication?, NSError>?
        var callbackCount = 0
        NSWorkspaceOpener().openApplication(at: url, arguments: arguments, createsNewApplicationInstance: newInstance) { reply in
            XCTAssertTrue(Thread.isMainThread, "NSWorkspace callback must reach the main actor")
            callbackCount += 1
            result = reply
            switch reply {
            case let .success(application):
                workspaceFixtureEvent("callback", ["success": true, "pid": application?.processIdentifier ?? 0, "newInstance": newInstance])
            case let .failure(error):
                workspaceFixtureEvent("callback", ["success": false, "domain": error.domain, "code": error.code, "newInstance": newInstance])
            }
            completed.fulfill()
        }
        let wait = await XCTWaiter.fulfillment(of: [completed], timeout: 10)
        XCTAssertEqual(wait, .completed, "Real NSWorkspace callback did not finish")
        XCTAssertEqual(callbackCount, 1)
        return try XCTUnwrap(result)
    }
}

@MainActor
final class WorkspaceForwardingFixture {
    struct Record: Decodable {
        let processIdentifier: pid_t
        let launchID: String
        let bundleIdentifier: String
        let arguments: [String]
    }

    let bundleIdentifier: String
    let appURL: URL
    private let root: URL
    private var launchPIDs: Set<pid_t> = []
    private var stoppedPIDs: [pid_t] = []

    fileprivate init(showsWindows: Bool) async throws {
        try requireDesktopSession()
        let tools = try WorkspaceFixtureTools.prepared.get()
        let identity = UUID().uuidString.lowercased()
        bundleIdentifier = "test.eligo.nsworkspace.\(identity)"
        root = WorkspaceFixtureTools.temporaryDirectory.appendingPathComponent("EligoWorkspaceFixture-\(identity)", isDirectory: true)
        appURL = root.appendingPathComponent("Workspace Forwarding Fixture.app", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let ownership: [String: String] = ["bundleID": bundleIdentifier, "app": appURL.path, "root": root.path]
            try JSONSerialization.data(withJSONObject: ownership, options: [.sortedKeys])
                .write(to: root.appendingPathComponent("ownership.json"), options: .atomic)
            workspaceFixtureEvent("fixture.owned", ownership)
            let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
            try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
            let plist: [String: Any] = [
                "CFBundleIdentifier": bundleIdentifier, "CFBundleName": "Workspace Forwarding Fixture",
                "CFBundlePackageType": "APPL", "CFBundleExecutable": "TestExecutable",
                "LSUIElement": !showsWindows, "LSMultipleInstancesProhibited": false, "CFBundleVersion": "1"
            ]
            let info = contents.appendingPathComponent("Info.plist")
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: info)
            let actual = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: info), format: nil) as? [String: Any])
            let noHandlers = actual["CFBundleURLTypes"] == nil && actual["CFBundleDocumentTypes"] == nil
            guard noHandlers else { throw WorkspaceFixtureError.operation("Fixture must not declare URL or document handlers") }
            try FileManager.default.createDirectory(at: root.appendingPathComponent("records"), withIntermediateDirectories: true)
            let executable = contents.appendingPathComponent("MacOS/TestExecutable")
            try tools.executable.write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            try WorkspaceFixtureTools.run(tools.codesign, ["--force", "--sign", "-", appURL.path])
            try WorkspaceFixtureTools.run("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister", ["-f", appURL.path])
            guard try registrationPaths().contains(appURL.resolvingSymlinksInPath().path) else {
                throw WorkspaceFixtureError.operation("Fixture registration could not be read back")
            }
            workspaceFixtureEvent("fixture.created", ["bundleID": bundleIdentifier, "app": appURL.path, "declaresURLHandlers": !noHandlers])
        } catch {
            do { try await cleanup(phase: "initialization") }
            catch let cleanupError { throw WorkspaceFixtureError.operation("Initialization failed: \(error); cleanup failed: \(cleanupError)") }
            throw error
        }
    }

    func record(for application: NSRunningApplication) async throws -> Record {
        launchPIDs.insert(application.processIdentifier)
        let url = root.appendingPathComponent("records/\(application.processIdentifier).json")
        guard try await waitUntil(timeout: 5, { FileManager.default.fileExists(atPath: url.path) }) else {
            throw WorkspaceFixtureError.operation("Fixture did not produce a launch record for PID \(application.processIdentifier)")
        }
        return try JSONDecoder().decode(Record.self, from: Data(contentsOf: url))
    }

    func receivedURLs(for application: NSRunningApplication, count: Int = 1) async throws -> [URL] {
        let url = root.appendingPathComponent("records/\(application.processIdentifier)-urls.json")
        guard try await waitUntil(timeout: 5, {
            guard FileManager.default.fileExists(atPath: url.path) else { return false }
            return try JSONDecoder().decode([URL].self, from: Data(contentsOf: url)).count >= count
        }) else {
            throw WorkspaceFixtureError.operation("Fixture did not receive the URL for PID \(application.processIdentifier)")
        }
        return try JSONDecoder().decode([URL].self, from: Data(contentsOf: url))
    }

    fileprivate func prepareForReuse() async throws {
        // One test runs three launch scenarios before XCTest calls tearDown.
        try await stopApplications()
        let records = root.appendingPathComponent("records")
        for file in try FileManager.default.contentsOfDirectory(at: records, includingPropertiesForKeys: nil) {
            try FileManager.default.removeItem(at: file)
        }
    }

    fileprivate func stopApplications() async throws {
        let applications = runningApplications
        launchPIDs.formUnion(applications.map(\.processIdentifier))
        guard !launchPIDs.isEmpty else { return }
        for application in applications { application.terminate() }
        if try await !waitUntil(timeout: 2, { self.runningApplications.isEmpty }) {
            for application in runningApplications { application.forceTerminate() }
        }
        let stopped = try await waitUntil(timeout: 3) { self.runningApplications.isEmpty }
        let pidsGone = try await waitUntil(timeout: 3) { self.launchPIDs.allSatisfy { !workspaceProcessExists($0) } }
        guard stopped, pidsGone else { throw WorkspaceFixtureError.operation("Fixture processes did not exit") }
        workspaceFixtureEvent("fixture.stopped", ["bundleID": bundleIdentifier, "pids": launchPIDs.sorted()])
        stoppedPIDs.append(contentsOf: launchPIDs.sorted())
        launchPIDs.removeAll()
    }

    fileprivate func cleanup(phase: String = "teardown") async throws {
        do {
            try await stopApplications()
        } catch {
            // Unregister the app even when its running process still needs the files.
            do { try unregister(phase: phase) }
            catch let cleanupError {
                throw WorkspaceFixtureError.operation("Stopping failed: \(error); cleanup failed: \(cleanupError)")
            }
            throw error
        }
        try unregister(phase: phase)
    }

    fileprivate func unregister(phase: String = "teardown") throws {
        let processIdentifiers = stoppedPIDs + launchPIDs.sorted()
        let stopped = runningApplications.isEmpty
        let pidsGone = processIdentifiers.allSatisfy { !workspaceProcessExists($0) }
        // Registry I/O must not prevent stopping an already identified fixture.
        let registrationBefore = try registrationPaths()
        if registrationBefore.contains(where: { $0 != appURL.resolvingSymlinksInPath().path }) {
            throw WorkspaceFixtureError.operation("Refusing to unregister an unexpected application path")
        }
        let unregisterAttempted = !registrationBefore.isEmpty
        var cleanupError: Error?
        var unregisterExitZero: Any = NSNull()
        if unregisterAttempted {
            do {
                try WorkspaceFixtureTools.run("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister", ["-u", appURL.path])
                unregisterExitZero = true
            } catch { cleanupError = error; unregisterExitZero = false }
        }
        let registrationAfter = try registrationPaths()
        let registrationRemoved = registrationAfter.isEmpty
        if stopped && pidsGone && registrationRemoved && cleanupError == nil {
            do { try FileManager.default.removeItem(at: root) }
            catch { cleanupError = error }
        }
        let removed = !FileManager.default.fileExists(atPath: root.path)
        workspaceFixtureEvent("fixture.cleanup", [
            "bundleID": bundleIdentifier, "pids": processIdentifiers, "phase": phase,
            "registrationPresentBefore": !registrationBefore.isEmpty,
            "registeredPathsBefore": registrationBefore, "registeredPathsAfter": registrationAfter,
            "unregisterAttempted": unregisterAttempted,
            "unregisterExitZero": unregisterExitZero,
            "stopped": stopped, "pidsGone": pidsGone,
            "registrationRemoved": registrationRemoved, "removed": removed
        ])
        if let cleanupError { throw cleanupError }
        guard stopped, pidsGone, removed, registrationRemoved else { throw WorkspaceFixtureError.operation("Fixture cleanup did not finish") }
    }

    private func registrationPaths() throws -> [String] {
        // A full registry dump can take over 30 seconds on Intel CI runners.
        let dump = try WorkspaceFixtureTools.run(
            "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
            ["-dump"], timeout: 60
        )
        return try Self.registrationPaths(in: dump, for: bundleIdentifier)
    }

    static func registrationPaths(in dump: String, for bundleIdentifier: String) throws -> [String] {
        let blocks = dump.components(separatedBy: "\n--------------------------------------------------------------------------------\n")
        let lines = dump.components(separatedBy: "\n")
        guard blocks.count > 1, lines.contains(where: { $0.hasPrefix("identifier:") }), lines.contains(where: { $0.hasPrefix("path:") }) else {
            throw WorkspaceFixtureError.operation("Unrecognized LaunchServices registry output")
        }
        return try blocks.compactMap { block in
            let lines = block.components(separatedBy: "\n")
            guard lines.contains(where: { $0.hasPrefix("identifier:") && $0.dropFirst("identifier:".count).trimmingCharacters(in: .whitespaces) == bundleIdentifier }) else { return nil }
            guard let line = lines.first(where: { $0.hasPrefix("path:") }) else {
                throw WorkspaceFixtureError.operation("Fixture registry record has no path")
            }
            let path = line.dropFirst("path:".count).trimmingCharacters(in: .whitespaces).components(separatedBy: " (0x")[0]
            guard !path.isEmpty else { throw WorkspaceFixtureError.operation("Fixture registry path is empty") }
            return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        }
    }

    private var runningApplications: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).filter {
            $0.bundleURL?.resolvingSymlinksInPath() == appURL.resolvingSymlinksInPath()
        }
    }
}

private enum WorkspaceFixtureError: Error {
    case operation(String)
    case commandFailed(Int32, String)
    case toolTimedOut(pid: pid_t, command: [String], timeout: TimeInterval)
}

@MainActor
private struct WorkspaceFixtureTools {
    let executable: Data
    let codesign: String

    static let temporaryDirectory = ProcessInfo.processInfo.environment["WORKSPACE_FIXTURE_DIRECTORY"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory

    // Both test classes share one build result, including failures. Each app still signs its own copy.
    static let prepared: Result<WorkspaceFixtureTools, Error> = Result {
        let (swiftc, codesign) = try discover()
        let source = try XCTUnwrap(Bundle.module.url(forResource: "NSWorkspaceFixture", withExtension: "swift", subdirectory: "Fixtures"))
        let build = temporaryDirectory.appendingPathComponent("EligoWorkspaceBuild-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: build) }
            catch { XCTFail("Could not remove fixture build directory: \(error)") }
        }
        let executable = build.appendingPathComponent("TestExecutable")
        try run(swiftc, [
            "-parse-as-library", "-swift-version", "6", "-module-cache-path", build.appendingPathComponent("module-cache").path,
            source.path, "-o", executable.path
        ], timeout: 90)
        return try WorkspaceFixtureTools(executable: Data(contentsOf: executable), codesign: codesign)
    }

    private static func discover() throws -> (swiftc: String, codesign: String) {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/xcrun") else {
            throw XCTSkip("NSWorkspace fixture requires xcrun; ordinary Swift tests remain available")
        }
        do {
            let swiftc = try run("/usr/bin/xcrun", ["--find", "swiftc"]).trimmingCharacters(in: .whitespacesAndNewlines)
            let codesign = try run("/usr/bin/xcrun", ["--find", "codesign"]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard FileManager.default.isExecutableFile(atPath: swiftc), FileManager.default.isExecutableFile(atPath: codesign) else {
                throw XCTSkip("NSWorkspace fixture compiler/signing tools unavailable; not desktop acceptance")
            }
            return (swiftc, codesign)
        } catch WorkspaceFixtureError.commandFailed(_, let output) {
            workspaceFixtureEvent("environment.toolsUnavailable", ["reason": output])
            throw XCTSkip("NSWorkspace fixture compiler/signing tools unavailable; not desktop acceptance")
        }
    }

    @discardableResult
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 30) throws -> String {
        let outputURL = temporaryDirectory.appendingPathComponent("EligoWorkspaceTool-\(UUID().uuidString).log")
        try Data().write(to: outputURL)
        defer {
            do { try FileManager.default.removeItem(at: outputURL) }
            catch { XCTFail("Could not remove fixture tool output: \(error)") }
        }
        let output = try FileHandle(forWritingTo: outputURL)
        defer {
            do { try output.close() }
            catch { XCTFail("Could not close fixture tool output: \(error)") }
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        let start = ProcessInfo.processInfo.systemUptime
        try process.run()
        let spawned = ProcessInfo.processInfo.systemUptime
        let pid = process.processIdentifier
        let group = getpgid(pid)
        let timedOut = exited.wait(timeout: .now() + timeout) == .timedOut
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        defer {
            workspaceFixtureEvent("tool.finished", [
                "command": [URL(fileURLWithPath: executable).lastPathComponent] + arguments.prefix(2),
                "pid": pid, "spawnSeconds": spawned - start, "elapsedSeconds": elapsed,
                "timeoutSeconds": timeout, "timedOut": timedOut
            ])
        }
        if timedOut {
            // Foundation gives Process its own group; never signal the test host's group.
            if group == pid { kill(-pid, SIGTERM) }
            else if process.isRunning { process.terminate() }
            let terminated = exited.wait(timeout: .now() + 1)
            if group == pid && workspaceProcessGroupExists(pid) { kill(-pid, SIGKILL) }
            if terminated == .timedOut {
                if process.isRunning { kill(pid, SIGKILL) }
                guard exited.wait(timeout: .now() + 2) == .success else {
                    throw WorkspaceFixtureError.operation("Fixture tool could not be reaped after timeout")
                }
            }
            guard group == pid else { throw WorkspaceFixtureError.operation("Fixture tool did not have its own process group") }
            let deadline = Date().addingTimeInterval(1)
            while workspaceProcessGroupExists(pid), Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
            guard !workspaceProcessGroupExists(pid) else { throw WorkspaceFixtureError.operation("Fixture tool child group did not exit") }
            throw WorkspaceFixtureError.toolTimedOut(pid: pid, command: [executable] + arguments, timeout: timeout)
        }
        let text = String(decoding: try Data(contentsOf: outputURL), as: UTF8.self)
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw WorkspaceFixtureError.commandFailed(process.terminationStatus, text)
        }
        return text
    }
}

private func workspaceProcessExists(_ pid: pid_t) -> Bool {
    kill(pid, 0) == 0 || errno != ESRCH
}

private func workspaceProcessGroupExists(_ group: pid_t) -> Bool {
    kill(-group, 0) == 0 || errno != ESRCH
}

@MainActor
func waitUntil(timeout: TimeInterval, _ condition: () throws -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
    while try !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
    return try condition()
}

@MainActor
private func workspaceFixtureEvent(_ event: String, _ fields: [String: Any]) {
    do {
        let data = try JSONSerialization.data(withJSONObject: ["event": event, "fields": fields], options: [.sortedKeys])
        FileHandle.standardOutput.write(Data(("WORKSPACE_FIXTURE_EVENT " + String(decoding: data, as: UTF8.self) + "\n").utf8))
    } catch { XCTFail("Could not serialize fixture evidence: \(error)") }
}
