import AppKit
import ServiceManagement
import XCTest
@testable import Eligo

@MainActor
final class AppDelegateOpenFilesTests: XCTestCase {
    func testWillFinishLaunchingReceivesGetURLBeforeRoutingIsReady() throws {
        let stack = SimulatedWindowStack()
        let focus = stack.makeFocus()
        let fixture = try OpenFilesFixture(panelFocus: focus)
        defer { fixture.cleanup() }
        let eventClass = AEEventClass(kInternetEventClass)
        let eventID = AEEventID(kAEGetURL)
        fixture.delegate.applicationWillFinishLaunching(
            Notification(name: NSApplication.willFinishLaunchingNotification, object: NSApplication.shared)
        )
        defer {
            fixture.delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            NSAppleEventManager.shared().removeEventHandler(forEventClass: eventClass, andEventID: eventID)
        }

        let url = try XCTUnwrap(URL(string: "https://first.example/path?q=1#section"))
        func sendURL(_ value: String) throws {
            let event = NSAppleEventDescriptor(
                eventClass: eventClass, eventID: eventID, targetDescriptor: .currentProcess(),
                returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
            )
            event.setParam(NSAppleEventDescriptor(string: value), forKeyword: keyDirectObject)
            _ = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 3)
        }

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
    let delegate: AppDelegate

    init(panelFocus: LinkPanelFocusController = LinkPanelFocusController()) throws {
        (defaults, cleanup) = makeIsolatedUserDefaults()
        let preferences = BrowserPreferences(userDefaults: defaults)
        try preferences.saveScannedBrowsers([browser], at: Date())
        try preferences.saveRecentBrowserIdentifier(browser.id)
        originalPreferences = defaults.data(forKey: BrowserPreferences.storageKey)
        repository = BrowserRepository(scanner: StubBrowserScanner(result: []), preferences: preferences)
        language = AppLanguageStore(userDefaults: defaults, systemPreferredLanguages: ["en-US"])
        routing = RoutingPreferencesStore(userDefaults: defaults)
        let replies = replies
        delegate = AppDelegate(
            browserRepository: repository, routingPreferencesStore: routing,
            setupGuideStore: SetupGuideStore(userDefaults: defaults), appLanguageStore: language,
            launchAtLoginController: LaunchAtLoginController(service: OpenFilesLoginService()),
            defaultBrowserController: DefaultBrowserController(
                manager: ControlledDefaultBrowserHandlers(), bundleIdentifier: "test.openfiles"
            ),
            urlRouter: router, applicationPresentationController: ApplicationPresentationController(panelFocus: panelFocus),
            updateChecker: makeTestUpdateChecker(userDefaults: defaults),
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
