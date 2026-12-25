import AppKit
import Darwin
import Foundation
import XCTest
@testable import Eligo

@MainActor
final class BrowserLauncherTests: XCTestCase {
    func testAdapterResultWinsWhenItConsumesTheTokenBeforeTheTimer() {
        let gecko = RecordingGeckoPrivateLauncher(results: [true])
        gecko.beforeReply = { Thread.sleep(forTimeInterval: 0.1) }
        let browser = makeBrowser(name: "Firefox", bundleIdentifier: "org.mozilla.firefox")
        let launcher = BrowserLauncher(geckoPrivateLauncher: gecko, launchTimeout: 0.03)
        var outcomes: [LaunchOutcome] = []
        launcher.open(URL(string: "https://example.com/late")!, in: OpenDestination(browser: browser, mode: .privateBrowsing)) {
            outcomes.append($0)
        }
        XCTAssertEqual(outcomes, [.accepted(LaunchTargetInfo(bundleIdentifier: browser.id, isColdLaunch: true))])
        XCTAssertEqual(gecko.requests.count, 1)
    }

    func testWorkspaceDeadlineConsumesOnlyItsOwnLaunchToken() throws {
        let clock = ActivationTestClock()
        var callbacks: [WorkspaceCompletion] = []
        let workspace = NSWorkspaceOpener(openURLRequest: { _, _, _, completion in
            XCTAssertTrue(clock.scheduled.contains { !clock.cancelled.contains($0.id) })
            callbacks.append(completion)
        })
        let launcher = BrowserLauncher(workspace: workspace, launchTimeout: 4, schedule: clock.schedule)
        let destination = OpenDestination(browser: makeBrowser(name: "Test", bundleIdentifier: "test.browser"), mode: .normal)
        let url = try XCTUnwrap(URL(string: "https://example.com/"))
        var first: [LaunchOutcome] = []
        var second: [LaunchOutcome] = []
        launcher.open(url, in: destination) { first.append($0) }
        clock.advance(to: 4)
        XCTAssertEqual(first, [.deliveryUnknown(.workspaceCallbackTimedOut)])
        launcher.open(url, in: destination) { second.append($0) }
        callbacks[0](.success(.current))
        XCTAssertTrue(second.isEmpty)
        callbacks[1](.success(.current))
        guard case let .accepted(target) = second.first else { return XCTFail("Expected immediate acceptance") }
        XCTAssertEqual(target.application, .current)
        XCTAssertEqual(target.pid, NSRunningApplication.current.processIdentifier)
        XCTAssertTrue(clock.scheduled.allSatisfy { clock.cancelled.contains($0.id) })
        clock.advance(to: 20)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(second.count, 1)
        XCTAssertEqual(callbacks.count, 2)
        var third: [LaunchOutcome] = []
        launcher.open(url, in: destination) { third.append($0) }
        clock.now += 4  // The callback executes at the deadline before the timer gets the main actor.
        callbacks[2](.success(.current))
        clock.advanceAfterMainThreadBlock(to: clock.now)
        XCTAssertEqual(third, [.accepted(LaunchTargetInfo(application: .current, bundleIdentifier: destination.browser.id, isColdLaunch: true))])
    }

    func testExpiredWorkspaceCallbackReleasesItsCompletionWhileTheAdapterStillHoldsItsReply() {
        let clock = ActivationTestClock()
        var late: WorkspaceCompletion?
        let workspace = NSWorkspaceOpener(openURLRequest: { _, _, _, reply in late = reply })
        let launcher = BrowserLauncher(workspace: workspace, schedule: clock.schedule)
        let destination = OpenDestination(browser: makeBrowser(name: "Browser", bundleIdentifier: "test.browser"), mode: .normal)
        weak var retainedByCompletion: NSObject?
        do {
            let owner = NSObject()
            retainedByCompletion = owner
            launcher.open(URL(string: "https://example.com")!, in: destination) { [owner] _ in withExtendedLifetime(owner) {} }
        }
        XCTAssertNotNil(retainedByCompletion)
        clock.advance(to: 4)
        XCTAssertNil(retainedByCompletion)
        XCTAssertNotNil(late)
        late?(.success(.current))
    }

    func testNormalDestinationUsesURLOpeningRequest() {
        let workspace = RecordingWorkspace(results: [true])
        let browser = makeBrowser(name: "Safari", bundleIdentifier: "com.apple.Safari")
        let url = URL(string: "https://example.com")!
        var result: LaunchOutcome?
        BrowserLauncher(workspace: workspace, runningApplications: { _ in [] }).open(
            url, in: OpenDestination(browser: browser, mode: .normal)
        ) { result = $0 }
        XCTAssertEqual(workspace.urlRequests.count, 1)
        XCTAssertEqual(workspace.urlRequests.first?.0, [url])
        XCTAssertEqual(workspace.urlRequests.first?.1, browser.appURL)
        XCTAssertTrue(workspace.applicationRequests.isEmpty)
        XCTAssertEqual(result, .accepted(LaunchTargetInfo(bundleIdentifier: browser.id, isColdLaunch: true, discoveryURL: browser.appURL)))
    }

