import AppKit
import XCTest
@testable import Eligo

@MainActor
final class ActivationQueueIntegrationTests: XCTestCase {
    func testZenPrivateClicksReportedByBothMonitorsDeliverEveryQueuedLinkColdAndWarm() async throws {
        for warm in [false, true] {
            for count in [2, 3] {
                let fixture = try ActivationQueueFixture(
                    browser: makeBrowser(name: "Zen", bundleIdentifier: "app.zen-browser.zen")
                )
                defer { fixture.cleanup() }
                if warm {
                    fixture.system.application = ControlledActivationApplication()
                    fixture.system.application?.isActive = true
                }
                fixture.enqueue(count)
                for index in 0..<count {
                    await fixture.routeTasks[index].value
                    let panel = fixture.panels[index]
                    let view = try fixture.chooserView(index)
                    let row = try XCTUnwrap(browserChooserRows(in: view).first)
                    let button = try XCTUnwrap(browserChooserPrivateButton(in: row))
                    fixture.clock.advance(to: fixture.clock.now + 0.01)
                    let event = fixture.mouse.click(in: panel, at: fixture.clock.now)
                    let globalCopy = fixture.mouse.click(in: panel, at: fixture.clock.now)
                    XCTAssertTrue(fixture.mouse.localHandlers[index](event) === event)
                    fixture.mouse.globalHandlers[index](globalCopy)

                    XCTAssertEqual(fixture.completed, index, "warm=\(warm), chooser=\(index)")
                    XCTAssertEqual(fixture.routeTasks.count, index + 1)
                    XCTAssertEqual(fixture.gecko.deliveredURLs.count, index)
                    // Fail cleanly before following a prematurely consumed request.
                    guard fixture.completed == index else { break }
                    button.performClick(nil)
                    if !warm && index == 0 {
                        fixture.clock.advance(to: 0.1)
                        fixture.system.application = ControlledActivationApplication()
                        fixture.clock.advance(to: 0.35)
                        fixture.confirmFocus()
                    }
                    XCTAssertEqual(fixture.completed, index + 1)
                    XCTAssertEqual(fixture.gecko.deliveredURLs.count, index + 1)
                    fixture.system.application?.isActive = true
                    await nextMainTurn()
                }
                XCTAssertEqual(fixture.completed, count)
                XCTAssertEqual(fixture.gecko.deliveredURLs, (1...count).map { "https://example.com/\($0)" })
                XCTAssertTrue(fixture.workspace.deliveredURLs.isEmpty)
                XCTAssertEqual(fixture.system.application?.activationCount, warm ? 0 : 1)
            }
        }
    }

    func testZenPrivateLateFocusCannotConsumeQueuedLinksAfterColdOrWarmHandoff() async throws {
        for warm in [false, true] {
            for count in [2, 3] {
                let fixture = try ActivationQueueFixture(
                    browser: makeBrowser(name: "Zen", bundleIdentifier: "app.zen-browser.zen")
                )
                defer { fixture.cleanup() }
                if warm {
                    fixture.system.application = ControlledActivationApplication()
                    fixture.system.application?.isActive = true
                }
                fixture.enqueue(count)
                await fixture.routeTasks[0].value
                try fixture.chooserView(0).onSelect?(fixture.privateDestination)
                if !warm {
                    fixture.clock.advance(to: 0.1)
                    fixture.system.application = ControlledActivationApplication()
                    fixture.clock.advance(to: 0.35)
                    fixture.confirmFocus()
                }
                await nextMainTurn()
                XCTAssertEqual(fixture.routeTasks.count, 2)
                guard fixture.routeTasks.count == 2 else { continue }

                for index in 1..<count {
                    await fixture.routeTasks[index].value
                    let view = try fixture.chooserView(index)
                    // Real logs: the app handoff has settled, but a browser window
                    // takes focus 0.1–0.2s after this *current* chooser appeared.
                    // Repeat well beyond the retry budget to reject timer guards.
                    for delay in [0.117, 0.171, 5.0] {
                        fixture.clock.advance(to: fixture.clock.now + delay)
                        fixture.chooser.windowDidResignKey(Notification(
                            name: NSWindow.didResignKeyNotification, object: fixture.panels[index]
                        ))
                    }
                    XCTAssertEqual(fixture.completed, index, "warm=\(warm), chooser=\(index)")
                    XCTAssertEqual(fixture.panels.count, index + 1)
                    XCTAssertNotNil(view.onSelect)
                    XCTAssertNotNil(view.onCancel)
                    guard fixture.completed == index else { break }
                    fixture.system.application?.isActive = true
                    view.onSelect?(fixture.privateDestination)
                    await nextMainTurn()
                }
                XCTAssertEqual(fixture.completed, count)
                XCTAssertEqual(fixture.gecko.deliveredURLs, (1...count).map { "https://example.com/\($0)" })
                XCTAssertTrue(fixture.workspace.deliveredURLs.isEmpty)
                XCTAssertEqual(fixture.system.application?.activationCount, warm ? 0 : 1)
            }
        }
    }

