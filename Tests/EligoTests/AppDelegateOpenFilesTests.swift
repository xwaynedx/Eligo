import AppKit
import ServiceManagement
import XCTest
@testable import Eligo

@MainActor
final class AppDelegateOpenFilesTests: XCTestCase {
    private func installURLHandler(on delegate: AppDelegate) -> () -> Void {
        delegate.applicationWillFinishLaunching(
            Notification(name: NSApplication.willFinishLaunchingNotification, object: NSApplication.shared)
        )
        return {
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            NSAppleEventManager.shared().removeEventHandler(
                forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL)
            )
        }
    }

    private func sendURL(_ value: String) throws {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kInternetEventClass), eventID: AEEventID(kAEGetURL),
            targetDescriptor: .currentProcess(), returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(NSAppleEventDescriptor(string: value), forKeyword: keyDirectObject)
        _ = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 3)
    }

    func testWillFinishLaunchingReceivesGetURLBeforeRoutingIsReady() throws {
        let stack = SimulatedWindowStack()
        let focus = stack.makeFocus()
        let fixture = try OpenFilesFixture(panelFocus: focus)
        let uninstall = installURLHandler(on: fixture.delegate)
        defer { uninstall(); fixture.cleanup() }

        let url = try XCTUnwrap(URL(string: "https://first.example/path?q=1#section"))
        try sendURL(url.absoluteString)
        XCTAssertEqual(fixture.router.pendingCount, 1)
        XCTAssertNil(fixture.router.activeRequestID)

        var received: [URL] = []
        fixture.router.setHandler { request in
            focus.beginRequest(request)
            if received.isEmpty {
                XCTAssertTrue(stack.moves.isEmpty)
                XCTAssertFalse(focus.isHandingOff)
            } else {
                XCTAssertEqual(stack.moves, [[1, 10]])
                XCTAssertTrue(focus.isHandingOff)
            }
            received.append(request.link.url)
            request.finish()
        }
        XCTAssertEqual(received, [url])

        focus.applicationActivated(ControlledActivationApplication())
        fixture.delegate.applicationWillBecomeActive(Notification(name: NSApplication.willBecomeActiveNotification))
        stack.frontToBack = [1, 10]
        try sendURL("mailto:test@example.com")
        XCTAssertEqual(received, [url])
        XCTAssertTrue(stack.moves.isEmpty)
        XCTAssertFalse(focus.isHandingOff)
        try sendURL(url.absoluteString)
        XCTAssertEqual(received, [url, url])
        XCTAssertFalse(focus.isHandingOff)
    }

    func testColdGetURLStartsDueCheckWithoutBlockingRuleOrChooser() async throws {
        let fetcher = ControlledUpdateReleaseFetcher()
        let stack = SimulatedWindowStack()
        let fixture = try OpenFilesFixture(panelFocus: stack.makeFocus(), fetcher: fetcher)
        let uninstall = installURLHandler(on: fixture.delegate)
        defer {
            fetcher.finishAll(.transportFailure(.cancelled))
            uninstall()
            fixture.cleanup()
        }
        fixture.checker.setAutomaticChecksEnabled(true)
        let first = try XCTUnwrap(URL(string: "https://first.example.com/path?private=1"))
        try fixture.routing.replace(with: RoutingSettings(scope: .allDomains, rules: [DomainRule(
            matcher: DomainMatcher(host: "first.example.com", includesSubdomains: false),
            destinationID: OpenDestinationID(browserID: fixture.browser.id, mode: .normal)
        )], alwaysShowChooser: false))
        try sendURL(first.absoluteString)
        XCTAssertEqual(fixture.router.pendingCount, 1)
        try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 1 }

        var panels: [NSPanel] = []
        let chooser = ChooserWindowController(
            appLanguageStore: fixture.language, displayPanel: { panels.append($0) },
            mouseEvents: ChooserMouseEventSource().events
        )
        let launcher = RecordingDestinationLauncher(results: [true])
        let coordinator = LinkRoutingCoordinator(
            browserRepository: fixture.repository, destinationLauncher: launcher, chooser: chooser,
            activator: ImmediateTestActivator(), routingPreferencesStore: fixture.routing,
            appLanguageStore: fixture.language, onOpenSettings: { XCTFail("Unexpected settings") }
        )
        var routing: Task<Void, Never>?
        fixture.router.setHandler { routing = coordinator.route($0) }
        try await XCTUnwrap(routing).value
        XCTAssertEqual(launcher.openedURLs, [first])
        XCTAssertTrue(panels.isEmpty)
        XCTAssertNil(fixture.router.activeRequestID)

        try sendURL("https://second.example.com/choose")
        try await XCTUnwrap(routing).value
        XCTAssertEqual(panels.count, 1)
        let view = try XCTUnwrap(browserChooserView(in: panels.first?.contentView))
        XCTAssertEqual(fixture.checker.lastCheckResult, .checking)
        fetcher.finishAll(.transportFailure(.networkUnavailable))
        try await waitForUpdateCheckerTestCondition { fixture.checker.lastCheckResult == .failure(.networkUnavailable) }
        XCTAssertTrue(stack.moves.isEmpty)
        XCTAssertNotNil(fixture.router.activeRequestID)
        view.onCancel?()
        XCTAssertNil(fixture.router.activeRequestID)
        XCTAssertEqual(fetcher.requestCount, 1)
    }

    func testQueuedGetURLChecksOnReceiptAndDoesNotRecheckOnDequeueOrRecall() async throws {
        let fetcher = StubUpdateReleaseFetcher(outcomes: [.transportFailure(.timeout)])
        let fixture = try OpenFilesFixture(fetcher: fetcher)
        let uninstall = installURLHandler(on: fixture.delegate)
        defer { uninstall(); fixture.cleanup() }
        var requests: [RoutingRequest] = []
        fixture.router.setHandler { requests.append($0) }
        try sendURL("https://first.example/held")
        await nextMainQueueTurn()
        XCTAssertEqual(fixture.checker.lastCheckResult, .idle)

        fixture.checker.setAutomaticChecksEnabled(true)
        try sendURL("http://second.example/queued?secret=1#fragment")
        try await waitForUpdateCheckerTestCondition { fixture.checker.lastCheckResult == .failure(.timeout) }
        XCTAssertEqual(fetcher.urls, [UpdateChecker.productionReleaseURL])
        XCTAssertEqual(fixture.router.pendingCount, 1)
        XCTAssertEqual(requests.count, 1)

        // Make another check due before either internal delivery.
        fixture.clock.advance(by: UpdateChecker.automaticCheckInterval + 1)
        try XCTUnwrap(requests.first).finish()
        let second = try XCTUnwrap(requests.last)
        let deferred = fixture.router.deferLink(second.link)
        second.finish()
        XCTAssertTrue(fixture.router.recallDeferredLink(id: deferred.id))
        try XCTUnwrap(requests.last).finish()
        await nextMainQueueTurn()
        XCTAssertEqual(requests.map { $0.link.url.lastPathComponent }, ["held", "queued", "queued"])
        XCTAssertTrue(fixture.checker.shouldAutomaticallyCheckNow)
        XCTAssertEqual(fetcher.requestCount, 1)
    }

    func testGetURLRespectsInputTypeRateLimitAndFailedAttemptInterval() async throws {
        let fetcher = StubUpdateReleaseFetcher(outcomes: [
            updateOutcome(statusCode: 429, headers: ["Retry-After": "120"]),
            .transportFailure(.timeout), updateOutcome(statusCode: 404)
        ])
        let fixture = try OpenFilesFixture(fetcher: fetcher)
        let uninstall = installURLHandler(on: fixture.delegate)
        defer { uninstall(); fixture.cleanup() }
        fixture.router.setHandler { $0.finish() }
        let checker = fixture.checker
        checker.setAutomaticChecksEnabled(true)
        try sendURL("mailto:test@example.com")
        try sendURL("https:///missing-host")
        fixture.delegate.application(NSApplication.shared, openFiles: ["/tmp/local.html"])
        await nextMainQueueTurn()
        XCTAssertEqual(checker.lastCheckResult, .idle)
        XCTAssertEqual(fetcher.requestCount, 0)

        let webLink = "https://example.com/"
        _ = try await performUpdateCheckerCheck(on: checker, trigger: .manual)
        try sendURL(webLink)
        await nextMainQueueTurn()
        XCTAssertEqual(fetcher.requestCount, 1)
        fixture.clock.advance(by: 121)
        try sendURL(webLink)
        try await waitForUpdateCheckerTestCondition { checker.lastCheckResult == .failure(.timeout) }
        for seconds in [UpdateChecker.automaticCheckInterval - 1, 1] {
            fixture.clock.advance(by: seconds)
            try sendURL(webLink)
            await nextMainQueueTurn()
            XCTAssertEqual(fetcher.requestCount, 2)
            XCTAssertEqual(checker.lastCheckResult, .failure(.timeout))
        }
        fixture.clock.advance(by: 1)
        try sendURL(webLink)
        try await waitForUpdateCheckerTestCondition { checker.lastCheckResult == .releaseUnavailable }
        XCTAssertEqual(fetcher.requestCount, 3)
    }

    func testGetURLAndActivationInEitherOrderShareOneRequestIncludingManualCheck() async throws {
        let activation = Notification(name: NSApplication.didBecomeActiveNotification)
        for first in ["link", "activation", "manual"] {
            let fetcher = ControlledUpdateReleaseFetcher()
            let fixture = try OpenFilesFixture(fetcher: fetcher)
            let uninstall = installURLHandler(on: fixture.delegate)
            defer {
                fetcher.finishAll(.transportFailure(.cancelled))
                uninstall()
                fixture.cleanup()
            }
            fixture.checker.setAutomaticChecksEnabled(true)
            var received: [String] = []
            fixture.router.setHandler {
                received.append($0.link.url.lastPathComponent)
                $0.finish()
            }
            if first == "manual" {
                Task { await fixture.checker.performCheck(trigger: .manual) }
                try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 1 }
            }
            if first == "activation" { fixture.delegate.applicationDidBecomeActive(activation) }
            try sendURL("https://example.com/first")
            if first == "link" { fixture.delegate.applicationDidBecomeActive(activation) }
            try sendURL("http://example.com/second")
            try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 1 }
            if first == "manual" {
                try await waitForUpdateCheckerTestCondition { fixture.checker.inFlightCheckWaiterCount == 3 }
            }
            XCTAssertEqual(received, ["first", "second"], first)
            fetcher.finishAll(updateOutcome(statusCode: 404))
            try await waitForUpdateCheckerTestCondition { fixture.checker.lastCheckResult == .releaseUnavailable }
            XCTAssertEqual(fetcher.requestCount, 1, first)
        }
    }

    private func nextMainQueueTurn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    func testDockReopenDiscardsWindowOrderBeforeAnUnrelatedFileArrives() throws {
        let stack = SimulatedWindowStack()
        let focus = stack.makeFocus()
        let fixture = try OpenFilesFixture(panelFocus: focus)
        defer { fixture.cleanup() }
        let source = ControlledActivationApplication()
        fixture.router.setHandler { request in
            focus.beginRequest(request)
            XCTAssertFalse(focus.isHandingOff)
            focus.panelWillClose(.cancel, hasQueuedLink: false)
            request.finish()
        }
        focus.applicationActivated(source)
        fixture.delegate.applicationWillBecomeActive(Notification(name: NSApplication.willBecomeActiveNotification))
        stack.frontToBack = [1, 10]
        XCTAssertTrue(fixture.delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: true))
        fixture.delegate.application(NSApplication.shared, openFiles: ["/tmp/after-reopen.html"])
        XCTAssertEqual(fixture.replies.values, [.success])
        XCTAssertTrue(stack.moves.isEmpty)
        XCTAssertEqual(source.activationCount, 0)
    }

    func testFileDeliveryRestoresWindowsImmediatelyEvenWhileAnotherRequestIsActive() throws {
        let stack = SimulatedWindowStack()
        let focus = stack.makeFocus()
        let fixture = try OpenFilesFixture(panelFocus: focus)
        defer { fixture.cleanup() }
        var requests: [RoutingRequest] = []
        fixture.router.setHandler { request in
            focus.beginRequest(request)
            requests.append(request)
        }
        fixture.router.route(IncomingLink(url: URL(string: "https://example.com")!))
        focus.applicationActivated(ControlledActivationApplication())
        fixture.delegate.applicationWillBecomeActive(Notification(name: NSApplication.willBecomeActiveNotification))
        stack.frontToBack = [1, 10]
        fixture.delegate.application(NSApplication.shared, openFiles: ["/tmp/ignored.txt", "/tmp/a.html", "/tmp/b.htm"])
        XCTAssertEqual(fixture.router.pendingCount, 2)
        XCTAssertEqual(stack.moves, [[1, 10]])
        for index in 0...2 {
            XCTAssertTrue(focus.isHandingOff)
            try XCTUnwrap(requests.last).finish()
            XCTAssertEqual(requests.filter(\.finished).count, index + 1)
        }
        XCTAssertFalse(focus.isHandingOff)
        XCTAssertEqual(stack.moves.count, 1)
    }

    func testFilesQueuedWhileEditingOnAnotherSpaceReturnFocusAndKeepTheOriginalRequest() throws {
        let stack = SimulatedWindowStack()
        stack.eligibleWindows = []
        let focus = stack.makeFocus()
        let fixture = try OpenFilesFixture(panelFocus: focus)
        defer { fixture.cleanup() }
        let source = ControlledActivationApplication()
        let editor = UserInteractionContext(.ruleEditor, isInFront: { false }, bringToFront: {})
        var requests: [RoutingRequest] = []
        fixture.router.setHandler { request in
            focus.beginRequest(request)
            requests.append(request)
        }
        fixture.router.route(IncomingLink(url: URL(string: "https://example.com/edit")!))
        let original = try XCTUnwrap(requests.first)
        original.enter(.awaitingUser(editor))
        focus.applicationActivated(source)
        fixture.delegate.applicationWillBecomeActive(Notification(name: NSApplication.willBecomeActiveNotification))
        fixture.delegate.application(NSApplication.shared, openFiles: ["/tmp/ignored.txt", "/tmp/a.html", "/tmp/b.htm"])
        XCTAssertEqual(source.activationCount, 1)
        XCTAssertTrue(stack.moves.isEmpty)
        XCTAssertTrue(original.isAwaiting(editor))
        XCTAssertEqual(fixture.router.pendingCount, 2)
        XCTAssertEqual(requests.count, 1)
        focus.applicationActivated(source)
        XCTAssertFalse(focus.isHandingOff)
        original.finish()
        try XCTUnwrap(requests.last).finish()
        XCTAssertEqual(requests.map { $0.link.url.lastPathComponent }, ["edit", "a.html", "b.htm"])
        try XCTUnwrap(requests.last).finish()
        XCTAssertNil(fixture.router.activeRequestID)
    }

    func testColdAndWarmBatchesReplyOnceAndActuallyRetainOrDeliverEverySupportedFile() throws {
        let batches: [(files: [String], accepted: [String])] = [
            ([], []),
            (["notes.txt", "notes.md"], []),
            (["page.html"], ["page.html"]),
            (["page.htm"], ["page.htm"]),
            (["page.xhtml"], ["page.xhtml"]),
            (["a.html", "b.htm", "c.xhtml"], ["a.html", "b.htm", "c.xhtml"]),
            (["a.txt", "b.html", "c.md", "d.xhtml"], ["b.html", "d.xhtml"])
        ]
        for warm in [false, true] {
            for batch in batches {
                let fixture = try OpenFilesFixture()
                defer { fixture.cleanup() }
                var received: [IncomingLink] = []
                let handler: URLRouter.URLHandler = { request in
                    received.append(request.link)
                    request.finish()
                }
                if warm { fixture.router.setHandler(handler) }
                fixture.delegate.application(NSApplication.shared, openFiles: batch.files.map { "/tmp/" + $0 })

                XCTAssertEqual(fixture.replies.values, [batch.accepted.isEmpty ? .failure : .success])
                if !warm {
                    XCTAssertTrue(received.isEmpty)
                    fixture.router.setHandler(handler)
                }
                XCTAssertEqual(received, batch.accepted.map { IncomingLink(url: URL(fileURLWithPath: "/tmp/" + $0)) })
                XCTAssertEqual(fixture.replies.values.count, 1)
            }
        }
    }

    func testSeparateCallbacksAndRepeatedFilesKeepOrderAndDoNotReplyAgainOnCompletion() throws {
        let fixture = try OpenFilesFixture()
        defer { fixture.cleanup() }
        let first = "/tmp/repeated.html"
        let last = "/tmp/last.xhtml"
        fixture.delegate.application(NSApplication.shared, openFiles: [first])
        fixture.delegate.application(NSApplication.shared, openFiles: ["/tmp/ignored.txt", first])
        XCTAssertEqual(fixture.replies.values, [.success, .success])

        var received: [URL] = []
        var completions: [@MainActor @Sendable () -> Void] = []
        fixture.router.setHandler { request in
            received.append(request.link.url)
            completions.append(request.finish)
        }
        fixture.delegate.application(NSApplication.shared, openFiles: [last])
        XCTAssertEqual(received, [URL(fileURLWithPath: first)])
        XCTAssertEqual(fixture.replies.values, [.success, .success, .success])
        try XCTUnwrap(completions.first)()
        completions[0]()
        XCTAssertEqual(received.count, 2)
        completions[1]()
        completions[2]()
        XCTAssertEqual(received, [first, first, last].map { URL(fileURLWithPath: $0) })
        XCTAssertEqual(fixture.replies.values, [.success, .success, .success])
    }

    func testCancellingRetainedChooserContinuesNextFileWithoutChangingRecentBrowserOrReply() async throws {
        let fixture = try OpenFilesFixture()
        defer {
            fixture.router.setHandler(nil)
            fixture.cleanup()
        }
        let system = ControlledActivationSystem()
        let source = ControlledActivationApplication()
        let focus = LinkPanelFocusController(system: system, frontmost: { ControlledActivationApplication.eligo })
        focus.applicationActivated(source)
        var panels: [NSPanel] = []
        let chooser = ChooserWindowController(
            appLanguageStore: fixture.language, displayPanel: { panels.append($0) },
            mouseEvents: ChooserMouseEventSource().events,
            onWillDismiss: { [router = fixture.router] reason in
                focus.panelWillClose(reason, hasQueuedLink: router.pendingCount > 0)
            }
        )
        let launcher = OpenFilesNoLaunch()
        let coordinator = LinkRoutingCoordinator(
            browserRepository: fixture.repository, destinationLauncher: launcher, chooser: chooser,
            activator: ImmediateTestActivator(),
            routingPreferencesStore: fixture.routing, appLanguageStore: fixture.language, onOpenSettings: {}
        )
        var tasks: [Task<Void, Never>] = []
        var requests: [RoutingRequest] = []
        var completed: Int { requests.filter(\.finished).count }
        fixture.delegate.application(NSApplication.shared, openFiles: ["/tmp/first.html", "/tmp/second.htm"])
        XCTAssertEqual(fixture.replies.values, [.success])
        fixture.router.setHandler { request in
            focus.beginRequest(request)
            requests.append(request)
            tasks.append(coordinator.route(request))
        }
        try await XCTUnwrap(tasks.first).value
        XCTAssertEqual(panels.count, 1)
        let first = try XCTUnwrap(browserChooserView(in: panels[0].contentView))
        XCTAssertEqual(first.displayURL, "file://first.html")
        first.onCancel?()
        XCTAssertEqual(completed, 1)
        XCTAssertTrue(system.yieldedProcessIdentifiers.isEmpty)
        XCTAssertEqual(source.activationCount, 0)
        try await XCTUnwrap(tasks.last).value
        XCTAssertEqual(panels.count, 2)
        let second = try XCTUnwrap(browserChooserView(in: panels[1].contentView))
        XCTAssertEqual(second.displayURL, "file://second.htm")
        first.onCancel?()
        XCTAssertEqual(completed, 1)
        XCTAssertEqual(source.activationCount, 0)
        source.onActivation = { [panel = panels[1]] in
            XCTAssertNotNil(panel.delegate, "Return focus before tearing down the last chooser")
        }
        second.onCancel?()
        source.onActivation = nil
        XCTAssertEqual(system.yieldedProcessIdentifiers, [source.processIdentifier])
        XCTAssertEqual(source.activationCount, 1)
        XCTAssertNil(panels[1].delegate)
        XCTAssertEqual(completed, 2)
        XCTAssertEqual(fixture.repository.recentBrowserIdentifier, fixture.browser.id)
        XCTAssertEqual(fixture.defaults.data(forKey: BrowserPreferences.storageKey), fixture.originalPreferences)
        XCTAssertEqual(fixture.replies.values, [.success])
        XCTAssertEqual(launcher.openCount, 0)
    }
}