    func testNormalURLRequestsForegroundWithoutChangingURLOrFailureResult() throws {
        let browser = makeBrowser(name: "Firefox Nightly", bundleIdentifier: "org.mozilla.nightly")
        for string in ["https://example.com/a%20b?q=one%26two#fragment", "file:///tmp/a%20b.html"] {
            let url = try XCTUnwrap(URL(string: string))
            for succeeds in [true, false] {
                var requests = 0
                let workspace = NSWorkspaceOpener(openURLRequest: { urls, applicationURL, configuration, completion in
                    requests += 1
                    XCTAssertEqual(urls, [url])
                    XCTAssertEqual(urls.first?.absoluteString, url.absoluteString)
                    XCTAssertEqual(applicationURL, browser.appURL)
                    XCTAssertTrue(configuration.activates)
                    XCTAssertFalse(configuration.createsNewApplicationInstance)
                    XCTAssertFalse(configuration.addsToRecentItems)
                    XCTAssertFalse(configuration.promptsUserIfNeeded)
                    completion(succeeds ? .success(.current) : .failure(NSError(domain: NSOSStatusErrorDomain, code: -10814)))
                })
                var results: [LaunchOutcome] = []
                BrowserLauncher(workspace: workspace, runningApplications: { _ in [] }).open(
                    url, in: OpenDestination(browser: browser, mode: .normal)
                ) { results.append($0) }
                XCTAssertEqual(requests, 1)
                XCTAssertEqual(results, succeeds ? [.accepted(LaunchTargetInfo(application: .current, bundleIdentifier: browser.id, isColdLaunch: true))]
                               : [.failedBeforeDelivery(.launchServicesRejected(domain: NSOSStatusErrorDomain, code: -10814))])
            }
        }
    }

    func testNormalForegroundDeliveryDoesNotWaitForAnActivationEvent() {
        let browser = makeBrowser(name: "Firefox Nightly", bundleIdentifier: "org.mozilla.nightly")
        for warm in [true, false] {
            let clock = ActivationTestClock()
            var results: [LaunchOutcome] = []
            let workspace = RecordingWorkspace(results: [true])
            let launcher = BrowserLauncher(workspace: workspace, schedule: clock.schedule, runningApplications: { _ in warm ? [.current] : [] })
            launcher.open(URL(string: "https://example.com/foreground")!, in: OpenDestination(browser: browser, mode: .normal)) { results.append($0) }
            XCTAssertEqual(results, [.accepted(LaunchTargetInfo(bundleIdentifier: browser.id,
                                                               isColdLaunch: !warm, discoveryURL: browser.appURL))])
            clock.advance(to: 20)
            XCTAssertEqual(results.count, 1)
            XCTAssertEqual(workspace.urlRequests.count, 1)
        }
    }

    func testPrivateArgumentsPreserveLocalHTMLFileURL() {
        let file = URL(fileURLWithPath: "/tmp/--原型 #1 100%.HTML")
        let workspace = RecordingWorkspace(results: [true])
        let gecko = RecordingGeckoPrivateLauncher(results: [true, true])
        let launcher = BrowserLauncher(workspace: workspace, geckoPrivateLauncher: gecko)
        for id in ["com.google.Chrome", "org.mozilla.firefox", "app.zen-browser.zen"] {
            let browser = makeBrowser(name: "Browser", bundleIdentifier: id)
            var result: LaunchOutcome?
            launcher.open(file, in: OpenDestination(browser: browser, mode: .privateBrowsing)) { result = $0 }
            guard case .accepted = result else { return XCTFail("Expected request acceptance for \(id)") }
        }
        XCTAssertTrue(workspace.urlRequests.isEmpty)
        XCTAssertEqual(workspace.applicationRequests.map { $0.1 }, [["--incognito", "--", file.absoluteString]])
        XCTAssertEqual(gecko.requests.map { $0.2 }, [["-private-window", file.absoluteString], ["--private-window", file.absoluteString]])
    }

    func testPrivateArgumentsRejectUnsupportedURLsBeforeAnyAdapterRuns() {
        for id in ["com.google.Chrome", "org.mozilla.firefox"] {
            let workspace = RecordingWorkspace(results: [true])
            let gecko = RecordingGeckoPrivateLauncher(results: [true])
            let launcher = BrowserLauncher(workspace: workspace, geckoPrivateLauncher: gecko)
            for string in ["--switch", "file:///tmp/a.html.txt", "file://server/share/a.html", "file:relative.html", "mailto:user@example.com"] {
                let destination = OpenDestination(browser: makeBrowser(name: "Browser", bundleIdentifier: id), mode: .privateBrowsing)
                var result: LaunchOutcome?
                launcher.open(URL(string: string)!, in: destination) { result = $0 }
                XCTAssertEqual(result, .failedBeforeDelivery(.invalidURLFormat), string)
            }
            XCTAssertTrue(workspace.applicationRequests.isEmpty)
            XCTAssertTrue(workspace.urlRequests.isEmpty)
            XCTAssertTrue(gecko.requests.isEmpty)
        }
    }

    func testChromiumPrivateDestinationUsesIncognitoArgument() {
        assertPrivateLaunch(
            bundleIdentifier: "com.google.Chrome",
            expectedArguments: ["--incognito", "--", "https://example.com/private"],
            expectedCreatesNewApplicationInstance: true
        )
    }

    func testHeliumPrivateDestinationUsesIncognitoArgument() {
        assertPrivateLaunch(
            bundleIdentifier: "net.imput.helium",
            expectedArguments: ["--incognito", "--", "https://example.com/private"],
            expectedCreatesNewApplicationInstance: true
        )
    }

    func testDiaPrivateDestinationIsUnavailable() {
        let workspace = RecordingWorkspace(results: [true])
        let dia = makeBrowser(name: "Dia", bundleIdentifier: "company.thebrowser.dia")
        var result: LaunchOutcome?

        BrowserLauncher(workspace: workspace).open(
            URL(string: "https://example.com/private")!,
            in: OpenDestination(browser: dia, mode: .privateBrowsing)
        ) { result = $0 }

        XCTAssertTrue(workspace.urlRequests.isEmpty)
        XCTAssertTrue(workspace.applicationRequests.isEmpty)
        XCTAssertEqual(result, .failedBeforeDelivery(.destinationUnavailable))
    }