    func testBackgroundHandoffAtDelayedDeadlinePreservesSecondAndThirdLinks() async throws {
        for mode in [OpeningMode.normal, .privateBrowsing] {
            for count in [2, 3] {
                let fixture = try ActivationQueueFixture()
                defer { fixture.cleanup() }
                fixture.system.application = ControlledActivationApplication()
                fixture.enqueue(count)
                await fixture.routeTasks[0].value
                let first = try fixture.chooserView(0)
                first.onSelect?(OpenDestination(browser: fixture.browser, mode: mode))
                let staleTicks = fixture.clock.scheduled.map(\.action)
                let staleObservers = Array(fixture.system.observers.values)

                fixture.system.application?.isActive = true
                fixture.clock.advanceAfterMainThreadBlock(to: 3)
                await nextMainTurn()
                XCTAssertEqual(fixture.routeTasks.count, 2)
                guard fixture.routeTasks.count == 2 else { continue }
                await fixture.routeTasks[1].value
                XCTAssertEqual(fixture.displayTimes, [0, 3])
                XCTAssertEqual(fixture.repository.recentBrowserIdentifier, fixture.browser.id)

                staleTicks.forEach { $0() }
                staleObservers.forEach { $0(.activated(bundleIdentifier: fixture.browser.bundleIdentifier, processIdentifier: 42)) }
                first.onCancel?()
                fixture.chooser.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: fixture.panels[0]))
                XCTAssertEqual(fixture.completed, 1)
                XCTAssertEqual(fixture.system.application?.activationCount, 1)

                try fixture.chooserView(1).onCancel?()
                if count == 3 {
                    await fixture.routeTasks[2].value
                    try fixture.chooserView(2).onCancel?()
                }
                XCTAssertEqual(fixture.completed, count)
                XCTAssertEqual(fixture.workspace.deliveredURLs.count, mode == .normal ? 1 : 0)
                XCTAssertEqual(fixture.gecko.deliveredURLs.count, mode == .privateBrowsing ? 1 : 0)
            }
        }
    }

    func testKnownChildPIDIgnoresOtherProcessNotificationsAndLateCallbacks() async throws {
        for count in [2, 3] {
            for wrong in [ApplicationActivationEvent.activated(bundleIdentifier: "org.mozilla.firefox", processIdentifier: 99),
                          .terminated(bundleIdentifier: "org.mozilla.firefox", processIdentifier: 99)] {
                let f = try ActivationQueueFixture()
                defer { f.cleanup() }
                f.enqueue(count)
                await f.routeTasks[0].value
                try f.chooserView(0).onSelect?(f.privateDestination)
                let staleObservers = Array(f.system.observers.values)
                let staleTicks = f.clock.scheduled.map(\.action)
                f.system.emit(wrong)
                f.clock.advance(to: 2)
                f.system.emit(wrong)
                XCTAssertEqual(f.routeTasks.count, 1)
                XCTAssertEqual(f.panels.count, 1)
                XCTAssertEqual(f.completed, 0)
                XCTAssertEqual(f.gecko.deliveredURLs.count, 1)
                f.system.application = ControlledActivationApplication()
                f.system.emit(wrong)
                XCTAssertEqual(f.routeTasks.count, 1)
                f.confirmFocus()
                await nextMainTurn()
                let next = try XCTUnwrap(f.routeTasks.dropFirst().first)
                await next.value
                XCTAssertEqual(f.panels.count, 2)
                XCTAssertEqual(f.completed, 1)
                XCTAssertTrue(f.system.observers.isEmpty)
                XCTAssertTrue(f.clock.scheduled.allSatisfy { f.clock.cancelled.contains($0.id) })
                staleObservers.forEach { $0(wrong) }
                staleTicks.forEach { $0() }
                f.confirmFocus()
                XCTAssertEqual(f.completed, 1)
                f.system.application?.isActive = true
                try f.chooserView(1).onSelect?(OpenDestination(browser: f.browser, mode: .normal))
                XCTAssertEqual(f.workspace.deliveredURLs.map(\.absoluteString), ["https://example.com/2"])
                if count == 3 {
                    await nextMainTurn()
                    await f.routeTasks[2].value
                    staleObservers.forEach { $0(wrong) }
                    XCTAssertEqual(f.completed, 2)
                    try f.chooserView(2).onCancel?()
                }
                XCTAssertEqual(f.completed, count)
                XCTAssertEqual(f.gecko.deliveredURLs.count, 1)
            }
        }
    }

    func testUnboundNormalLaunchAndSourceResignationKeepNextRouteOutOfTheNotification() async throws {
        let f = try ActivationQueueFixture()
        defer { f.cleanup() }
        f.system.isSourceActive = true
        f.enqueue(2)
        await f.routeTasks[0].value
        try f.chooserView(0).onSelect?(OpenDestination(browser: f.browser, mode: .normal))
        let first = try XCTUnwrap(f.router.activeRequestID)
        f.system.emit(.activated(bundleIdentifier: f.browser.id, processIdentifier: 99))
        f.system.emit(.terminated(bundleIdentifier: f.browser.id, processIdentifier: 99))
        guard case .settlingActivation = f.router.phase else { return XCTFail("Unbound notifications must not settle delivery") }
        f.system.application = ControlledActivationApplication()
        f.system.emit(.changed)
        f.confirmFocus()
        f.clock.advance(to: 2.1)
        XCTAssertEqual(f.completed, 0)
        f.system.isSourceActive = false
        f.system.emit(.changed)
        XCTAssertEqual(f.completed, 1)
        XCTAssertTrue(f.system.observers.isEmpty)
        f.router.route(IncomingLink(url: URL(string: "https://example.com/3")!))
        XCTAssertEqual(f.router.activeRequestID, first)
        XCTAssertEqual(f.routeTasks.count, 1)
        XCTAssertEqual(f.router.pendingCount, 2)
        await nextMainTurn()
        let second = try XCTUnwrap(f.routeTasks.dropFirst().first)
        await second.value
        XCTAssertEqual(f.requests.last?.link.url.lastPathComponent, "2")
        try f.chooserView(1).onCancel?()
        await f.routeTasks[2].value
        XCTAssertEqual(f.requests.last?.link.url.lastPathComponent, "3")
        try f.chooserView(2).onCancel?()
        XCTAssertEqual(f.workspace.deliveredURLs.count, 1)
    }

    func testRestoredSettingsProtectsItsEditorDuringDirectRuleLaunch() async throws {
        try await checkDirectRuleEditorProtection(afterActivation: [1, 10], expectedMoves: [[1, 10]])
    }

    func testSheetRaisedBeforeSettingsProtectsItsEditorDuringDirectRuleLaunch() async throws {
        try await checkDirectRuleEditorProtection(afterActivation: [3, 10, 1], expectedMoves: [[1, 10]])
    }

    func testMissingAnchorStillProtectsTheEditorDuringDirectRuleLaunch() async throws {
        try await checkDirectRuleEditorProtection(afterActivation: [1], expectedMoves: [])
    }

    private func checkDirectRuleEditorProtection(afterActivation: [Int], expectedMoves: [[Int]]) async throws {
        _ = NSApplication.shared
        let stack = SimulatedWindowStack()
        // The sender (10) initially covers both the editor sheet (3) and Settings (1).
        stack.appWindows = [1, 3]
        stack.frontToBack = [10, 3, 1]
        let f = try ActivationQueueFixture(windowOrder: stack.order)
        defer { f.cleanup() }
        let window = EligoWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
        window.panelFocus = f.panelFocus
        let editor = SimulatedEditorSheet()
        editor.owner = window
        f.workspace.withhold = true
        try f.installNormalRule()
        f.panelFocus.applicationActivated(ControlledActivationApplication())
        f.panelFocus.applicationWillBecomeActive()
        stack.frontToBack = afterActivation
        if afterActivation.contains(3) { stack.keySheet = (3, 1) }
        f.panelFocus.prepareForIncomingLink()
        XCTAssertFalse(f.panelFocus.allowsInput(.keyDown, in: editor))
        let link = IncomingLink(url: URL(string: "https://auto.example/direct")!)
        f.router.route(link)
        await (try XCTUnwrap(f.routeTasks.first)).value

        XCTAssertEqual(stack.moves, expectedMoves)
        XCTAssertTrue(f.panels.isEmpty)
        XCTAssertEqual(f.workspace.deliveredURLs, [link.url])
        XCTAssertFalse(window.canBecomeKey)
        XCTAssertFalse(f.panelFocus.allowsInput(.keyDown, in: editor))
        try XCTUnwrap(f.workspace.replies.first)(.success(nil))
        guard case .settlingActivation = f.router.phase else { return XCTFail("Expected activation wait") }
        XCTAssertFalse(f.panelFocus.allowsInput(.keyDown, in: editor))
        f.clock.advance(to: 5)
        XCTAssertEqual(f.completed, 1)
        XCTAssertTrue(window.canBecomeKey)
        XCTAssertTrue(f.panelFocus.allowsInput(.keyDown, in: editor))
    }

    func testCancellingChooserProtectsTheEditorThroughQueuedRuleLaunches() async throws {
        try await checkQueuedRuleLaunches(initiallyQueued: 2, arrivingDuringActivation: 0)
    }

    func testRuleQueuedDuringActivationKeepsEditorProtectionAfterTimeout() async throws {
        try await checkQueuedRuleLaunches(initiallyQueued: 1, arrivingDuringActivation: 1)
    }

    func testRuleQueuedDuringEachSuccessiveActivationKeepsEditorProtection() async throws {
        try await checkQueuedRuleLaunches(initiallyQueued: 1, arrivingDuringActivation: 2)
    }

    private func checkQueuedRuleLaunches(initiallyQueued: Int, arrivingDuringActivation: Int) async throws {
        _ = NSApplication.shared
        let f = try ActivationQueueFixture()
        defer { f.cleanup() }
        let source = ControlledActivationApplication(processIdentifier: 43)
        f.panelFocus.applicationActivated(source)
        let window = EligoWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
        window.panelFocus = f.panelFocus
        let sheet = SimulatedEditorSheet()
        let editor = SimulatedEditorSheet()
        sheet.owner = window
        editor.owner = sheet
        f.workspace.withhold = true
        try f.installNormalRule()
        let direct = (1...(initiallyQueued + arrivingDuringActivation)).map { URL(string: "https://auto.example/\($0)")! }
        var late = direct.dropFirst(initiallyQueued)
        f.enqueue(1)
        for url in direct.prefix(initiallyQueued) { f.router.route(IncomingLink(url: url)) }
        await f.routeTasks[0].value
        try f.chooserView(0).onCancel?()

        for index in direct.indices {
            await (try XCTUnwrap(f.routeTasks.last)).value
            XCTAssertEqual(f.panels.count, 1)
            XCTAssertEqual(f.workspace.deliveredURLs, Array(direct.prefix(index + 1)))
            guard case .launching = f.router.phase else { return XCTFail("Expected direct launch") }
            XCTAssertFalse(window.canBecomeKey)
            XCTAssertFalse(f.panelFocus.allowsInput(.keyDown, in: editor))

            try XCTUnwrap(f.workspace.replies.last)(.success(nil))
            guard case .settlingActivation = f.router.phase else { return XCTFail("Expected activation wait") }
            XCTAssertFalse(f.panelFocus.allowsInput(.keyDown, in: editor))
            if let next = late.popFirst() {
                XCTAssertEqual(f.router.pendingCount, 0)
                f.router.route(IncomingLink(url: next))
                XCTAssertEqual(f.router.pendingCount, 1)
                XCTAssertEqual(f.workspace.deliveredURLs.count, index + 1)
            }
            f.clock.advance(to: f.clock.now + 5)
        }
        XCTAssertEqual(f.completed, direct.count + 1)
        XCTAssertNil(f.router.activeRequestID)
        XCTAssertEqual(source.activationCount, 0)
        XCTAssertTrue(window.canBecomeKey)
        XCTAssertTrue(f.panelFocus.allowsInput(.keyDown, in: editor))
    }

    func testIndependentRuleLaunchAfterQueueDrainsDoesNotInheritEditorProtection() async throws {
        let f = try ActivationQueueFixture()
        defer { f.cleanup() }
        try f.installNormalRule()
        let link = IncomingLink(url: URL(string: "https://auto.example/independent")!)
        f.enqueue(1)
        f.router.route(link)
        await f.routeTasks[0].value
        try f.chooserView(0).onCancel?()
        await (try XCTUnwrap(f.routeTasks.last)).value
        XCTAssertTrue(f.panelFocus.isHandingOff)
        f.clock.advance(to: 5)
        XCTAssertNil(f.router.activeRequestID)

        // No intervening click or application switch clears the previous handoff.
        f.router.route(link)
        await (try XCTUnwrap(f.routeTasks.last)).value
        guard case .settlingActivation = f.router.phase else { return XCTFail("Expected a new activation wait") }
        XCTAssertEqual(f.workspace.deliveredURLs, [link.url, link.url])
        XCTAssertFalse(f.panelFocus.isHandingOff)
        f.clock.advance(to: 10)
        XCTAssertEqual(f.completed, 3)
    }

    func testAutomaticRoutesCannotOverlapUnsettledActivationForTheSameProcess() async throws {
        let fixture = try ActivationQueueFixture()
        defer { fixture.cleanup() }
        try fixture.routingPreferences.replace(with: RoutingSettings(
            scope: .allDomains,
            rules: [DomainRule(matcher: try DomainMatcher(host: "auto.example", includesSubdomains: false), destinationID: fixture.privateDestination.id)],
            alwaysShowChooser: false
        ))
        fixture.system.application = ControlledActivationApplication()
        fixture.system.application?.activationResults = [true, true]
        for host in ["auto.example/1", "auto.example/2", "choose.example/3"] {
            fixture.router.route(IncomingLink(url: URL(string: "https://\(host)")!))
        }
        await fixture.routeTasks[0].value
        fixture.clock.advance(to: 2)
        await fixture.routeTasks.last?.value
        XCTAssertEqual(fixture.gecko.deliveredURLs.count, 1)
        XCTAssertEqual(fixture.system.application?.activationCount, 1)
        XCTAssertEqual(fixture.completed, 0)
        fixture.clock.advance(to: 5)
        fixture.system.application?.isActive = true
        fixture.confirmFocus()
        await fixture.routeTasks.last?.value
        await nextMainTurn()
        await fixture.routeTasks.last?.value
        XCTAssertEqual(fixture.gecko.deliveredURLs.count, 2)
        XCTAssertEqual(fixture.system.application?.activationCount, 1)
        XCTAssertEqual(fixture.panels.count, 1)
        XCTAssertNil(fixture.repository.recentBrowserIdentifier)
        try fixture.chooserView(0).onCancel?()
        XCTAssertEqual(fixture.completed, 3)
    }

    func testColdStartKeepsSecondAndThirdLinksOwnedByTheirPresentations() async throws {
        for count in [2, 3] {
            let fixture = try ActivationQueueFixture()
            defer { fixture.cleanup() }
            fixture.enqueue(count)
            await fixture.routeTasks[0].value
            let firstView = try fixture.chooserView(0)
            firstView.onSelect?(fixture.privateDestination)
            XCTAssertEqual(fixture.panels.count, 1)
            fixture.clock.advance(to: 0.1) // First retry still cannot discover the process.
            fixture.system.application = ControlledActivationApplication()
            fixture.clock.advance(to: 0.35)
            XCTAssertEqual(fixture.system.application?.activationCount, 1)
            XCTAssertEqual(fixture.panels.count, 1)
            fixture.clock.advance(to: 0.4)
            fixture.confirmFocus()
            await nextMainTurn()
            await fixture.routeTasks[1].value
            XCTAssertEqual(fixture.displayTimes, [0, 0.4])
            XCTAssertEqual(fixture.repository.recentBrowserIdentifier, fixture.browser.id)
            XCTAssertEqual(fixture.gecko.deliveredURLs.count, 1)
            fixture.chooser.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: fixture.panels[0]))
            firstView.onCancel?()
            fixture.clock.advance(to: 10)
            XCTAssertEqual(fixture.routeTasks.count, 2)
            XCTAssertEqual(fixture.system.application?.activationCount, 1)
            // The second link can still make its own explicit selection.
            fixture.system.application?.isActive = true
            let second = try fixture.chooserView(1)
            second.onSelect?(OpenDestination(browser: fixture.browser, mode: .normal))
            XCTAssertEqual(fixture.workspace.deliveredURLs, [URL(string: "https://example.com/2")!])
            if count == 3 {
                await nextMainTurn()
                await fixture.routeTasks[2].value
                XCTAssertEqual(fixture.panels.count, 3)
                second.onCancel?() // Old callbacks cannot consume link 3.
                let third = try fixture.chooserView(2)
                third.onCancel?() // Its own Escape/cancel is still effective.
            }
            XCTAssertEqual(fixture.completed, count)
        }
    }

    func testCeilingAndManualReleaseShowNextChooserWithoutWaitingForLateSystemEvents() async throws {
        for manual in [false, true] {
            let f = try ActivationQueueFixture()
            defer { f.cleanup() }
            f.system.application = ControlledActivationApplication()
            f.enqueue(3)
            await f.routeTasks[0].value
            try f.chooserView(0).onSelect?(f.privateDestination)
            guard case let .settlingActivation(token) = f.router.phase else { return XCTFail("Expected activation") }
            XCTAssertEqual(f.router.pendingCount, 2)
            f.clock.advance(to: 2)
            XCTAssertEqual(f.completed, 0)
            XCTAssertEqual(f.panels.count, 1)
            XCTAssertEqual(f.gecko.deliveredURLs.count, 1)
            XCTAssertNil(f.repository.recentBrowserIdentifier)
            if manual { f.activator.releaseManually(token: token) }
            else { f.clock.advance(to: 5) }
            XCTAssertEqual(f.repository.recentBrowserIdentifier, f.browser.id)
            let next = try XCTUnwrap(f.routeTasks.dropFirst().first)
            await next.value
            XCTAssertEqual(f.displayTimes, [0, manual ? 2 : 5])
            XCTAssertEqual(f.system.application?.activationCount, 1)
            f.confirmFocus()
            f.chooser.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: f.panels[1]))
            XCTAssertEqual(f.completed, 1)
            XCTAssertEqual(f.router.pendingCount, 1)
            f.activator.releaseManually(token: token)
            f.mouse.globalHandlers.last?(f.mouse.click(at: f.clock.now + 1))
            XCTAssertEqual(f.router.deferredLinkStore.items.map(\.link.url.absoluteString), ["https://example.com/2"])
            XCTAssertEqual(f.router.deferredLinkStore.items.first?.link.mayHaveBeenOpened, false)
            await f.routeTasks[2].value
            try f.chooserView(2).onCancel?()
            XCTAssertEqual(f.completed, 3)
            XCTAssertEqual(f.gecko.deliveredURLs.count, 1)
        }
    }

    func testNormalQueueFollowsDeliveredPIDWhenRecipientExitsBeforeOrAfterDiscovery() async throws {
        for alreadyExited in [true, false] {
            let fixture = try ActivationQueueFixture()
            defer { fixture.cleanup() }
            let recipient = NSRunningApplication.current
            let target = ControlledActivationApplication(processIdentifier: recipient.processIdentifier)
            target.isTerminated = alreadyExited
            let other = ControlledActivationApplication()
            fixture.system.application = other
            fixture.system.preferredApplications[recipient.processIdentifier] = target
            fixture.workspace.recipient = recipient
            let source = LinkSource.app(AppSender(name: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap", appURL: nil))
            fixture.enqueue(2, source: source)
            await fixture.routeTasks[0].value
            try fixture.chooserView(0).onSelect?(OpenDestination(browser: fixture.browser, mode: .normal))

            if !alreadyExited {
                fixture.system.emit(.terminated(bundleIdentifier: fixture.browser.bundleIdentifier, processIdentifier: other.processIdentifier))
                XCTAssertEqual(fixture.routeTasks.count, 1)
                fixture.system.emit(.terminated(bundleIdentifier: fixture.browser.bundleIdentifier, processIdentifier: target.processIdentifier))
            }
            guard case let .awaitingUser(context) = fixture.router.phase else { return XCTFail("Early exit must preserve the URL") }
            XCTAssertEqual(context.surface, .recovery)
            XCTAssertEqual(fixture.completed, 0)
            fixture.mouse.globalHandlers.last?(fixture.mouse.click(at: fixture.clock.now + 1))
            XCTAssertEqual(fixture.router.deferredLinkStore.items.map(\.link.url.absoluteString), ["https://example.com/1"])
            XCTAssertEqual(fixture.router.deferredLinkStore.items.first?.link.mayHaveBeenOpened, true,
                           "Target exit before activation may already have opened the link")
            XCTAssertEqual(fixture.router.deferredLinkStore.items.first?.link.source, source)
            let second = try XCTUnwrap(fixture.routeTasks.dropFirst().first)
            await second.value
            XCTAssertEqual(other.activationCount, 0)
            XCTAssertEqual(target.activationCount, alreadyExited ? 0 : 1)
            XCTAssertEqual(fixture.workspace.deliveredURLs.map(\.absoluteString), ["https://example.com/1"])
            try fixture.chooserView(2).onCancel?()
            XCTAssertEqual(fixture.completed, 2)
            let recalledPanel = try await recallOnlyDeferredLink(in: fixture)
            XCTAssertEqual(fixture.requests.last?.link.url.absoluteString, "https://example.com/1")
            XCTAssertEqual(fixture.requests.last?.link.source, source)
            XCTAssertEqual(fixture.requests.last?.link.mayHaveBeenOpened, true)
            try fixture.chooserView(recalledPanel).onCancel?()
        }
    }

    func testNormalForegroundHandoffIsImmediateWhenWarmAndGuardsLateColdActivation() async throws {
        for warm in [true, false] {
            let fixture = try ActivationQueueFixture()
            defer { fixture.cleanup() }
            if warm {
                fixture.system.application = ControlledActivationApplication()
                fixture.system.application?.isActive = true
            }
            fixture.enqueue(2)
            await fixture.routeTasks[0].value
            try fixture.chooserView(0).onSelect?(OpenDestination(browser: fixture.browser, mode: .normal))
            if !warm {
                fixture.clock.advance(to: 2)
                // Normal URL delivery now allows OS activation. Its late handoff
                // can still steal focus, even when Eligo has not found the process.
                XCTAssertEqual(fixture.routeTasks.count, 1)
                XCTAssertEqual(fixture.panels.count, 1)
                XCTAssertEqual(fixture.completed, 0)
                XCTAssertEqual(fixture.workspace.deliveredURLs.count, 1)
                fixture.clock.advance(to: 5)
                fixture.system.application = ControlledActivationApplication()
                fixture.confirmFocus()
            }
            await nextMainTurn()
            XCTAssertEqual(fixture.routeTasks.count, 2)
            let nextTask = try XCTUnwrap(fixture.routeTasks.dropFirst().first)
            await nextTask.value
            XCTAssertEqual(fixture.displayTimes, [0, warm ? 0 : 5])
            XCTAssertEqual(fixture.workspace.deliveredURLs.count, 1)
            try fixture.chooserView(1).onCancel?()
            XCTAssertEqual(fixture.completed, 2)
        }
    }

    func testMissingWorkspaceCallbackAndLateSuccessCannotResendOrConsumeQueuedLink() async throws {
        let f = try ActivationQueueFixture()
        defer { f.cleanup() }
        f.workspace.withhold = true
        f.enqueue(2)
        await f.routeTasks[0].value
        let destination = OpenDestination(browser: f.browser, mode: .normal)
        try f.chooserView(0).onSelect?(destination)
        guard case let .launching(first) = f.router.phase else { return XCTFail("Expected launch") }
        f.clock.advance(to: 4)
        guard case let .awaitingUser(context) = f.router.phase else { return XCTFail("Expected recovery") }
        XCTAssertEqual(context.surface, .recovery)
        let recovery = try XCTUnwrap(f.panels.last)
        XCTAssertNotNil(findLabel(containing: "Firefox opened the link in Normal mode", in: recovery.contentView))
        XCTAssertEqual(findButton("Open Again", in: recovery.contentView)?.keyEquivalent, "")
        XCTAssertEqual(findButton("Choose Another Browser", in: recovery.contentView)?.keyEquivalent, "\r")
        XCTAssertNotNil(findButton("Copy Link and Open Settings", in: recovery.contentView))
        f.workspace.replies[0](.success(.current))
        f.clock.advance(to: 40)
        XCTAssertEqual(f.workspace.deliveredURLs.count, 1)
        XCTAssertEqual(f.completed, 0)
        XCTAssertEqual(f.panels.count, 2)
        try XCTUnwrap(findButton("Open Again", in: recovery.contentView)).performClick(nil)
        guard case let .launching(second) = f.router.phase else { return XCTFail("Expected explicit new launch") }
        XCTAssertNotEqual(first, second)
        f.workspace.replies[1](.success(nil))
        guard case .settlingActivation = f.router.phase else { return XCTFail("Expected independent activation") }
        f.clock.advance(to: 44)
        guard case .settlingActivation = f.router.phase else { return XCTFail("Consumed launch timer must not reopen recovery") }
        f.clock.advance(to: 45)
        let next = try XCTUnwrap(f.routeTasks.dropFirst().first)
        await next.value
        f.workspace.replies[0](.success(nil))
        f.workspace.replies[1](.success(nil))
        XCTAssertEqual(f.completed, 1)
        XCTAssertEqual(f.workspace.deliveredURLs.map(\.absoluteString), Array(repeating: "https://example.com/1", count: 2))
        try f.chooserView(2).onCancel?()
        XCTAssertEqual(f.completed, 2)
    }

    func testUnknownDeliveryReturnChoosesAnotherBrowserWithoutResending() async throws {
        for modifiers: NSEvent.ModifierFlags in [[], .command] {
            let f = try ActivationQueueFixture()
            defer { f.cleanup() }
            f.workspace.withhold = true
            f.enqueue(2)
            await f.routeTasks[0].value
            let requestID = f.router.activeRequestID
            try f.chooserView(0).onSelect?(OpenDestination(browser: f.browser, mode: .normal))
            f.clock.advance(to: 4)
            let recovery = try XCTUnwrap(f.panels.last)
            recovery.sendEvent(chooserKeyEvent(keyCode: 36, characters: "\r", modifiers: modifiers, windowNumber: recovery.windowNumber))
            XCTAssertEqual(f.router.activeRequestID, requestID)
            XCTAssertEqual(f.router.pendingCount, 1)
            XCTAssertEqual(f.workspace.deliveredURLs.count, 1)
            XCTAssertEqual(f.completed, 0)
            try f.chooserView(2).onCancel?()
            await f.routeTasks[1].value
            try f.chooserView(3).onCancel?()
        }
    }

    func testDelayedWorkspaceDeliveryKeepsRecoveryAndOnlyOpenAgainDeliversTwice() async throws {
        let native = try await makeWorkspaceForwardingFixture(showsWindows: true)
        let started = try await openWorkspaceFixture(native.appURL, arguments: [], newInstance: false)
        let recipient = try XCTUnwrap(started.get())
        _ = try await native.record(for: recipient)
        let file = native.appURL.deletingLastPathComponent().appendingPathComponent("late.html")
        try Data("<title>Late delivery</title>".utf8).write(to: file)
        let browser = Browser(name: "Workspace Forwarding Fixture", bundleIdentifier: native.bundleIdentifier, appURL: native.appURL, priority: 0)
        let f = try ActivationQueueFixture(browser: browser)
        defer { f.panels.forEach { $0.orderOut(nil) }; f.cleanup() }
        f.displaysWindows = true
        f.activator = NSRunningApplicationActivator()
        let workspace = NSWorkspaceOpener()
        var submissions = 0
        var holdFirstReply = true
        var releaseReply: (() -> Void)?
        let delayedReply = NSWorkspaceOpener(openURLRequest: { urls, appURL, _, reply in
            submissions += 1
            let first = submissions == 1
            workspace.openURLs(urls, withApplicationAt: appURL) { result in
                if first && holdFirstReply { releaseReply = { reply(result) } }
                else { reply(result) }
            }
        })
        f.launcher = BrowserLauncher(workspace: delayedReply)
        f.router.route(IncomingLink(url: file))
        f.router.route(IncomingLink(url: URL(string: "https://example.com/next")!))
        await f.routeTasks[0].value
        let firstID = try XCTUnwrap(f.router.activeRequestID)

        // Suspend only this test's registered recipient. LaunchServices receives the real open immediately.
        let pid = recipient.processIdentifier
        guard kill(pid, SIGSTOP) == 0 else { return XCTFail("Could not suspend fixture PID \(pid)") }
        var suspended = true
        defer { if suspended { kill(pid, SIGCONT) } }
        let start = ContinuousClock.now
        try f.chooserView(0).onSelect?(OpenDestination(browser: browser, mode: .normal))
        let recovered = try await waitUntil(timeout: 7) {
            if case let .awaitingUser(context) = f.router.phase { return context.surface == .recovery }
            return false
        }
        XCTAssertTrue(recovered)
        XCTAssertGreaterThanOrEqual(start.duration(to: .now), .seconds(4))
        let panel = try XCTUnwrap(f.panels.last)
        let again = try XCTUnwrap(findButton("Open Again", in: panel.contentView))
        guard kill(pid, SIGCONT) == 0 else { return XCTFail("Could not resume fixture PID \(pid)") }
        suspended = false
        holdFirstReply = false
        releaseReply?()
        let firstReceipt = try await native.receivedURLs(for: recipient)
        XCTAssertEqual(firstReceipt.map { $0.resolvingSymlinksInPath() }, [file.resolvingSymlinksInPath()])
        let becameFrontmost = try await waitUntil(timeout: 4) { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }
        XCTAssertTrue(becameFrontmost, "Frontmost PID \(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1), receiver \(pid), policy \(recipient.activationPolicy.rawValue)")
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertTrue(f.panels.last === panel)
        XCTAssertEqual(f.router.activeRequestID, firstID)
        XCTAssertEqual(f.router.pendingCount, 1)
        guard case let .awaitingUser(context) = f.router.phase, context.surface == .recovery else {
            return XCTFail("Late delivery must preserve the same recovery")
        }
        XCTAssertNil(f.repository.recentBrowserIdentifier)
        XCTAssertEqual(submissions, 1)
        XCTAssertFalse(context.isInFront())
        context.bringToFront()
        XCTAssertTrue(panel.isKeyWindow)
        XCTAssertEqual(f.panels.count, 3)
        XCTAssertTrue(f.panels.last === panel)
        XCTAssertEqual(f.router.activeRequestID, firstID)
        XCTAssertEqual(submissions, 1)
        again.performClick(nil)
        let receipts = try await native.receivedURLs(for: recipient, count: 2)
        XCTAssertEqual(receipts.map { $0.resolvingSymlinksInPath() }, Array(repeating: file.resolvingSymlinksInPath(), count: 2))
        let advanced = try await waitUntil(timeout: 5) { f.routeTasks.count == 2 }
        XCTAssertTrue(advanced)
        let next = try XCTUnwrap(f.routeTasks.dropFirst().first)
        await next.value
        XCTAssertEqual(submissions, 2)
        XCTAssertEqual(f.completed, 1)
        XCTAssertEqual(f.repository.recentBrowserIdentifier, browser.id)
        XCTAssertEqual(f.panels.count, 4)
        try f.chooserView(3).onCancel?()
        XCTAssertEqual(f.completed, 2)
    }

    func testColdChildExitShowsUnknownRecoveryOnlyWhenNoInstanceTakesOver() async throws {
        for before in [true, false] {
            for (survivor, record, diagnostic) in [(false, ProcessTerminationRecord(reason: .exit, status: 0), nil as String?),
                                                  (true, .init(reason: .exit, status: 0), nil),
                                                  (false, .init(reason: .exit, status: 27), "Exit code 27."),
                                                  (false, .init(reason: .uncaughtSignal, status: 9), "Terminated by signal 9.")] {
                let f = try ActivationQueueFixture()
                defer { f.cleanup() }
                let observation = ColdLaunchProcessObservation()
                f.gecko.observation = observation
                if survivor {
                    f.system.application = ControlledActivationApplication(processIdentifier: 89)
                    f.system.application?.isActive = true
                }
                if before { observation.record(record) }
                f.enqueue(2)
                await f.routeTasks[0].value
                try f.chooserView(0).onSelect?(f.privateDestination)
                if !before { observation.record(record) }
                if !survivor {
                    guard case let .awaitingUser(context) = f.router.phase else { return XCTFail("Expected unknown delivery") }
                    XCTAssertEqual(context.surface, .recovery)
                    XCTAssertEqual(f.completed, 0)
                    XCTAssertNotNil(findButton("Open Again", in: f.panels.last?.contentView))
                    XCTAssertNil(f.repository.recentBrowserIdentifier)
                    XCTAssertNotNil(findLabel(containing: "Firefox opened the link in Private mode", in: f.panels.last?.contentView))
                    if let diagnostic {
                        let label = findLabel(containing: diagnostic, in: f.panels.last?.contentView)
                        XCTAssertNotNil(label)
                    }
                    try XCTUnwrap(findButton("Cancel", in: f.panels.last?.contentView)).performClick(nil)
                }
                await nextMainTurn()
                await f.routeTasks.last?.value
                XCTAssertEqual(f.completed, 1)
                XCTAssertEqual(f.gecko.deliveredURLs.count, 1)
                try f.chooserView(survivor ? 1 : 2).onCancel?()
                XCTAssertEqual(f.completed, 2)
            }
        }
    }

    func testCopyAndOpenSettingsRequiresASuccessfulWriteAndAllowsReentrantLink() async throws {
        let f = try ActivationQueueFixture()
        defer { f.cleanup() }
        let firstURL = "https://example.com/1"
        var opened = 0
        f.settingsOpened = {
            XCTAssertEqual(f.board.pasteboard.string(forType: .string), firstURL)
            XCTAssertEqual(f.completed, 0)
            opened += 1
            f.router.route(IncomingLink(url: URL(string: "https://help.example/")!))
        }
        f.gecko.succeeds = false
        f.enqueue(1)
        await f.routeTasks[0].value
        try f.chooserView(0).onSelect?(f.privateDestination)
        let recovery = try XCTUnwrap(f.panels.last)
        let settings = try XCTUnwrap(findButton("Copy Link and Open Settings", in: recovery.contentView))
        let id = try XCTUnwrap(f.router.activeRequestID)
        let warning = try XCTUnwrap(findLabel(containing: "Could not copy the link", in: recovery.contentView))
        XCTAssertTrue(warning.isHidden)
        f.board.rejectWrite = true
        settings.performClick(nil)
        XCTAssertEqual(opened, 0)
        XCTAssertEqual(f.router.activeRequestID, id)
        guard case let .awaitingUser(context) = f.router.phase else { return XCTFail("Copy failure must retain recovery") }
        XCTAssertEqual(context.surface, .recovery)
        XCTAssertTrue(f.panels.last === recovery)
        XCTAssertFalse(warning.isHidden)
        f.board.rejectWrite = false
        let copyButton = try XCTUnwrap(findButton("chooser.copyLink", in: recovery.contentView))
        copyButton.performClick(nil)
        XCTAssertEqual(f.board.pasteboard.string(forType: .string), firstURL)
        XCTAssertTrue(warning.isHidden)
        XCTAssertEqual(f.router.activeRequestID, id)
        XCTAssertEqual(opened, 0)
        settings.performClick(nil)
        XCTAssertEqual(opened, 1)
        XCTAssertEqual(f.completed, 1)
        let next = try XCTUnwrap(f.routeTasks.dropFirst().first)
        await next.value
        XCTAssertEqual(f.requests.last?.link.url.host, "help.example")
        XCTAssertNotEqual(f.router.activeRequestID, id)
        f.board.pasteboard.clearContents()
        f.board.pasteboard.setString("new clipboard value", forType: .string)
        settings.performClick(nil)
        XCTAssertEqual(f.board.pasteboard.string(forType: .string), "new clipboard value")
        XCTAssertEqual(opened, 1)
        try f.chooserView(2).onCancel?()
        XCTAssertEqual(f.completed, 2)
        f.settingsOpened = nil
    }

    func testMenuRestoresInvisibleChooserAndDeliversTheSameLinkInEitherMode() async throws {
        _ = NSApplication.shared
        for isPrivate in [false, true] {
            let f = try ActivationQueueFixture()
            defer { f.cleanup() }
            let controller = MenuBarController(onOpenSettings: {}, onRescanBrowsers: {}, onHelpSetDefaultBrowser: {},
                onOpenAbout: {}, onShowWelcomeGuide: {}, routingPreferencesStore: f.routingPreferences,
                appLanguageStore: makeEnglishAppLanguageStore(), updateChecker: makeThrowawayTestUpdateChecker(),
                router: f.router, activator: f.activator, statusItem: NSStatusItem(), onQuit: {})
            let menu = controller.menu
            let link = IncomingLink(url: URL(string: "https://example.com/recall")!)
            let deferred = f.router.deferLink(link)
            controller.menuNeedsUpdate(menu)
            let row = try XCTUnwrap(menu.items.first { ($0.representedObject as? DeferredID) == deferred.id })
            menu.performActionForItem(at: menu.index(of: row))
            let routing = try XCTUnwrap(f.routeTasks.first)
            await routing.value
            let request = try XCTUnwrap(f.router.activeRequestID)
            let panel = try XCTUnwrap(f.panels.first)
            f.presentedPanel = nil
            let enter = chooserKeyEvent(keyCode: 36, characters: "\r", modifiers: isPrivate ? .shift : [],
                                        windowNumber: panel.windowNumber)
            panel.sendEvent(enter)
            XCTAssertTrue(f.gecko.deliveredURLs.isEmpty && f.workspace.deliveredURLs.isEmpty)
            controller.menuNeedsUpdate(menu)
            let recall = try XCTUnwrap(menu.item(withTitle: "Return to Pending Link"))
            menu.performActionForItem(at: menu.index(of: recall))
            XCTAssertTrue(f.presentedPanel === panel)
            XCTAssertEqual(f.router.activeRequestID, request)
            XCTAssertTrue(f.router.deferredLinkStore.items.isEmpty)
            panel.sendEvent(enter)
            XCTAssertEqual(f.workspace.deliveredURLs, isPrivate ? [] : [link.url])
            XCTAssertEqual(f.gecko.deliveredURLs, isPrivate ? [link.url.absoluteString] : [])
            // The workspace can accept a launch before the recipient registers.
            f.system.application = ControlledActivationApplication()
            f.confirmFocus()
            await nextMainTurn()
            XCTAssertEqual(f.completed, 1)
            XCTAssertNil(f.router.activeRequestID)
        }
    }

    func testMenuActionsFollowLiveRequestSurfaceAndRejectStaleActivationToken() async throws {
        let f = try ActivationQueueFixture()
        defer { f.cleanup() }
        let controller = MenuBarController(onOpenSettings: {}, onRescanBrowsers: {}, onHelpSetDefaultBrowser: {},
            onOpenAbout: {}, onShowWelcomeGuide: {}, routingPreferencesStore: f.routingPreferences,
            appLanguageStore: makeEnglishAppLanguageStore(), updateChecker: makeThrowawayTestUpdateChecker(), router: f.router, activator: f.activator, onQuit: {})
        let menu = controller.menu
        let stop = "Stop Waiting for Browser Activation and Continue"
        let recall = "Return to Pending Link"
        f.enqueue(3)
        await f.routeTasks[0].value
        controller.menuNeedsUpdate(menu)
        XCTAssertNotNil(menu.item(withTitle: "3 links waiting"))
        XCTAssertNil(menu.item(withTitle: stop))
        let returnItem = try XCTUnwrap(menu.item(withTitle: recall))
        menu.performActionForItem(at: menu.index(of: returnItem))
        XCTAssertTrue(f.panels.first === f.panels.last)
        try f.chooserView(0).onSelect?(f.privateDestination)
        XCTAssertNil(menu.item(withTitle: recall))
        let oldStop = try XCTUnwrap(menu.item(withTitle: stop))
        menu.performActionForItem(at: menu.index(of: oldStop))
        await f.routeTasks[1].value
        XCTAssertEqual(f.completed, 1)
        XCTAssertNotNil(menu.item(withTitle: "2 links waiting"))
        XCTAssertNil(menu.item(withTitle: stop))
        try f.chooserView(f.panels.count - 1).onSelect?(f.privateDestination)
        NSApp.sendAction(try XCTUnwrap(oldStop.action), to: oldStop.target, from: oldStop)
        XCTAssertEqual(f.completed, 1)
        let current = try XCTUnwrap(menu.item(withTitle: stop))
        menu.performActionForItem(at: menu.index(of: current))
        await f.routeTasks[2].value
        try f.chooserView(f.panels.count - 1).onCancel?()
        XCTAssertEqual(f.completed, 3)
        XCTAssertNil(menu.item(withTitle: recall))
        XCTAssertNil(menu.item(withTitle: stop))
    }

    private func nextMainTurn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func findLabel(containing text: String, in view: NSView?) -> NSTextField? {
        if let label = view as? NSTextField, label.stringValue.contains(text) { return label }
        return view?.subviews.lazy.compactMap { self.findLabel(containing: text, in: $0) }.first
    }

    private func recallOnlyDeferredLink(in fixture: ActivationQueueFixture) async throws -> Int {
        XCTAssertEqual(fixture.router.deferredLinkStore.items.count, 1)
        let id = try XCTUnwrap(fixture.router.deferredLinkStore.items.first?.id)
        XCTAssertTrue(fixture.router.recallDeferredLink(id: id))
        XCTAssertEqual(fixture.requests.last?.explicitDecisionRequired, true)
        await (try XCTUnwrap(fixture.routeTasks.last)).value
        return fixture.panels.count - 1
    }

    private func deferredItems(in menu: NSMenu) -> [NSMenuItem] {
        menu.items.filter { $0.representedObject is DeferredID }
    }

    private func findButton(_ titleOrIdentifier: String, in view: NSView?) -> NSButton? {
        if let button = view as? NSButton, button.title == titleOrIdentifier || button.accessibilityIdentifier() == titleOrIdentifier { return button }
        return view?.subviews.lazy.compactMap { self.findButton(titleOrIdentifier, in: $0) }.first
    }

    func testLocalHTMLFilesOpenNormallyOrPrivatelyThroughChooserAndKeyboard() async throws {
        enum Action: CaseIterable { case normal, privateButton, shiftReturn, shiftDigit }
        let files = [
            URL(fileURLWithPath: "/tmp/Eligo example.html"),
            URL(fileURLWithPath: "/tmp/Eligo example.htm"),
            URL(fileURLWithPath: "/tmp/Eligo example.xhtml"),
            try XCTUnwrap(URL(string: "file://LOCALHOST/tmp/Eligo%20example.HTML?preview=1#top"))
        ]
        for file in files {
            for action in Action.allCases {
                let f = try ActivationQueueFixture()
                defer { f.cleanup() }
                f.router.route(IncomingLink(url: file))
                let task = try XCTUnwrap(f.routeTasks.first)
                await task.value
                let panel = try XCTUnwrap(f.panels.first)
                let view = try f.chooserView(0)
                let row = try XCTUnwrap(browserChooserRows(in: view).first)
                let button = try XCTUnwrap(browserChooserPrivateButton(in: row))
                XCTAssertNil(button.menu)
                switch action {
                case .normal:
                    panel.sendEvent(chooserKeyEvent(keyCode: 36, characters: "\r", windowNumber: panel.windowNumber))
                case .privateButton:
                    button.performClick(nil)
                case .shiftReturn:
                    panel.sendEvent(chooserKeyEvent(keyCode: 36, characters: "\r", modifiers: .shift, windowNumber: panel.windowNumber))
                case .shiftDigit:
                    panel.sendEvent(chooserKeyEvent(keyCode: 18, characters: "!", modifiers: .shift, windowNumber: panel.windowNumber))
                }
                XCTAssertEqual(f.gecko.deliveredURLs, action == .normal ? [] : [file.absoluteString])
                XCTAssertEqual(f.workspace.deliveredURLs, action == .normal ? [file] : [])
                XCTAssertEqual(f.panels.count, 1)
                f.clock.advance(to: 5)
                XCTAssertEqual(f.completed, 1)
            }
        }
    }

    func testRemoteAndRelativeHTMLFilesKeepOnlyNormalOpening() async throws {
        let files = [
            try XCTUnwrap(URL(string: "file://server/share/a.html")),
            try XCTUnwrap(URL(string: "file:relative.html")),
            try XCTUnwrap(NSURL(string: "file:dir/relative%2EHTM?preview=1#top")) as URL
        ]
        for file in files {
            let f = try ActivationQueueFixture()
            defer { f.cleanup() }
            f.router.route(IncomingLink(url: file))
            let task = try XCTUnwrap(f.routeTasks.first, file.absoluteString)
            await task.value
            let panel = try XCTUnwrap(f.panels.first)
            let view = try f.chooserView(0)
            let row = try XCTUnwrap(browserChooserRows(in: view).first)
            XCTAssertNil(browserChooserPrivateButton(in: row))
            for (key, characters) in [(UInt16(36), "\r"), (18, "!")] {
                panel.sendEvent(chooserKeyEvent(keyCode: key, characters: characters, modifiers: .shift, windowNumber: panel.windowNumber))
            }
            XCTAssertTrue(f.gecko.deliveredURLs.isEmpty)
            XCTAssertTrue(f.workspace.deliveredURLs.isEmpty)
            XCTAssertEqual(f.panels.count, 1)
            panel.sendEvent(chooserKeyEvent(keyCode: 36, characters: "\r", windowNumber: panel.windowNumber))
            XCTAssertEqual(f.workspace.deliveredURLs, [file])
            f.clock.advance(to: 5)
            XCTAssertEqual(f.completed, 1)
        }
    }

    func testReturnEnablesTheBrowserAndKeepsTheOriginalLinkInTheChooser() async throws {
        let f = try ActivationQueueFixture(initiallyEnabled: false)
        defer { f.cleanup() }
        f.enqueue(1)
        await f.routeTasks[0].value
        let panel = try XCTUnwrap(f.panels.first)
        let enable = try XCTUnwrap(findButton("Enable Firefox", in: panel.contentView))
        XCTAssertEqual(enable.keyEquivalent, "\r")
        XCTAssertTrue(panel.performKeyEquivalent(with: chooserKeyEvent(keyCode: 36, characters: "\r", windowNumber: panel.windowNumber)))
        await waitForBrowserCondition { f.panels.count == 2 }
        XCTAssertEqual(f.completed, 0)
        XCTAssertEqual(f.repository.enabledBrowsers.map(\.id), [f.browser.id])
        let followUp = try XCTUnwrap(f.panels.dropFirst().first)
        try XCTUnwrap(browserChooserView(in: followUp.contentView)).onCancel?()
        XCTAssertEqual(f.completed, 1)
    }

    func testFailedPrivateDeliveryKeepsRecoveryAndDoesNotRecordRecentOrActivate() async throws {
        let fixture = try ActivationQueueFixture()
        defer { fixture.cleanup() }
        fixture.gecko.succeeds = false
        let source = LinkSource.app(AppSender(name: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap", appURL: nil))
        fixture.enqueue(2, source: source)
        await fixture.routeTasks[0].value
        try fixture.chooserView(0).onSelect?(fixture.privateDestination)
        XCTAssertEqual(fixture.panels.count, 2) // Existing launch-failure recovery, not link 2.
        XCTAssertEqual(fixture.completed, 0)
        XCTAssertNil(fixture.repository.recentBrowserIdentifier)
        XCTAssertTrue(fixture.system.observers.isEmpty)
        XCTAssertTrue(fixture.workspace.deliveredURLs.isEmpty)
        fixture.chooser.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: fixture.panels[1]))
        XCTAssertEqual(fixture.completed, 0)
        XCTAssertEqual(fixture.panels.count, 2)
        fixture.clock.advance(to: 20)
        XCTAssertEqual(fixture.routeTasks.count, 1)
        fixture.mouse.globalHandlers.last?(fixture.mouse.click(at: fixture.clock.now + 1))
        XCTAssertEqual(fixture.router.deferredLinkStore.items.map(\.link.url.absoluteString), ["https://example.com/1"])
        XCTAssertEqual(fixture.router.deferredLinkStore.items.first?.link.mayHaveBeenOpened, false,
                       "A failed-before-delivery recovery has no evidence that the link opened")
        XCTAssertEqual(fixture.router.deferredLinkStore.items.first?.link.source, source)
        await fixture.routeTasks[1].value
        try fixture.chooserView(2).onCancel?()
        XCTAssertEqual(fixture.completed, 2)
        let recalledPanel = try await recallOnlyDeferredLink(in: fixture)
        XCTAssertEqual(fixture.requests.last?.link.url.absoluteString, "https://example.com/1")
        XCTAssertEqual(fixture.requests.last?.link.source, source)
        XCTAssertEqual(fixture.requests.last?.link.mayHaveBeenOpened, false)
        try fixture.chooserView(recalledPanel).onCancel?()
    }

    func testUnknownDeliveryOutsideClickDefersWithMayHaveBeenOpenedAndShowsNextLink() async throws {
        let f = try ActivationQueueFixture()
        defer { f.cleanup() }
        f.workspace.withhold = true
        let source = LinkSource.app(AppSender(name: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap", appURL: nil))
        f.enqueue(2, source: source)
        await f.routeTasks[0].value
        try f.chooserView(0).onSelect?(OpenDestination(browser: f.browser, mode: .normal))
        f.clock.advance(to: 4)
        guard case let .awaitingUser(context) = f.router.phase else { return XCTFail("Expected recovery") }
        XCTAssertEqual(context.surface, .recovery)

        f.mouse.globalHandlers.last?(f.mouse.click(at: f.clock.now + 1))

        let firstDeferred = try XCTUnwrap(f.router.deferredLinkStore.items.first)
        XCTAssertEqual(firstDeferred.link.url.absoluteString, "https://example.com/1")
        XCTAssertEqual(firstDeferred.link.source, source)
        XCTAssertEqual(firstDeferred.link.mayHaveBeenOpened, true)
        XCTAssertEqual(f.router.deferredLinkStore.items.count, 1)
        await f.routeTasks[1].value
        XCTAssertEqual(f.requests.last?.link.url.absoluteString, "https://example.com/2")
        try f.chooserView(2).onCancel?()
        XCTAssertEqual(f.completed, 2)

        let recalledPanel = try await recallOnlyDeferredLink(in: f)
        XCTAssertEqual(f.requests.last?.link.url.absoluteString, "https://example.com/1")
        XCTAssertEqual(f.requests.last?.link.source, source)
        XCTAssertEqual(f.requests.last?.link.mayHaveBeenOpened, true)
        XCTAssertNotNil(findLabel(
            containing: "This link may already have been opened; choosing a browser will request it again.",
            in: f.panels[recalledPanel].contentView
        ))

        let panelsBeforeRedefer = f.panels.count
        f.mouse.globalHandlers.last?(f.mouse.click(at: f.clock.now + 2))

        let redeferred = try XCTUnwrap(f.router.deferredLinkStore.items.first)
        XCTAssertEqual(f.router.deferredLinkStore.items.count, 1)
        XCTAssertNotEqual(redeferred.id, firstDeferred.id)
        XCTAssertEqual(redeferred.link.mayHaveBeenOpened, true)
        XCTAssertEqual(f.panels.count, panelsBeforeRedefer)

        let secondRecallPanel = try await recallOnlyDeferredLink(in: f)
        XCTAssertNotNil(findLabel(
            containing: "This link may already have been opened; choosing a browser will request it again.",
            in: f.panels[secondRecallPanel].contentView
        ))
        try f.chooserView(secondRecallPanel).onCancel?()
        XCTAssertTrue(f.router.deferredLinkStore.items.isEmpty)
    }

    func testUnknownDeliveryChooseAnotherBrowserHidesWarningUntilDeferredAndRecalled() async throws {
        let f = try ActivationQueueFixture()
        defer { f.cleanup() }
        f.workspace.withhold = true
        f.enqueue(1)
        await f.routeTasks[0].value
        try f.chooserView(0).onSelect?(OpenDestination(browser: f.browser, mode: .normal))
        f.clock.advance(to: 4)
        guard case let .awaitingUser(context) = f.router.phase else { return XCTFail("Expected recovery") }
        XCTAssertEqual(context.surface, .recovery)
        let warning = "This link may already have been opened; choosing a browser will request it again."

        let recoveryPanel = try XCTUnwrap(f.panels.last)
        let chooseAnother = try XCTUnwrap(findButton("Choose Another Browser", in: recoveryPanel.contentView))
        chooseAnother.performClick(nil)
        let continuousPanel = f.panels.count - 1
        XCTAssertNil(findLabel(containing: warning, in: f.panels[continuousPanel].contentView),
                     "Continuing the same recovery flow is not a recall")

        f.mouse.globalHandlers.last?(f.mouse.click(at: f.clock.now + 1))
        XCTAssertEqual(f.router.deferredLinkStore.items.first?.link.mayHaveBeenOpened, true)

        let recalledPanel = try await recallOnlyDeferredLink(in: f)
        XCTAssertNotNil(findLabel(containing: warning, in: f.panels[recalledPanel].contentView))
        try f.chooserView(recalledPanel).onCancel?()
    }

    func testDeferredLinkDoesNotAutoOpenWhenBArrivesAndRequiresRecallAndUserChoice() async throws {
        let f = try ActivationQueueFixture()
        defer { f.cleanup() }
        f.enqueue(1)
        await f.routeTasks[0].value
        let firstView = try f.chooserView(0)
        let staleSelect = firstView.onSelect
        let deferredURL = "https://example.com/1"

        f.mouse.globalHandlers.last?(f.mouse.click(at: f.clock.now + 1))

        XCTAssertEqual(f.router.deferredLinkStore.items.map(\.link.url.absoluteString), [deferredURL])
        XCTAssertEqual(f.router.deferredLinkStore.items.count, 1)
        XCTAssertTrue(f.workspace.deliveredURLs.isEmpty)
        XCTAssertTrue(f.gecko.deliveredURLs.isEmpty)
        staleSelect?(f.privateDestination)
        XCTAssertTrue(f.workspace.deliveredURLs.isEmpty)
        XCTAssertTrue(f.gecko.deliveredURLs.isEmpty)

        f.router.route(IncomingLink(url: URL(string: "https://example.com/2")!))
        XCTAssertEqual(f.requests.last?.link.url.absoluteString, "https://example.com/2")
        await (try XCTUnwrap(f.routeTasks.last)).value
        XCTAssertEqual(f.panels.count, 2)
        XCTAssertTrue(f.workspace.deliveredURLs.isEmpty)
        XCTAssertTrue(f.gecko.deliveredURLs.isEmpty)
        try f.chooserView(1).onCancel?()

        let matcher = try DomainMatcher(host: "example.com", includesSubdomains: false)
        try f.routingPreferences.replace(with: RoutingSettings(
            scope: .allDomains,
            rules: [DomainRule(matcher: matcher, destinationID: OpenDestinationID(browserID: f.browser.id, mode: .privateBrowsing))],
            alwaysShowChooser: false
        ))
        let deferredID = try XCTUnwrap(f.router.deferredLinkStore.items.first?.id)
        XCTAssertTrue(f.router.recallDeferredLink(id: deferredID))
        XCTAssertEqual(f.requests.last?.link.url.absoluteString, deferredURL)
        XCTAssertEqual(f.requests.last?.explicitDecisionRequired, true)
        await (try XCTUnwrap(f.routeTasks.last)).value

        XCTAssertEqual(f.panels.count, 3)
        XCTAssertTrue(f.workspace.deliveredURLs.isEmpty, "A rule match must not auto-open the recalled link")
        XCTAssertTrue(f.gecko.deliveredURLs.isEmpty, "A rule match must not auto-open the recalled link")
        try f.chooserView(2).onSelect?(f.privateDestination)
        XCTAssertEqual(f.gecko.deliveredURLs, [deferredURL])
        f.confirmFocus()
    }

    func testCancelButtonDiscardsOnlyCurrentLinkAndAdvancesTheQueue() async throws {
        try await checkCancelWithQueuedLink { f, panel in
            let click = f.mouse.click(in: panel, at: f.clock.now + 1)
            XCTAssertTrue(click.window === panel, "The mouse event must resolve to the displayed chooser window")
            XCTAssertTrue(f.mouse.localHandlers.last?(click) === click)
            f.mouse.globalHandlers.last?(click)
        }
    }

    func testCancelButtonDiscardsFileAndAdvancesTheQueueEvenWithPinnedPreview() async throws {
        try await checkCancelWithQueuedLink { _, panel in
            try XCTUnwrap(findButton("chooser.expandLink", in: panel.contentView)).performClick(nil)
            XCTAssertNotNil(panel.childWindows?.first)
        }
    }

    private func checkCancelWithQueuedLink(prepare: (ActivationQueueFixture, NSPanel) throws -> Void) async throws {
        let f = try ActivationQueueFixture()
        defer { f.cleanup() }
        let saved = f.router.deferLink(IncomingLink(url: URL(string: "https://example.com/saved")!))
        let next = IncomingLink(url: URL(string: "https://example.com/next")!)
        f.router.route(IncomingLink(url: URL(fileURLWithPath: "/tmp/local.html")))
        f.router.route(next)
        await (try XCTUnwrap(f.routeTasks.first)).value
        let panel = try XCTUnwrap(f.panels.first)
        XCTAssertNil(findButton("chooser.createRule", in: panel.contentView))
        let cancel = try XCTUnwrap(findButton("chooser.cancel", in: panel.contentView))
        try prepare(f, panel)
        XCTAssertEqual(f.completed, 0)
        let point = cancel.convert(NSPoint(x: cancel.bounds.midX, y: cancel.bounds.midY), to: nil)
        XCTAssertTrue(panel.contentView?.hitTest(point) === cancel)
        cancel.performClick(nil)

        XCTAssertNil(panel.childWindows?.first)
        XCTAssertEqual(f.completed, 1)
        XCTAssertEqual(f.requests.last?.link, next)
        await (try XCTUnwrap(f.routeTasks.last)).value
        XCTAssertFalse(cancel.accessibilityPerformPress())
        XCTAssertEqual(f.completed, 1)
        let nextCancel = try XCTUnwrap(findButton("chooser.cancel", in: f.panels.last?.contentView))
        XCTAssertTrue(nextCancel.accessibilityPerformPress())
        XCTAssertEqual(f.completed, 2)
        XCTAssertEqual(f.router.deferredLinkStore.items, [saved])
        XCTAssertTrue(f.workspace.deliveredURLs.isEmpty)
        XCTAssertTrue(f.gecko.deliveredURLs.isEmpty)
    }

    func testOutsideClickWithQueuedLinkAdvancesThatLinkImmediately() async throws {
        let f = try ActivationQueueFixture()
        defer { f.cleanup() }
        f.enqueue(2)
        await f.routeTasks[0].value

        f.mouse.globalHandlers.last?(f.mouse.click(at: f.clock.now + 1))

        XCTAssertEqual(f.router.deferredLinkStore.items.map(\.link.url.absoluteString), ["https://example.com/1"])
        XCTAssertEqual(f.requests.last?.link.url.absoluteString, "https://example.com/2")
        await (try XCTUnwrap(f.routeTasks.last)).value
        XCTAssertEqual(f.panels.count, 2)
        XCTAssertTrue(f.workspace.deliveredURLs.isEmpty)
        XCTAssertTrue(f.gecko.deliveredURLs.isEmpty)
        try f.chooserView(1).onCancel?()
        XCTAssertEqual(f.completed, 2)
    }

    func testGhostLoopDefersInNewestFirstOrderAndEachMenuRowRecallsItsOwnLink() async throws {
        let f = try ActivationQueueFixture()
        defer { f.cleanup() }
        let urlA = URL(string: "https://example.com/1")!
        let urlB = URL(string: "https://example.com/2")!
        // The chooser displays only the origin, so give C a distinct host.
        let urlC = URL(string: "https://c.example.com")!

        f.router.route(IncomingLink(url: urlA))
        await (try XCTUnwrap(f.routeTasks.first)).value
        f.mouse.globalHandlers.last?(f.mouse.click(at: f.clock.now + 1))
        XCTAssertNil(f.router.activeRequestID)
        XCTAssertEqual(f.router.deferredLinkStore.items.map(\.link.url), [urlA])
        let idA = try XCTUnwrap(f.router.deferredLinkStore.items.first?.id)

        f.router.route(IncomingLink(url: urlB))
        await (try XCTUnwrap(f.routeTasks.dropFirst().first)).value
        f.mouse.globalHandlers.last?(f.mouse.click(at: f.clock.now + 2))
        XCTAssertNil(f.router.activeRequestID)
        XCTAssertEqual(f.router.deferredLinkStore.items.map(\.link.url), [urlB, urlA])
        let idB = try XCTUnwrap(f.router.deferredLinkStore.items.first?.id)

        f.router.route(IncomingLink(url: urlC))
        await (try XCTUnwrap(f.routeTasks.dropFirst(2).first)).value
        XCTAssertEqual(f.panels.count, 3)
        let chooserC = try XCTUnwrap(browserChooserView(in: f.panels.last?.contentView))
        XCTAssertEqual(chooserC.displayURL, urlC.absoluteString)

        let menuController = MenuBarController(
            onOpenSettings: {}, onRescanBrowsers: {}, onHelpSetDefaultBrowser: {},
            onOpenAbout: {}, onShowWelcomeGuide: {},
            routingPreferencesStore: f.routingPreferences,
            appLanguageStore: makeEnglishAppLanguageStore(),
            updateChecker: makeThrowawayTestUpdateChecker(),
            router: f.router, activator: ImmediateTestActivator(), statusItem: NSStatusItem(), onQuit: {}
        )
        let menu = menuController.menu
        menuController.menuNeedsUpdate(menu)
        var rows = deferredItems(in: menu)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.map { $0.representedObject as? DeferredID }, [idB, idA])

        let cancel = try XCTUnwrap(findButton("chooser.cancel", in: chooserC))
        cancel.performClick(nil)
        XCTAssertEqual(f.router.deferredLinkStore.items.map(\.id), [idB, idA])
        for (id, url) in [(idB, urlB), (idA, urlA)] {
            menuController.menuNeedsUpdate(menu)
            menu.update()
            let row = try XCTUnwrap(deferredItems(in: menu).first { $0.representedObject as? DeferredID == id })
            XCTAssertTrue(row.isEnabled)
            menu.performActionForItem(at: menu.index(of: row))
            XCTAssertEqual(f.requests.last?.link.url, url)
            XCTAssertEqual(f.requests.last?.explicitDecisionRequired, true)
            await (try XCTUnwrap(f.routeTasks.last)).value
            XCTAssertFalse(cancel.accessibilityPerformPress())
            try XCTUnwrap(findButton("chooser.cancel", in: f.panels.last?.contentView)).performClick(nil)
        }
        rows = deferredItems(in: menu)
        XCTAssertTrue(rows.isEmpty)
        XCTAssertTrue(f.workspace.deliveredURLs.isEmpty)
        XCTAssertTrue(f.gecko.deliveredURLs.isEmpty)
    }

}

@MainActor
private final class ActivationQueueFixture {
    let clock = ActivationTestClock()
    let system = ControlledActivationSystem()
    let browser: Browser
    var privateDestination: OpenDestination { OpenDestination(browser: browser, mode: .privateBrowsing) }
    let workspace = DeliveredWorkspace()
    let gecko = DeliveredGecko()
    let mouse = ChooserMouseEventSource()
    let repository: BrowserRepository
    let cleanPreferences: () -> Void
    let routingPreferences = makeIsolatedRoutingPreferencesStore()
    let windowOrder: LinkWindowOrder
    lazy var panelFocus = LinkPanelFocusController(system: system, schedule: clock.schedule,
                                                  windowOrder: windowOrder,
                                                  frontmost: { ControlledActivationApplication.eligo })
    lazy var activator = NSRunningApplicationActivator(system: system, now: { [clock] in clock.now }, schedule: clock.schedule)
    lazy var launcher = BrowserLauncher(workspace: workspace, geckoPrivateLauncher: gecko,
                                       schedule: clock.schedule, runningApplications: { _ in [] })
    let board = RecoveryTestPasteboard()
    var settingsOpened: (() -> Void)?
    var panels: [NSPanel] = []
    var displayTimes: [TimeInterval] = []
    var displaysWindows = false
    weak var presentedPanel: NSPanel?
    private func recordPresentation(_ panel: NSPanel) {
        panels.append(panel)
        presentedPanel = panel
        displayTimes.append(clock.now)
    }
    lazy var chooser = ChooserWindowController(appLanguageStore: makeEnglishAppLanguageStore(), displayPanel: { [weak self] panel in
        self?.recordPresentation(panel)
        if self?.displaysWindows == true { panel.makeKeyAndOrderFront(nil) }
    }, displayPanelWithoutFocus: { [weak self] panel in
        self?.recordPresentation(panel)
        if self?.displaysWindows == true { panel.orderFrontRegardless() }
    }, isPanelVisible: { [weak self] panel in
        self?.displaysWindows == true ? LinkPanel.isOnScreen(panel) : self?.presentedPanel === panel
    }, mouseEvents: mouse.events, now: { [clock] in clock.now }, pasteboard: board,
    onWillDismiss: { [weak self] reason in
        guard let self else { return }
        panelFocus.panelWillClose(reason, hasQueuedLink: router.pendingCount > 0)
    },
    onDeferLink: { [weak self] link in self?.router.deferLink(link) })
    lazy var coordinator = LinkRoutingCoordinator(
        browserRepository: repository, destinationLauncher: launcher, chooser: chooser,
        activator: activator, routingPreferencesStore: routingPreferences, appLanguageStore: makeEnglishAppLanguageStore(), onOpenSettings: { [weak self] in self?.settingsOpened?() }
    )
    let router = URLRouter()
    var routeTasks: [Task<Void, Never>] = []
    var requests: [RoutingRequest] = []
    var completed: Int { requests.filter(\.finished).count }

    init(browser: Browser = makeBrowser(name: "Firefox", bundleIdentifier: "org.mozilla.firefox"), initiallyEnabled: Bool = true,
         windowOrder: LinkWindowOrder = LinkWindowOrder()) throws {
        self.browser = browser
        self.windowOrder = windowOrder
        let (preferences, cleanup) = makeIsolatedPreferences()
        cleanPreferences = cleanup
        try preferences.saveScannedBrowsers([browser], at: Date())
        if !initiallyEnabled { try preferences.save([ConfiguredBrowser(browser: browser, isEnabled: false)]) }
        repository = BrowserRepository(scanner: StubBrowserScanner(result: []), preferences: preferences)
        router.setHandler { [weak self] request in
            guard let self else { return }
            panelFocus.beginRequest(request)
            requests.append(request)
            routeTasks.append(coordinator.route(request))
        }
    }
    func installNormalRule() throws {
        let rule = DomainRule(matcher: try DomainMatcher(host: "auto.example", includesSubdomains: false),
                              destinationID: OpenDestinationID(browserID: browser.id, mode: .normal))
        try routingPreferences.replace(with: RoutingSettings.default.replacing(rules: [rule]))
    }
    func enqueue(_ count: Int, source: LinkSource? = nil) {
        for index in 1...count { router.route(IncomingLink(url: URL(string: "https://example.com/\(index)")!, source: source)) }
    }
    func chooserView(_ index: Int) throws -> ChooserView {
        try XCTUnwrap(browserChooserView(in: panels[index].contentView))
    }
    func confirmFocus() {
        system.emit(.activated(bundleIdentifier: browser.bundleIdentifier, processIdentifier: 42))
    }
    func cleanup() {
        router.setHandler(nil)
        board.pasteboard.releaseGlobally()
        cleanPreferences()
    }
}

@MainActor
private final class DeliveredWorkspace: WorkspaceOpening {
    var recipient: NSRunningApplication?
    var deliveredURLs: [URL] = []
    var withhold = false
    var replies: [WorkspaceCompletion] = []
    func openURLs(_ urls: [URL], withApplicationAt applicationURL: URL, completion: @escaping WorkspaceCompletion) {
        deliveredURLs += urls
        if withhold { replies.append(completion); return }
        completion(.success(recipient))
        completion(.success(recipient)) // Even a duplicated delivery callback must be idempotent.
    }
    func openApplication(at applicationURL: URL, arguments: [String], createsNewApplicationInstance: Bool, completion: @escaping WorkspaceCompletion) {
        completion(.success(nil))
    }
}

@MainActor
private final class DeliveredGecko: GeckoPrivateLaunching {
    var succeeds = true
    var observation: ColdLaunchProcessObservation?
    var deliveredURLs: [String] = []
    func openPrivateWindow(at applicationURL: URL, bundleIdentifier: String, arguments: [String], timeout: TimeInterval, completion: @escaping @MainActor (LaunchOutcome) -> Void) {
        deliveredURLs.append(arguments.last!)
        completion(succeeds ? .accepted(LaunchTargetInfo(pid: 42, bundleIdentifier: bundleIdentifier, isColdLaunch: true, coldLaunchObservation: observation))
                   : .failedBeforeDelivery(.destinationUnavailable))
    }
}

@MainActor
private final class RecoveryTestPasteboard: LinkCopyPasteboard {
    let pasteboard = NSPasteboard.withUniqueName()
    var rejectWrite = false
    func clearContents() -> Int { pasteboard.clearContents() }
    func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool {
        !rejectWrite && pasteboard.setString(string, forType: type)
    }
}