@MainActor
private final class OpenFilesReplies {
    var values: [NSApplication.DelegateReply] = []
}

@MainActor
private final class OpenFilesFixture {
    let router = URLRouter()
    let replies = OpenFilesReplies()
    let browser = makeBrowser(name: "Fixture", bundleIdentifier: "test.openfiles")
    let defaults: UserDefaults
    let cleanup: () -> Void
    let originalPreferences: Data?
    let repository: BrowserRepository
    let language: AppLanguageStore
    let routing: RoutingPreferencesStore
    let clock = UpdateCheckerTestClock(Date(timeIntervalSince1970: 1_800_000_000))
    let checker: UpdateChecker
    let delegate: AppDelegate

    init(
        panelFocus: LinkPanelFocusController = LinkPanelFocusController(),
        fetcher: any UpdateReleaseFetching = StubUpdateReleaseFetcher()
    ) throws {
        (defaults, cleanup) = makeIsolatedUserDefaults()
        let preferences = BrowserPreferences(userDefaults: defaults)
        try preferences.saveScannedBrowsers([browser], at: Date())
        try preferences.saveRecentBrowserIdentifier(browser.id)
        originalPreferences = defaults.data(forKey: BrowserPreferences.storageKey)
        repository = BrowserRepository(scanner: StubBrowserScanner(result: []), preferences: preferences)
        language = AppLanguageStore(userDefaults: defaults, systemPreferredLanguages: ["en-US"])
        routing = RoutingPreferencesStore(userDefaults: defaults)
        checker = UpdateChecker(
            currentVersion: "0.2.0", now: { [clock] in clock.now() }, userDefaults: defaults, releaseFetcher: fetcher
        )
        let replies = replies
        delegate = AppDelegate(
            browserRepository: repository, routingPreferencesStore: routing,
            setupGuideStore: SetupGuideStore(userDefaults: defaults), appLanguageStore: language,
            launchAtLoginController: LaunchAtLoginController(service: OpenFilesLoginService()),
            defaultBrowserController: DefaultBrowserController(
                manager: ControlledDefaultBrowserHandlers(), bundleIdentifier: "test.openfiles"
            ),
            urlRouter: router, applicationPresentationController: ApplicationPresentationController(panelFocus: panelFocus),
            updateChecker: checker,
            replyToOpenOrPrint: { sender, reply in
                XCTAssertTrue(sender === NSApplication.shared)
                replies.values.append(reply)
            }
        )
    }
}

private struct OpenFilesLoginService: LaunchItemService {
    var status: SMAppService.Status { .notFound }
    func register() throws { XCTFail("File acceptance must not register login items") }
    func unregister() throws { XCTFail("File acceptance must not unregister login items") }
}

@MainActor
private final class OpenFilesNoLaunch: DestinationLaunching {
    var openCount = 0
    func open(_ url: URL, in destination: OpenDestination, token: LaunchToken, completion: @escaping @MainActor @Sendable (LaunchOutcome) -> Void) {
        openCount += 1
        XCTFail("Cancellation must not launch a browser")
        completion(.failedBeforeDelivery(.destinationUnavailable))
    }
}