    func testChromiumPrivateLaunchForcesNewApplicationInstance() {
        let workspace = RecordingWorkspace(results: [true])
        let chrome = makeBrowser(name: "Google Chrome", bundleIdentifier: "com.google.Chrome")
        var result: LaunchOutcome?

        BrowserLauncher(workspace: workspace).open(
            URL(string: "https://example.com/private")!,
            in: OpenDestination(browser: chrome, mode: .privateBrowsing)
        ) { result = $0 }

        XCTAssertEqual(workspace.applicationRequests.count, 1)
        XCTAssertEqual(workspace.applicationRequests.first?.2, true)
        guard case .accepted = result else { return XCTFail("Expected request acceptance") }
    }

    func testWarmChromiumNilReplyDoesNotBindThePrelaunchInstance() throws {
        let workspace = RecordingWorkspace(results: [true])
        let chrome = makeBrowser(name: "Google Chrome", bundleIdentifier: "com.google.Chrome")
        var outcome: LaunchOutcome?
        BrowserLauncher(workspace: workspace, runningApplications: { _ in [.current] }).open(
            URL(string: "https://example.com/private")!, in: OpenDestination(browser: chrome, mode: .privateBrowsing)
        ) { outcome = $0 }
        guard case let .accepted(target) = outcome else { return XCTFail("Expected acceptance without identity") }
        XCTAssertNil(target.application)
        XCTAssertNil(target.pid)
        XCTAssertFalse(target.isColdLaunch)
        XCTAssertEqual(target.forwardingRecipients.map(\.processIdentifier), [NSRunningApplication.current.processIdentifier])
        XCTAssertEqual(target.excludedDiscoveryPIDs, [NSRunningApplication.current.processIdentifier])
        XCTAssertEqual(target.discoveryURL, chrome.appURL.resolvingSymlinksInPath())
        XCTAssertEqual(workspace.applicationRequests.count, 1)
        XCTAssertTrue(try XCTUnwrap(workspace.applicationRequests.first?.2))

        let clock = ActivationTestClock()
        let system = ControlledActivationSystem()
        let activator = NSRunningApplicationActivator(system: system, now: { clock.now }, schedule: clock.schedule)
        var settlements: [ActivationSettlement] = []
        activator.activate(target, token: ActivationToken()) { settlements.append($0) }
        system.emit(.activated(bundleIdentifier: chrome.id, processIdentifier: NSRunningApplication.current.processIdentifier))
        XCTAssertTrue(settlements.isEmpty)
        XCTAssertTrue(system.yieldedProcessIdentifiers.isEmpty)
        let recipient = ControlledActivationApplication(processIdentifier: 42)
        system.application = recipient
        system.emit(.changed)
        XCTAssertEqual(system.yieldedProcessIdentifiers, [42])
        system.emit(.activated(bundleIdentifier: chrome.id, processIdentifier: 42))
        XCTAssertEqual(settlements, [.activated])
    }

    func testWorkspaceErrorsKeepPredeliveryRejectionsDistinctFromUnknownDelivery() {
        let errors = [
            NSError(domain: NSOSStatusErrorDomain, code: Int(kLSApplicationNotFoundErr)),
            NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError),
            NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)),
            NSError(domain: NSOSStatusErrorDomain, code: -1712),
            NSError(domain: "test.unfamiliar.system", code: 91)
        ]
        let browser = makeBrowser(name: "Test", bundleIdentifier: "test.browser")
        for (index, error) in errors.enumerated() {
            let clock = ActivationTestClock()
            var requests = 0
            let workspace = NSWorkspaceOpener(openURLRequest: { _, _, _, reply in
                requests += 1
                clock.now = 5
                reply(.failure(error))
            })
            var outcomes: [LaunchOutcome] = []
            BrowserLauncher(workspace: workspace, schedule: clock.schedule).open(
                URL(string: "https://example.com")!, in: OpenDestination(browser: browser, mode: .normal)
            ) { outcomes.append($0) }
            clock.advanceAfterMainThreadBlock(to: 5)
            XCTAssertEqual(outcomes, index < 3
                ? [.failedBeforeDelivery(.launchServicesRejected(domain: error.domain, code: error.code))]
                : [.deliveryUnknown(.workspaceError(domain: error.domain, code: error.code))])
            XCTAssertEqual(requests, 1)
        }
    }

    func testFirefoxPrivateDestinationUsesPrivateWindowArgument() {
        let workspace = RecordingWorkspace(results: [true])
        let gecko = RecordingGeckoPrivateLauncher(results: [true])
        let browser = makeBrowser(name: "Firefox", bundleIdentifier: "org.mozilla.firefox")
        let url = URL(string: "https://example.com/private")!
        var result: LaunchOutcome?

        BrowserLauncher(workspace: workspace, geckoPrivateLauncher: gecko).open(
            url,
            in: OpenDestination(browser: browser, mode: .privateBrowsing)
        ) { result = $0 }

        XCTAssertTrue(workspace.urlRequests.isEmpty)
        XCTAssertTrue(workspace.applicationRequests.isEmpty)
        XCTAssertEqual(gecko.requests.count, 1)
        XCTAssertEqual(gecko.requests.first?.0, browser.appURL)
        XCTAssertEqual(gecko.requests.first?.1, browser.bundleIdentifier)
        XCTAssertEqual(gecko.requests.first?.2, ["-private-window", url.absoluteString])
        guard case .accepted = result else { return XCTFail("Expected request acceptance") }
    }

    func testZenPrivateDestinationUsesZenPrivateWindowArgument() {
        let workspace = RecordingWorkspace(results: [true])
        let gecko = RecordingGeckoPrivateLauncher(results: [true, true])
        let url = URL(string: "https://example.com/private")!

        for bundleIdentifier in ["app.zen-browser.zen", "org.mozilla.zen"] {
            let browser = makeBrowser(name: "Zen Browser", bundleIdentifier: bundleIdentifier)
            var result: LaunchOutcome?

            BrowserLauncher(
                workspace: workspace,
                geckoPrivateLauncher: gecko
            ).open(
                url,
                in: OpenDestination(browser: browser, mode: .privateBrowsing)
            ) { result = $0 }

            guard case .accepted = result else { return XCTFail("Expected request acceptance") }
        }

        XCTAssertTrue(workspace.urlRequests.isEmpty)
        XCTAssertEqual(gecko.requests.map { $0.1 }, ["app.zen-browser.zen", "org.mozilla.zen"])
        XCTAssertEqual(
            gecko.requests.map { $0.2 },
            [["--private-window", url.absoluteString], ["--private-window", url.absoluteString]]
        )

    }

    func testZenPrivateFailureDoesNotOpenNormally() {
        let workspace = RecordingWorkspace(results: [true])
        let gecko = RecordingGeckoPrivateLauncher(results: [false])
        let browser = makeBrowser(name: "Zen Browser", bundleIdentifier: "org.mozilla.zen")
        var result: LaunchOutcome?

        BrowserLauncher(
            workspace: workspace,
            geckoPrivateLauncher: gecko
        ).open(
            URL(string: "https://example.com/private")!,
            in: OpenDestination(browser: browser, mode: .privateBrowsing)
        ) { result = $0 }

        XCTAssertTrue(workspace.urlRequests.isEmpty)
        XCTAssertTrue(workspace.applicationRequests.isEmpty)
        XCTAssertEqual(gecko.requests.count, 1)

        XCTAssertEqual(result, .failedBeforeDelivery(.destinationUnavailable))
    }

    func testFirefoxPrivateProcessWaitsForRunningFirefoxForwarder() {
        let processExecutor = RecordingProcessExecutor(results: [true])
        var running: [NSRunningApplication] = [.current]
        let launcher = GeckoPrivateProcessLauncher(
            processExecutor: processExecutor,
            runningApplications: { bundleIdentifier in
                bundleIdentifier == "org.mozilla.nightly" ? running : []
            },
            executableResolver: { applicationURL in
                applicationURL.appending(path: "Contents/MacOS/firefox", directoryHint: .notDirectory)
            }
        )
        let applicationURL = URL(fileURLWithPath: "/Applications/Firefox Nightly.app", isDirectory: true)
        let arguments = ["-private-window", "https://example.com/private"]
        var result: LaunchOutcome?

        launcher.openPrivateWindow(
            at: applicationURL,
            bundleIdentifier: "org.mozilla.nightly",
            arguments: arguments, timeout: 4
        ) { result = $0 }

        XCTAssertEqual(
            processExecutor.requests.first?.0,
            applicationURL.appending(path: "Contents/MacOS/firefox", directoryHint: .notDirectory)
        )
        XCTAssertEqual(processExecutor.requests.first?.1, arguments)
        XCTAssertEqual(processExecutor.requests.first?.2, true)
        XCTAssertEqual(processExecutor.requests.first?.3, 4)
        XCTAssertEqual(processExecutor.shouldTerminateOnTimeout.count, 1)
        XCTAssertTrue(processExecutor.shouldTerminateOnTimeout[0](303))
        XCTAssertFalse(processExecutor.shouldTerminateOnTimeout[0](NSRunningApplication.current.processIdentifier))
        running = []
        XCTAssertFalse(processExecutor.shouldTerminateOnTimeout[0](303))
        guard case let .accepted(target) = result else { return XCTFail("Expected acceptance") }
        XCTAssertFalse(target.isColdLaunch)
        XCTAssertEqual(target.application, .current)
        XCTAssertEqual(target.pid, NSRunningApplication.current.processIdentifier)
        XCTAssertNil(target.coldLaunchObservation)
    }

    func testFirefoxPrivateProcessDoesNotWaitWhenFirefoxIsStopped() {
        let processExecutor = RecordingProcessExecutor(results: [true])
        let launcher = GeckoPrivateProcessLauncher(
            processExecutor: processExecutor,
            runningApplications: { _ in [] },
            executableResolver: { applicationURL in
                applicationURL.appending(path: "Contents/MacOS/firefox", directoryHint: .notDirectory)
            }
        )
        var result: LaunchOutcome?

        launcher.openPrivateWindow(
            at: URL(fileURLWithPath: "/Applications/Firefox.app", isDirectory: true),
            bundleIdentifier: "org.mozilla.firefox",
            arguments: ["-private-window", "https://example.com/private"], timeout: 4
        ) { result = $0 }

        XCTAssertEqual(processExecutor.requests.first?.2, false)
        XCTAssertNil(processExecutor.requests.first?.3)
        guard case let .accepted(target) = result else { return XCTFail("Expected acceptance") }
        XCTAssertTrue(target.isColdLaunch)
        XCTAssertNil(target.application)
        XCTAssertEqual(target.pid, 123)
        XCTAssertNotNil(target.coldLaunchObservation)
    }

    func testZenPrivateProcessWaitsForRunningForwarderForBothBundleIdentifiers() {
        let processExecutor = RecordingProcessExecutor(results: [true, true])
        let launcher = GeckoPrivateProcessLauncher(
            processExecutor: processExecutor,
            runningApplications: { _ in [.current] },
            executableResolver: { applicationURL in
                applicationURL.appending(path: "Contents/MacOS/zen", directoryHint: .notDirectory)
            }
        )
        let applicationURL = URL(fileURLWithPath: "/Applications/Zen Browser.app", isDirectory: true)
        let arguments = ["--private-window", "https://example.com/private"]
        var result: LaunchOutcome?

        for bundleIdentifier in ["app.zen-browser.zen", "org.mozilla.zen"] {
            launcher.openPrivateWindow(
                at: applicationURL,
                bundleIdentifier: bundleIdentifier,
                arguments: arguments, timeout: 4
            ) { result = $0 }

            guard case let .accepted(target) = result else { return XCTFail("Expected acceptance") }
            XCTAssertFalse(target.isColdLaunch)
            XCTAssertEqual(target.application, .current)
            XCTAssertEqual(target.pid, NSRunningApplication.current.processIdentifier)
            XCTAssertNil(target.coldLaunchObservation)
        }

        XCTAssertEqual(processExecutor.requests.count, 2)
        XCTAssertEqual(
            processExecutor.requests.map { $0.0 },
            [
                applicationURL.appending(path: "Contents/MacOS/zen", directoryHint: .notDirectory),
                applicationURL.appending(path: "Contents/MacOS/zen", directoryHint: .notDirectory)
            ]
        )
        XCTAssertEqual(processExecutor.requests.map { $0.1 }, [arguments, arguments])
        XCTAssertEqual(processExecutor.requests.map { $0.2 }, [true, true])
        XCTAssertEqual(processExecutor.requests.map { $0.3 }, [4, 4])
    }

    func testGeckoPrivateProcessUsesDefaultBundleExecutableResolver() {
        let processExecutor = RecordingProcessExecutor(results: [true])
        let launcher = GeckoPrivateProcessLauncher(
            processExecutor: processExecutor,
            runningApplications: { _ in [] }
        )
        let applicationURL = Bundle(for: BrowserLauncherTests.self).bundleURL
        let expectedExecutableURL = Bundle(url: applicationURL)?.executableURL
        var result: LaunchOutcome?

        launcher.openPrivateWindow(
            at: applicationURL,
            bundleIdentifier: "org.mozilla.firefox",
            arguments: ["-private-window", "https://example.com/private"], timeout: 4
        ) { result = $0 }

        XCTAssertNotNil(expectedExecutableURL)
        XCTAssertEqual(processExecutor.requests.first?.0, expectedExecutableURL)
        guard case let .accepted(target) = result else { return XCTFail("Expected acceptance") }
        XCTAssertTrue(target.isColdLaunch)
        XCTAssertNil(target.application)
        XCTAssertEqual(target.pid, 123)
        XCTAssertNotNil(target.coldLaunchObservation)
    }

    func testGeckoPrivateProcessFailsWhenBundleExecutableCannotBeResolved() {
        let processExecutor = RecordingProcessExecutor(results: [true])
        let launcher = GeckoPrivateProcessLauncher(
            processExecutor: processExecutor,
            executableResolver: { _ in nil }
        )
        var result: LaunchOutcome?

        launcher.openPrivateWindow(
            at: URL(fileURLWithPath: "/Applications/Missing.app", isDirectory: true),
            bundleIdentifier: "org.mozilla.firefox",
            arguments: ["-private-window", "https://example.com/private"], timeout: 4
        ) { result = $0 }

        XCTAssertTrue(processExecutor.requests.isEmpty)
        XCTAssertEqual(result, .failedBeforeDelivery(.preDeliveryCheckFailed(detail: "Browser executable could not be resolved.")))
    }

    func testForwarderKeepsExitCodeSignalAndTimeoutDistinct() async throws {
        // Use the normal launch budget for exit reporting. Only the sleeping child should race a short deadline.
        let cases: [(command: String, timeout: TimeInterval, expected: UnknownDeliveryReason)] = [
            ("exit 23", 4, .processExitedUnconfirmed(exitCode: 23)),
            ("kill -TERM $$", 4, .processTerminatedBySignal(signal: SIGTERM)),
            ("exec /bin/sleep 30", 0.3, .forwardProcessTimedOut)
        ]
        for (command, timeout, expected) in cases {
            let launcher = GeckoPrivateProcessLauncher(runningApplications: { _ in [.current] }, executableResolver: { _ in URL(fileURLWithPath: "/bin/sh") })
            let outcome = await withCheckedContinuation { continuation in
                launcher.openPrivateWindow(at: URL(fileURLWithPath: "/tmp"), bundleIdentifier: "test.browser",
                                           arguments: ["-c", command], timeout: timeout) { continuation.resume(returning: $0) }
            }
            XCTAssertEqual(outcome, .deliveryUnknown(expected), "\(command) (timeout: \(timeout)s)")
        }
    }

    func testProcessExecutorReportsForwarderFailure() {
        let expectation = expectation(description: "process exits")
        var result: ProcessExecutionResult?
        let executor = ProcessExecutor()

        executor.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/false"),
            arguments: [],
            waitForTermination: true,
            terminationTimeout: 2,
            shouldTerminateOnTimeout: { _ in true }
        ) {
            result = $0
            expectation.fulfill()
        }

        wait(for: [expectation], timeout: 2)
        XCTAssertEqual(result, .terminated(.init(reason: .exit, status: 1)))
    }

    func testProcessExecutorLaunchFailureCompletesOnceAndAllowsNextRequest() {
        let failed = expectation(description: "missing executable fails")
        failed.assertForOverFulfill = true
        let recovered = expectation(description: "same executor completes the next request")
        recovered.assertForOverFulfill = true
        let timeoutSettled = expectation(description: "failed launch's original timeout has passed")
        let executor = ProcessExecutor()
        var failureResults: [ProcessExecutionResult] = []
        var recoveryResults: [ProcessExecutionResult] = []

        executor.run(
            executableURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("EligoMissingProcess-\(UUID().uuidString)/missing"),
            arguments: [],
            waitForTermination: true,
            terminationTimeout: 0.25,
            shouldTerminateOnTimeout: { _ in false }
        ) { result in
            MainActor.assertIsolated()
            XCTAssertTrue(Thread.isMainThread)
            failureResults.append(result)
            XCTAssertEqual(failureResults.count, 1, "Launch failure must complete exactly once")
            if failureResults.count == 1 { failed.fulfill() }
        }
        executor.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            arguments: [],
            waitForTermination: true,
            terminationTimeout: 2,
            shouldTerminateOnTimeout: { _ in true }
        ) { result in
            MainActor.assertIsolated()
            XCTAssertTrue(Thread.isMainThread)
            recoveryResults.append(result)
            XCTAssertEqual(recoveryResults.count, 1, "Recovery request must complete exactly once")
            if recoveryResults.count == 1 { recovered.fulfill() }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { timeoutSettled.fulfill() }
        wait(for: [failed, recovered, timeoutSettled], timeout: 3)
        XCTAssertEqual(failureResults, [.spawnFailed(errorCode: NSFileNoSuchFileError)])
        XCTAssertEqual(recoveryResults, [.terminated(.init(reason: .exit, status: 0))])
    }

    func testProcessExecutorNoWaitShortProcessCompletesOnce() {
        let completed = expectation(description: "short no-wait process starts")
        completed.assertForOverFulfill = true
        let exited = expectation(description: "short process exit is recorded")
        let executor = ProcessExecutor()
        var results: [ProcessExecutionResult] = []

        executor.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            arguments: [],
            waitForTermination: false,
            terminationTimeout: nil,
            shouldTerminateOnTimeout: { _ in false }
        ) { result in
            MainActor.assertIsolated()
            XCTAssertTrue(Thread.isMainThread)
            results.append(result)
            XCTAssertEqual(results.count, 1, "No-wait must complete exactly once")
            if results.count == 1 { completed.fulfill() }
            // A short-lived child can exit before the launch callback reaches the main actor.
            guard case let .started(_, observation) = result else { return }
            if observation.terminationRecord != nil {
                exited.fulfill()
            } else {
                observation.subscribe { _ in exited.fulfill() }
            }
        }

        wait(for: [completed, exited], timeout: 3)
        guard case let .started(pid, observation) = results.first else { return XCTFail("Expected child PID and observation") }
        observation.unsubscribe()
        XCTAssertGreaterThan(pid, 0)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(observation.terminationRecord, .init(reason: .exit, status: 0))
    }

    func testProcessExecutorNoWaitCompletesBeforeControlledProcessExits() throws {
        let fixture = try ControlledProcessFixture()
        // The watchdog also releases a child if a regression blocks inside run().
        let watchdog = fixture.scheduleReleaseWatchdog(after: 5)
        defer {
            watchdog.cancel()
            fixture.cleanup()
        }
        let completed = expectation(description: "no-wait completes while child is gated")
        completed.assertForOverFulfill = true
        let exitSettled = expectation(description: "released child's late events settle")
        let executor = ProcessExecutor()
        var results: [ProcessExecutionResult] = []

        executor.run(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", """
                set -eu
                printf '%s\\n' "$$" > "$1/pid"
                IFS= read -r -t 8 release <> "$1/release"
                printf 'released\\n' > "$1/exiting"
                exit 7
                """, "EligoControlledProcess", fixture.directory.path],
            waitForTermination: false,
            terminationTimeout: nil,
            shouldTerminateOnTimeout: { _ in false }
        ) { result in
            MainActor.assertIsolated()
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertTrue(fixture.waitUntilRunning(timeout: 2), "Child must still be running at completion")
            XCTAssertFalse(fixture.wasReleased, "Completion must precede even the watchdog's release")
            results.append(result)
            XCTAssertEqual(results.count, 1, "No-wait must complete exactly once")
            if results.count == 1 { completed.fulfill() }
        }

        wait(for: [completed], timeout: 2)
        XCTAssertTrue(fixture.waitUntilRunning(timeout: 2))
        XCTAssertFalse(fixture.wasReleased)
        guard case let .started(_, observation) = results.first else { return XCTFail("Expected cold spawn") }
        XCTAssertNil(observation.terminationRecord)
        XCTAssertTrue(fixture.release())
        XCTAssertTrue(fixture.waitUntilExited(timeout: 2), "Released child must exit within the cleanup bound")
        XCTAssertEqual(try String(contentsOf: fixture.directory.appendingPathComponent("exiting"), encoding: .utf8), "released\n")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exitSettled.fulfill() }
        wait(for: [exitSettled], timeout: 2)
        XCTAssertEqual(results.count, 1, "A later nonzero exit must not complete no-wait a second time")
        XCTAssertEqual(observation.terminationRecord, .init(reason: .exit, status: 7))
    }

    func testProcessExecutorTerminatesTimedOutForwarder() {
        let timeoutCompleted = expectation(description: "process times out")
        timeoutCompleted.assertForOverFulfill = true
        let raceSettled = expectation(description: "termination callback settles")
        var result: ProcessExecutionResult?
        var completionCount = 0
        let executor = ProcessExecutor()

        executor.run(
            executableURL: URL(fileURLWithPath: "/bin/sleep"),
            arguments: ["30"],
            waitForTermination: true,
            terminationTimeout: 0.05,
            shouldTerminateOnTimeout: { _ in true }
        ) {
            completionCount += 1
            result = $0
            timeoutCompleted.fulfill()
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            raceSettled.fulfill()
        }
        wait(for: [timeoutCompleted, raceSettled], timeout: 2)
        XCTAssertEqual(result, .timedOut)
        XCTAssertEqual(completionCount, 1)
    }

    func testProcessExecutorDoesNotTerminateWhenTimeoutPolicyRejectsTermination() {
        let timeoutCompleted = expectation(description: "process times out")
        timeoutCompleted.assertForOverFulfill = true
        let processExited = expectation(description: "process exits after timeout")
        var completionCount = 0
        let executor = ProcessExecutor()

        executor.run(
            executableURL: URL(fileURLWithPath: "/bin/sleep"),
            arguments: ["0.15"],
            waitForTermination: true,
            terminationTimeout: 0.02,
            shouldTerminateOnTimeout: { _ in false }
        ) { result in
            completionCount += 1
            XCTAssertEqual(result, .timedOut)
            timeoutCompleted.fulfill()
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            processExited.fulfill()
        }
        wait(for: [timeoutCompleted, processExited], timeout: 2)
        XCTAssertEqual(completionCount, 1)
    }

    func testUnsupportedPrivateDestinationDoesNotLaunchNormally() {
        let workspace = RecordingWorkspace(results: [true])
        let safari = makeBrowser(name: "Safari", bundleIdentifier: "com.apple.Safari")
        var result: LaunchOutcome?

        BrowserLauncher(workspace: workspace).open(
            URL(string: "https://example.com/private")!,
            in: OpenDestination(browser: safari, mode: .privateBrowsing)
        ) { result = $0 }

        XCTAssertTrue(workspace.urlRequests.isEmpty)
        XCTAssertTrue(workspace.applicationRequests.isEmpty)

        XCTAssertEqual(result, .failedBeforeDelivery(.destinationUnavailable))
    }

    func testPrivateFailureIssuesOnePrivateRequestAndNoNormalRequest() {
        let workspace = RecordingWorkspace(results: [false])
        let chrome = makeBrowser(name: "Google Chrome", bundleIdentifier: "com.google.Chrome")
        var result: LaunchOutcome?

        BrowserLauncher(workspace: workspace).open(
            URL(string: "https://example.com/private")!,
            in: OpenDestination(browser: chrome, mode: .privateBrowsing)
        ) { result = $0 }

        XCTAssertTrue(workspace.urlRequests.isEmpty)
        XCTAssertEqual(workspace.applicationRequests.count, 1)

        XCTAssertEqual(result, .failedBeforeDelivery(.launchServicesRejected(domain: NSOSStatusErrorDomain, code: -10814)))
    }

    func testFirefoxPrivateFailureDoesNotOpenNormally() {
        let workspace = RecordingWorkspace(results: [true])
        let gecko = RecordingGeckoPrivateLauncher(results: [false])
        let browser = makeBrowser(name: "Firefox Nightly", bundleIdentifier: "org.mozilla.nightly")
        var result: LaunchOutcome?

        BrowserLauncher(workspace: workspace, geckoPrivateLauncher: gecko).open(
            URL(string: "https://example.com/private")!,
            in: OpenDestination(browser: browser, mode: .privateBrowsing)
        ) { result = $0 }

        XCTAssertTrue(workspace.urlRequests.isEmpty)
        XCTAssertTrue(workspace.applicationRequests.isEmpty)
        XCTAssertEqual(gecko.requests.count, 1)
        XCTAssertEqual(result, .failedBeforeDelivery(.destinationUnavailable))
    }

    private func assertPrivateLaunch(
        bundleIdentifier: String,
        expectedArguments: [String],
        expectedCreatesNewApplicationInstance: Bool
    ) {
        let workspace = RecordingWorkspace(results: [true])
        let browser = makeBrowser(name: "Browser", bundleIdentifier: bundleIdentifier)
        var result: LaunchOutcome?

        BrowserLauncher(workspace: workspace).open(
            URL(string: "https://example.com/private")!,
            in: OpenDestination(browser: browser, mode: .privateBrowsing)
        ) { result = $0 }

        XCTAssertTrue(workspace.urlRequests.isEmpty)
        XCTAssertEqual(workspace.applicationRequests.count, 1)
        XCTAssertEqual(workspace.applicationRequests.first?.0, browser.appURL)
        XCTAssertEqual(workspace.applicationRequests.first?.1, expectedArguments)
        XCTAssertEqual(workspace.applicationRequests.first?.2, expectedCreatesNewApplicationInstance)


        guard case .accepted = result else { return XCTFail("Expected request acceptance") }
    }
}

@MainActor
private final class RecordingWorkspace: WorkspaceOpening {
    private var results: [Bool]
    private(set) var urlRequests: [([URL], URL)] = []
    private(set) var applicationRequests: [(URL, [String], Bool)] = []

    init(results: [Bool]) {
        self.results = results
    }

    func openURLs(_ urls: [URL], withApplicationAt applicationURL: URL, completion: @escaping WorkspaceCompletion) {
        urlRequests.append((urls, applicationURL))
        completion(nextResult() ? .success(nil) : .failure(NSError(domain: NSOSStatusErrorDomain, code: -10814)))
    }

    func openApplication(
        at applicationURL: URL,
        arguments: [String],
        createsNewApplicationInstance: Bool,
        completion: @escaping WorkspaceCompletion
    ) {
        applicationRequests.append((applicationURL, arguments, createsNewApplicationInstance))
        completion(nextResult() ? .success(nil) : .failure(NSError(domain: NSOSStatusErrorDomain, code: -10814)))
    }

    private func nextResult() -> Bool {
        results.isEmpty ? false : results.removeFirst()
    }
}

@MainActor
private final class RecordingGeckoPrivateLauncher: GeckoPrivateLaunching {
    private var results: [Bool]
    var beforeReply: (() -> Void)?
    private(set) var requests: [(URL, String, [String])] = []

    init(results: [Bool]) {
        self.results = results
    }

    func openPrivateWindow(
        at applicationURL: URL,
        bundleIdentifier: String,
        arguments: [String],
        timeout: TimeInterval, completion: @escaping @MainActor (LaunchOutcome) -> Void
    ) {
        requests.append((applicationURL, bundleIdentifier, arguments))
        beforeReply?()
        completion(results.removeFirst() ? .accepted(LaunchTargetInfo(bundleIdentifier: bundleIdentifier, isColdLaunch: true))
                   : .failedBeforeDelivery(.destinationUnavailable))
    }
}

@MainActor
private final class RecordingProcessExecutor: ProcessExecuting {
    private var results: [Bool]
    private(set) var requests: [(URL, [String], Bool, TimeInterval?)] = []
    private(set) var shouldTerminateOnTimeout: [@MainActor (pid_t) -> Bool] = []

    init(results: [Bool]) {
        self.results = results
    }

    func run(
        executableURL: URL,
        arguments: [String],
        waitForTermination: Bool,
        terminationTimeout: TimeInterval?,
        shouldTerminateOnTimeout: @escaping @MainActor (pid_t) -> Bool,
        completion: @escaping @MainActor (ProcessExecutionResult) -> Void
    ) {
        requests.append((executableURL, arguments, waitForTermination, terminationTimeout))
        self.shouldTerminateOnTimeout.append(shouldTerminateOnTimeout)
        let success = results.removeFirst()
        if waitForTermination { completion(.terminated(.init(reason: .exit, status: success ? 0 : 9))) }
        else { completion(.started(pid: 123, observation: ColdLaunchProcessObservation())) }
    }
}

/// A FIFO holds a shell with no child processes until the test releases it.
private final class ControlledProcessFixture: @unchecked Sendable {
    let directory: URL
    // Serialize the watchdog's release with test cleanup before closing the FIFO.
    private let lock = NSLock()
    private var descriptor: Int32 = -1
    private var released = false

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("EligoControlledProcess-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            let fifo = directory.appendingPathComponent("release")
            guard mkfifo(fifo.path, 0o600) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno)!) }
            descriptor = Darwin.open(fifo.path, O_RDWR | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno)!) }
        } catch {
            do { try FileManager.default.removeItem(at: directory) }
            catch { XCTFail("Could not clean up fixture setup: \(error)") }
            throw error
        }
    }

    var wasReleased: Bool { lock.withLock { released } }

    func scheduleReleaseWatchdog(after timeout: TimeInterval) -> DispatchWorkItem {
        // Construct off the test's MainActor so this can run while that actor is blocked.
        let watchdog = DispatchWorkItem { [self] in XCTAssertTrue(release()) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        return watchdog
    }

    private var processIdentifier: pid_t? {
        guard let text = try? String(contentsOf: directory.appendingPathComponent("pid"), encoding: .utf8),
              text.hasSuffix("\n"),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1 else { return nil }
        return pid
    }

    private var isRunning: Bool {
        guard let pid = processIdentifier else { return false }
        return processExists(pid)
    }

    private func processExists(_ pid: pid_t) -> Bool {
        return kill(pid, 0) == 0 || errno != ESRCH
    }

    func waitUntilRunning(timeout: TimeInterval) -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        while !isRunning, !wasReleased, ContinuousClock.now < deadline { Thread.sleep(forTimeInterval: 0.01) }
        return isRunning && !wasReleased
    }

    func release() -> Bool {
        lock.withLock {
            if released { return true }
            guard descriptor >= 0 else { return false }
            let written = [UInt8(10)].withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress!, $0.count) }
            guard written == 1 else { return false }
            released = true
            return true
        }
    }

    func waitUntilExited(timeout: TimeInterval) -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        // A child that has not published its PID is not evidence of an exit.
        while processIdentifier == nil, ContinuousClock.now < deadline { Thread.sleep(forTimeInterval: 0.01) }
        guard let pid = processIdentifier else { return false }
        while processExists(pid), ContinuousClock.now < deadline { Thread.sleep(forTimeInterval: 0.01) }
        return !processExists(pid)
    }

    func cleanup() {
        XCTAssertTrue(release(), "Fixture cleanup must release the child on every test path")
        XCTAssertTrue(waitUntilExited(timeout: 2), "Fixture child survived cleanup")
        lock.withLock {
            XCTAssertEqual(Darwin.close(descriptor), 0)
            descriptor = -1
        }
        do { try FileManager.default.removeItem(at: directory) }
        catch { XCTFail("Could not remove controlled process fixture: \(error)") }
    }
}
