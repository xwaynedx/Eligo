import AppKit
import XCTest
@testable import Eligo

@MainActor
final class ChooserPresentationLifecycleTests: XCTestCase {
    func testLinkHelpStaysInsideThePanelAndDoesNotInterceptClicks() throws {
        _ = NSApplication.shared
        let link = IncomingLink(url: URL(string: "https://example.com")!)
        let browser = makeBrowser(name: "Chrome", bundleIdentifier: "com.google.Chrome")
        for recovery in [false, true] {
            var panel: NSPanel?
            let controller = ChooserWindowController(appLanguageStore: makeEnglishAppLanguageStore(),
                displayPanel: { panel = $0 }, mouseEvents: ChooserMouseEventSource().events)
            if recovery {
                controller.presentRecovery(link: link, message: "Retry?", actions: [],
                    copyAndOpenSettings: ChooserRecoveryAction(title: "Settings") {}, onCancel: {})
            } else {
                controller.present(link: link, destinations: DestinationCatalog(enabledBrowsers: [browser]).destinations,
                    recentBrowserID: nil, routingHint: .domainRule(
                        OpenDestinationID(browserID: browser.id, mode: .normal), domain: "example.com")) { _ in }
            }
            let root = try XCTUnwrap(panel?.contentView)
            func descendants(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants($0) } }
            let views = descendants(root)
            let title = try XCTUnwrap(views.compactMap { $0 as? URLTitleView }.first)
            var targets: [NSView] = [title.expandButton, title.copyButton]
            if !recovery {
                let row = try XCTUnwrap(browserChooserRows(in: root).first)
                targets.append(try XCTUnwrap(browserChooserPrivateButton(in: row)))
                targets.append(try XCTUnwrap(views.first { $0.accessibilityIdentifier() == "chooser.routingHint" }))
            }
            for target in targets {
                let area = try XCTUnwrap(target.trackingAreas.first { $0.owner === root })
                XCTAssertTrue(area.options.contains([.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect]))
                let text = try XCTUnwrap(area.userInfo?["text"] as? String)
                XCTAssertFalse(text.isEmpty)
                for point in [NSPoint.zero, NSPoint(x: root.bounds.maxX, y: root.bounds.maxY)] {
                    let hint = PanelHelpView(text: text, near: point, in: root.bounds)
                    XCTAssertTrue(root.bounds.contains(hint.frame))
                    XCTAssertNil(hint.hitTest(NSPoint(x: hint.frame.midX, y: hint.frame.midY)))
                }
            }
            withExtendedLifetime(controller) {}
        }
    }

    func testLongPrivateRuleHelpFitsInsideASingleRowChooser() throws {
        _ = NSApplication.shared
        let browser = makeBrowser(name: "Google Chrome", bundleIdentifier: "com.google.Chrome")
        let domain = Array(repeating: String(repeating: "m", count: 61), count: 4).joined(separator: ".")
        let rule = try DomainMatcher(host: domain, includesSubdomains: false)
        var panel: NSPanel?
        let controller = ChooserWindowController(appLanguageStore: makeEnglishAppLanguageStore(),
            displayPanel: { panel = $0 }, mouseEvents: ChooserMouseEventSource().events)
        controller.present(link: IncomingLink(url: URL(string: "https://\(domain)")!, source: .unknown),
            destinations: DestinationCatalog(enabledBrowsers: [browser]).destinations, recentBrowserID: nil,
            routingHint: .domainRule(OpenDestinationID(browserID: browser.id, mode: .privateBrowsing),
                                     domain: rule.normalizedHost)) { _ in }
        let root = try XCTUnwrap(panel?.contentView)
        let button = try XCTUnwrap(browserChooserPrivateButton(in: browserChooserRows(in: root).first))
        let area = try XCTUnwrap(button.trackingAreas.first { $0.owner === root })
        let text = try XCTUnwrap(area.userInfo?["text"] as? String)
        XCTAssertTrue(text.contains(domain))
        XCTAssertTrue(button.accessibilityHelp()?.contains(domain) == true)
        let hint = PanelHelpView(text: text, near: NSPoint(x: 220, y: 80), in: root.bounds)
        let label = try XCTUnwrap(hint.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertTrue(root.bounds.insetBy(dx: 6, dy: 6).contains(hint.frame))
        XCTAssertTrue(hint.bounds.contains(label.frame))
        XCTAssertTrue(label.stringValue.contains("Google Chrome (Private)"))
        withExtendedLifetime(controller) {}
    }

    func testURLPreviewClicksDoNotCancelPendingLink() throws {
        let mouse = ChooserMouseEventSource()
        var panel: NSPanel?
        let controller = ChooserWindowController(appLanguageStore: makeEnglishAppLanguageStore(),
            displayPanel: { panel = $0 }, mouseEvents: mouse.events, now: { mouse.now })
        var completions = 0
        present(controller) { _ in completions += 1 }
        let parent = try XCTUnwrap(panel)
        let view = try XCTUnwrap(browserChooserView(in: parent.contentView))
        _ = view.handleFlagsChanged(chooserKeyEvent(keyCode: 58, characters: "", modifiers: .option))
        let preview = try XCTUnwrap(parent.childWindows?.first)
        for window in [parent, preview] {
            XCTAssertTrue(window.styleMask.contains(.nonactivatingPanel))
            XCTAssertTrue(window.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
            XCTAssertFalse(window.hidesOnDeactivate)
            XCTAssertTrue(window.allowsToolTipsWhenApplicationIsInactive)
        }
        let click = mouse.click(in: preview, at: mouse.now + 1)
        _ = mouse.localHandlers[0](click)
        mouse.globalHandlers[0](click)
        XCTAssertEqual(completions, 0)
        XCTAssertTrue(mouse.removed.isEmpty)
        view.onCancel?()
        XCTAssertEqual(completions, 1)
        XCTAssertTrue(parent.childWindows?.isEmpty ?? true)
    }

    func testInvisibleChooserAndRecoveryOnlyAcceptEscape() throws {
        _ = NSApplication.shared
        let space = SimulatedPanelSpace()
        let link = IncomingLink(url: URL(string: "https://example.com")!)
        for recovery in [false, true] {
            var panel: NSPanel?
            let controller = ChooserWindowController(
                appLanguageStore: makeEnglishAppLanguageStore(), displayPanel: { panel = $0 },
                isPanelVisible: { _ in LinkPanel.isOnScreen(space) },
                mouseEvents: ChooserMouseEventSource().events
            )
            var outcomes: [String] = []
            if recovery {
                controller.presentRecovery(link: link, message: "Retry?",
                    actions: [ChooserRecoveryAction(title: "Retry", isDefault: true) { outcomes.append("retry") }],
                    copyAndOpenSettings: ChooserRecoveryAction(title: "Settings") { outcomes.append("settings") },
                    onCancel: { outcomes.append("cancel") })
            } else {
                let chrome = makeBrowser(name: "Google Chrome", bundleIdentifier: "com.google.Chrome")
                controller.present(link: link, destinations: DestinationCatalog(enabledBrowsers: [chrome]).destinations,
                    recentBrowserID: nil, onCreateRule: { _, _ in outcomes.append("rule") },
                    completion: { outcomes.append($0 == nil ? "cancel" : "open") })
            }
            let window = try XCTUnwrap(panel)
            XCTAssertTrue(window.styleMask.contains(.nonactivatingPanel))
            XCTAssertTrue(window.initialFirstResponder?.needsPanelToBecomeKey == true)
            let responder = window.firstResponder
            let keys: [(UInt16, String, NSEvent.ModifierFlags)] = [
                (18, "1", []), (18, "!", .shift), (36, "\r", []), (76, "\u{3}", .shift),
                (36, "\r", .command), (49, " ", []), (48, "\t", [])
            ]
            for (shown, onSpace, unobscured) in [(false, true, true), (true, false, true), (true, true, false)] {
                space.shown = shown
                space.onSpace = onSpace
                space.unobscured = unobscured
                XCTAssertFalse(LinkPanel.isOnScreen(space))
                XCTAssertFalse(controller.isInFront)
                for (code, chars, modifiers) in keys {
                    let event = chooserKeyEvent(keyCode: code, characters: chars, modifiers: modifiers,
                                                windowNumber: window.windowNumber)
                    window.sendEvent(event)
                    XCTAssertTrue(window.performKeyEquivalent(with: event))
                }
                XCTAssertTrue(window.firstResponder === responder)
                XCTAssertTrue(outcomes.isEmpty)
            }
            func option(_ held: Bool) throws {
                window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
                    with: .flagsChanged, location: .zero, modifierFlags: held ? .option : [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                    isARepeat: false, keyCode: 58)))
            }
            try option(true)
            XCTAssertTrue(window.childWindows?.isEmpty ?? true)
            space.unobscured = true
            try option(true)
            XCTAssertEqual(window.childWindows?.count, 1)
            space.onSpace = false
            try option(false)
            XCTAssertTrue(window.childWindows?.isEmpty ?? true)
            controller.bringToFront()
            space.onSpace = true
            try option(true)
            XCTAssertEqual(window.childWindows?.count, 1)
            try option(false)
            XCTAssertTrue(window.childWindows?.isEmpty ?? true)
            XCTAssertTrue(outcomes.isEmpty)
            window.sendEvent(chooserKeyEvent(keyCode: 53, characters: "\u{1B}", windowNumber: window.windowNumber))
            XCTAssertEqual(outcomes, ["cancel"])
            XCTAssertNil(window.delegate)
        }
    }

    func testChooserShortcutsOnAnotherDisplayUseThePresentedWindow() throws {
        _ = NSApplication.shared
        let display = NSRect(x: -1920, y: 150, width: 1920, height: 1080)
        let space = SimulatedPanelSpace()
        let browsers = [makeBrowser(name: "Safari", bundleIdentifier: "com.apple.Safari"),
                        makeBrowser(name: "Firefox", bundleIdentifier: "org.mozilla.firefox")]
        for (code, chars, index) in [(UInt16(19), "2", 1), (36, "\r", 0)] {
            var panel: NSPanel?
            var selections: [OpenDestinationID?] = []
            let controller = ChooserWindowController(
                appLanguageStore: makeEnglishAppLanguageStore(), displayPanel: { panel = $0 },
                isPanelVisible: { display.contains($0.frame) && LinkPanel.isOnScreen(space) },
                screenGeometry: { (display, NSPoint(x: -150, y: 200)) },
                mouseEvents: ChooserMouseEventSource().events
            )
            controller.present(link: IncomingLink(url: URL(string: "https://example.com")!),
                               destinations: DestinationCatalog(enabledBrowsers: browsers).destinations,
                               recentBrowserID: browsers[0].id) { selections.append($0?.id) }
            let window = try XCTUnwrap(panel)
            XCTAssertTrue(display.contains(window.frame))
            window.sendEvent(chooserKeyEvent(keyCode: code, characters: chars, windowNumber: window.windowNumber))
            XCTAssertEqual(selections, [OpenDestinationID(browserID: browsers[index].id, mode: .normal)])
            withExtendedLifetime(controller) {}
        }
    }

    func testPanelInputDeliversEnterShiftEnterAndEscapeOnce() throws {
        let chrome = makeBrowser(name: "Google Chrome", bundleIdentifier: "com.google.Chrome")
        for privateFocused in [false, true] {
            let plainMode: OpeningMode = privateFocused ? .privateBrowsing : .normal
            let keys: [(UInt16, String, NSEvent.ModifierFlags, OpeningMode?)] = [
                (36, "\r", [], plainMode), (76, "\u{3}", [], plainMode),
                (36, "\r", .shift, .privateBrowsing), (76, "\u{3}", .shift, .privateBrowsing),
                (53, "\u{1B}", [], nil)
            ]
            for (keyCode, characters, modifiers, expectedMode) in keys {
                var displayedPanel: NSPanel?
                var dismissals: [LinkPanelDismissal] = []
                let controller = ChooserWindowController(
                    appLanguageStore: makeEnglishAppLanguageStore(), displayPanel: { displayedPanel = $0 },
                    isPanelVisible: { _ in true },
                    mouseEvents: ChooserMouseEventSource().events,
                    onWillDismiss: { dismissals.append($0) }
                )
                var selected: [OpenDestinationID?] = []
                controller.present(
                    link: IncomingLink(url: URL(string: "https://example.com")!),
                    destinations: DestinationCatalog(enabledBrowsers: [chrome]).destinations,
                    recentBrowserID: nil
                ) { selected.append($0?.id) }
                let panel = try XCTUnwrap(displayedPanel)
                let view = try XCTUnwrap(browserChooserView(in: panel.contentView))
                defer { withExtendedLifetime(controller) { view.onCancel?() } }
                if privateFocused {
                    let row = try XCTUnwrap(browserChooserRows(in: view).first)
                    XCTAssertTrue(panel.makeFirstResponder(try XCTUnwrap(browserChooserPrivateButton(in: row))))
                }

                panel.sendEvent(chooserKeyEvent(
                    keyCode: keyCode, characters: characters, modifiers: modifiers,
                    windowNumber: panel.windowNumber
                ))

                XCTAssertEqual(selected, [expectedMode.map { OpenDestinationID(browserID: chrome.id, mode: $0) }])
                XCTAssertEqual(dismissals, [expectedMode == nil ? .cancel : .action])
                XCTAssertNil(view.onSelect)
                XCTAssertNil(view.onCancel)
                XCTAssertTrue(browserChooserRows(in: view).allSatisfy { !$0.isEnabled })
            }
        }
    }

    func testOldSelectionAndEscapeCallbacksCannotEndNextPresentationAndReplacementDoesNotDefer() throws {
        var panels: [NSPanel] = []
        var deferred: [IncomingLink] = []
        var dismissals: [LinkPanelDismissal] = []
        let controller = ChooserWindowController(
            appLanguageStore: makeEnglishAppLanguageStore(), displayPanel: { panels.append($0) },
            mouseEvents: ChooserMouseEventSource().events,
            onWillDismiss: { dismissals.append($0) },
            onDeferLink: { deferred.append($0) }
        )
        var results: [Int] = []
        present(controller) { _ in results.append(1) }
        let oldView = try XCTUnwrap(browserChooserView(in: panels[0].contentView))
        present(controller) { _ in results.append(2) }
        XCTAssertTrue(deferred.isEmpty, "Internal replacement tears down without deferring")
        oldView.onCancel?()
        oldView.onSelect?(OpenDestination(browser: makeBrowser(name: "Test", bundleIdentifier: "test.browser"), mode: .normal))
        XCTAssertEqual(results, [1])
        let currentView = try XCTUnwrap(browserChooserView(in: panels[1].contentView))
        currentView.onCancel?()
        XCTAssertEqual(results, [1, 2])
        XCTAssertEqual(dismissals, [.replacement, .cancel])
    }

    func testOldWindowResignationCannotFinishNextPresentation() throws {
        var panels: [NSPanel] = []
        let mouse = ChooserMouseEventSource()
        let controller = ChooserWindowController(
            appLanguageStore: makeEnglishAppLanguageStore(),
            displayPanel: { panels.append($0) }, mouseEvents: mouse.events, now: { mouse.now }
        )
        var results: [Int] = []
        present(controller) { _ in results.append(1) }
        present(controller) { _ in results.append(2) }
        XCTAssertEqual(results, [1])

        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panels[0]))
        XCTAssertEqual(results, [1])
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panels[1]))
        XCTAssertEqual(results, [1]) // Current focus loss is not proof of a user click either.
        mouse.globalHandlers[1](mouse.click())
        XCTAssertEqual(results, [1, 2])
    }

    func testOutsideClicksDeferOnceForEveryMouseButtonWithOrWithoutKeyFocus() throws {
        for type in [NSEvent.EventType.leftMouseDown, .rightMouseDown, .otherMouseDown] {
            for global in [false, true] {
                let mouse = ChooserMouseEventSource()
                var panel: NSPanel?
                var deferred: [IncomingLink] = []
                var dismissals: [LinkPanelDismissal] = []
                let controller = ChooserWindowController(
                    appLanguageStore: makeEnglishAppLanguageStore(), displayPanel: { panel = $0 },
                    mouseEvents: mouse.events, now: { mouse.now },
                    onWillDismiss: { dismissals.append($0) },
                    onDeferLink: { deferred.append($0) }
                )
                var completions = 0
                present(controller) { destination in
                    XCTAssertNil(destination)
                    XCTAssertEqual(mouse.removed, [1, 2]) // Removed before completion can show another link.
                    completions += 1
                }
                let current = try XCTUnwrap(panel)
                controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: current))
                XCTAssertEqual(completions, 0)
                let other = NSPanel(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
                let event = mouse.click(type, in: other)
                for _ in 0..<2 {
                    if global { mouse.globalHandlers[0](event) }
                    else { XCTAssertTrue(mouse.localHandlers[0](event) === event) }
                }
                XCTAssertEqual(completions, 1)
                XCTAssertEqual(dismissals, [.outsideClick])
                XCTAssertEqual(deferred.map(\.url), [URL(string: "https://example.com")!])
                XCTAssertEqual(mouse.masks, Array(repeating: [.leftMouseDown, .rightMouseDown, .otherMouseDown], count: 2))
            }
        }
    }

    func testInsideAndPredatingClicksDoNotDismissOrSwallowInputAndEscapeDiscards() throws {
        let mouse = ChooserMouseEventSource()
        let statusWindow = NSPanel(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
        let menuWindow = NSPanel(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
        var panel: NSPanel?
        var deferred: [IncomingLink] = []
        let controller = ChooserWindowController(
            appLanguageStore: makeEnglishAppLanguageStore(), displayPanel: { panel = $0 },
            mouseEvents: mouse.events,
            isStatusItemClick: { $0.window === statusWindow || $0.window === menuWindow }, now: { mouse.now },
            onDeferLink: { deferred.append($0) }
        )
        var completions = 0
        present(controller) { _ in completions += 1 }
        let current = try XCTUnwrap(panel)
        for type in [NSEvent.EventType.leftMouseDown, .rightMouseDown, .otherMouseDown] {
            let inside = mouse.click(type, in: current)
            XCTAssertTrue(mouse.localHandlers[0](inside) === inside)
            for eligoWindow in [statusWindow, menuWindow] {
                let statusClick = mouse.click(type, in: eligoWindow)
                XCTAssertTrue(mouse.localHandlers[0](statusClick) === statusClick)
                mouse.globalHandlers[0](statusClick)
            }
            for timestamp in [mouse.now - 1, mouse.now] {
                let old = mouse.click(type, at: timestamp)
                mouse.globalHandlers[0](old)
                XCTAssertTrue(mouse.localHandlers[0](old) === old)
            }
        }
        XCTAssertEqual(completions, 0)
        XCTAssertTrue(mouse.removed.isEmpty)
        current.sendEvent(chooserKeyEvent(keyCode: 53, characters: "\u{1B}", windowNumber: current.windowNumber))
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(mouse.removed, [1, 2])
        XCTAssertTrue(deferred.isEmpty, "Esc is an explicit discard, not a defer")
    }

    func testStaleOutsideClickCallbacksCannotFinishNextPresentation() throws {
        let mouse = ChooserMouseEventSource()
        var panels: [NSPanel] = []
        let controller = ChooserWindowController(
            appLanguageStore: makeEnglishAppLanguageStore(), displayPanel: { panels.append($0) },
            mouseEvents: mouse.events, now: { mouse.now }
        )
        var results: [Int] = []
        present(controller) { _ in results.append(1) }
        mouse.now = 200
        present(controller) { _ in results.append(2) }
        XCTAssertEqual(mouse.removed, [1, 2])
        mouse.globalHandlers[0](mouse.click())
        _ = mouse.localHandlers[0](mouse.click())
        mouse.globalHandlers[1](mouse.click(at: 199)) // Delayed delivery to the new monitor.
        XCTAssertEqual(results, [1])
        mouse.globalHandlers[1](mouse.click())
        XCTAssertEqual(results, [1, 2])
        XCTAssertEqual(mouse.removed, [1, 2, 3, 4])
    }

    func testOwnWindowClickReportedByBothMonitorsKeepsPrivateButtonAction() throws {
        for globalFirst in [false, true] {
            let mouse = ChooserMouseEventSource()
            var panel: NSPanel?
            let controller = ChooserWindowController(
                appLanguageStore: makeEnglishAppLanguageStore(), displayPanel: { panel = $0 },
                mouseEvents: mouse.events, now: { mouse.now }
            )
            let zen = makeBrowser(name: "Zen", bundleIdentifier: "app.zen-browser.zen")
            var results: [OpenDestinationID?] = []
            controller.present(
                link: IncomingLink(url: URL(string: "https://example.com")!),
                destinations: DestinationCatalog(enabledBrowsers: [zen]).destinations,
                recentBrowserID: nil
            ) { results.append($0?.id) }
            let current = try XCTUnwrap(panel)
            let view = try XCTUnwrap(browserChooserView(in: current.contentView))
            let row = try XCTUnwrap(browserChooserRows(in: view).first)
            let button = try XCTUnwrap(browserChooserPrivateButton(in: row))

            // The failed native runs delivered the same window/event through
            // both monitors before the Private button could send its action.
            for type in [NSEvent.EventType.leftMouseDown, .rightMouseDown, .otherMouseDown] {
                let localEvent = mouse.click(type, in: current)
                let globalCopy = mouse.click(type, in: current)
                XCTAssertFalse(localEvent === globalCopy)
                if globalFirst { mouse.globalHandlers[0](globalCopy) }
                XCTAssertTrue(mouse.localHandlers[0](localEvent) === localEvent)
                if !globalFirst { mouse.globalHandlers[0](globalCopy) }
            }
            XCTAssertTrue(results.isEmpty)
            XCTAssertTrue(mouse.removed.isEmpty)
            XCTAssertTrue(button.isEnabled)
            button.performClick(nil) // Exercise the production target/action.
            XCTAssertEqual(results, [OpenDestinationID(browserID: zen.id, mode: .privateBrowsing)])
            XCTAssertEqual(mouse.removed, [1, 2])
        }
    }

    func testOneOutsideClickCannotFinishSynchronousNextPresentation() throws {
        let mouse = ChooserMouseEventSource()
        let controller = ChooserWindowController(
            appLanguageStore: makeEnglishAppLanguageStore(), displayPanel: { _ in },
            mouseEvents: mouse.events, now: { mouse.now }
        )
        var completions = 0
        present(controller) { _ in
            completions += 1
            self.present(controller) { _ in completions += 1 }
        }
        let firstClick = mouse.click(at: 101)
        mouse.now = 102 // The queued event is older than the next presentation.
        mouse.globalHandlers[0](firstClick)
        mouse.globalHandlers[1](firstClick)
        XCTAssertEqual(completions, 1)
        mouse.globalHandlers[1](mouse.click(at: 103))
        XCTAssertEqual(completions, 2)
    }

    func testRuleActionTearsDownClickMonitorsBeforeOpeningSettings() throws {
        let mouse = ChooserMouseEventSource()
        var panel: NSPanel?
        var dismissals: [LinkPanelDismissal] = []
        let controller = ChooserWindowController(
            appLanguageStore: makeEnglishAppLanguageStore(), displayPanel: { panel = $0 },
            mouseEvents: mouse.events, onWillDismiss: { dismissals.append($0) }
        )
        var completions = 0
        var ruleActions = 0
        controller.present(
            link: IncomingLink(url: URL(string: "https://example.com")!),
            destinations: [OpenDestination(browser: makeBrowser(name: "Zen", bundleIdentifier: "app.zen-browser.zen"), mode: .normal)],
            recentBrowserID: nil,
            onCreateRule: { _, _ in
                XCTAssertEqual(mouse.removed, [1, 2])
                XCTAssertEqual(dismissals, [.action])
                ruleActions += 1
            }
        ) { _ in completions += 1 }
        let view = try XCTUnwrap(browserChooserView(in: panel?.contentView))
        view.onCreateRule?("example.com", OpenDestination(
            browser: makeBrowser(name: "Zen", bundleIdentifier: "app.zen-browser.zen"), mode: .privateBrowsing
        ))
        XCTAssertEqual(completions, 0, "创建规则不能结束当前链接")
        XCTAssertEqual(ruleActions, 1)
    }

    func testControllerReleaseRemovesBothClickMonitors() {
        let mouse = ChooserMouseEventSource()
        weak var released: ChooserWindowController?
        // AppKit can autorelease temporary delegate references while building a
        // window. Check ownership after those references have actually drained.
        autoreleasepool {
            let controller = ChooserWindowController(
                appLanguageStore: makeEnglishAppLanguageStore(), displayPanel: { _ in }, mouseEvents: mouse.events
            )
            released = controller
            present(controller) { _ in XCTFail("Releasing a controller must not consume a URL") }
        }
        XCTAssertNil(released)
        XCTAssertEqual(mouse.removed, [1, 2])
    }

    func testRecoveryEscapeCancelAndReplacementDoNotDefer() throws {
        for useEscape in [false, true] {
            var panels: [NSPanel] = []
            var deferred: [IncomingLink] = []
            let system = ControlledActivationSystem()
            let focus = LinkPanelFocusController(system: system, frontmost: { ControlledActivationApplication.eligo })
            let source = ControlledActivationApplication()
            let link = IncomingLink(url: URL(string: "https://example.com/recovery")!)
            let request = RoutingRequest(link: link) {}
            focus.applicationActivated(source)
            focus.beginRequest(request)
            let controller = ChooserWindowController(
                appLanguageStore: makeEnglishAppLanguageStore(), displayPanel: { panels.append($0) },
                mouseEvents: ChooserMouseEventSource().events,
                onWillDismiss: { focus.panelWillClose($0, hasQueuedLink: false) },
                onDeferLink: { deferred.append($0) }
            )
            var cancellations = 0
            controller.presentRecovery(
                link: link,
                message: "Recovery", actions: [],
                copyAndOpenSettings: ChooserRecoveryAction(title: "Copy Link and Open Settings") {},
                onCancel: { request.finish(); cancellations += 1 }
            )
            let panel = try XCTUnwrap(panels.first)
            if useEscape {
                panel.sendEvent(chooserKeyEvent(keyCode: 53, characters: "\u{1B}", windowNumber: panel.windowNumber))
            } else {
                try XCTUnwrap(findButton("Cancel", in: panel.contentView)).performClick(nil)
            }
            XCTAssertEqual(cancellations, 1)
            XCTAssertEqual(system.yieldedProcessIdentifiers, [source.processIdentifier])
            XCTAssertEqual(source.activationCount, 1)
            XCTAssertTrue(deferred.isEmpty, useEscape ? "Recovery Esc discards without deferring" : "Recovery Cancel discards without deferring")
        }

        var panels: [NSPanel] = []
        var deferred: [IncomingLink] = []
        var dismissals: [LinkPanelDismissal] = []
        let controller = ChooserWindowController(
            appLanguageStore: makeEnglishAppLanguageStore(), displayPanel: { panels.append($0) },
            mouseEvents: ChooserMouseEventSource().events,
            onWillDismiss: { dismissals.append($0) },
            onDeferLink: { deferred.append($0) }
        )
        var cancellations = 0
        controller.presentRecovery(
            link: IncomingLink(url: URL(string: "https://example.com/first")!),
            message: "First", actions: [],
            copyAndOpenSettings: ChooserRecoveryAction(title: "Copy Link and Open Settings") {},
            onCancel: { cancellations += 1 }
        )
        controller.presentRecovery(
            link: IncomingLink(url: URL(string: "https://example.com/second")!),
            message: "Second", actions: [],
            copyAndOpenSettings: ChooserRecoveryAction(title: "Copy Link and Open Settings") {},
            onCancel: {}
        )
        XCTAssertEqual(cancellations, 1)
        XCTAssertEqual(panels.count, 2)
        XCTAssertEqual(dismissals, [.replacement])
        XCTAssertTrue(deferred.isEmpty, "Internal recovery replacement tears down without deferring")
    }

    func testOutsideClickFinishIsSynchronousWhileFadeCompletionOrdersOut() async throws {
        let mouse = ChooserMouseEventSource()
        let successorDisplayed = expectation(description: "Display the pending chooser after the fade")
        successorDisplayed.assertForOverFulfill = true
        var panel: NSPanel?
        var deferred: [IncomingLink] = []
        let controller = ChooserWindowController(
            appLanguageStore: makeEnglishAppLanguageStore(),
            displayPanel: { next in
                let previous = panel
                if let previous {
                    XCTAssertFalse(previous.isVisible, "Order out the old panel before showing its successor")
                }
                panel = next
                next.orderFrontRegardless()
                if previous != nil { successorDisplayed.fulfill() }
            },
            mouseEvents: mouse.events,
            now: { mouse.now },
            onDeferLink: { deferred.append($0) }
        )
        defer { withExtendedLifetime(controller) { panel?.orderOut(nil) } }
        var completions = 0
        let started = ContinuousClock.now
        present(controller) { destination in
            XCTAssertNil(destination)
            completions += 1
        }
        let current = try XCTUnwrap(panel)
        XCTAssertTrue(current.isVisible)

        let clicked = ContinuousClock.now
        mouse.globalHandlers[0](mouse.click())
        mouse.globalHandlers[0](mouse.click(at: mouse.now + 2))

        XCTAssertEqual(completions, 1, "The routing request finishes synchronously in the monitor callback")
        XCTAssertEqual(deferred.count, 1, "A second independent click during the fade cannot defer the same link again")
        XCTAssertTrue(current.ignoresMouseEvents)
        XCTAssertFalse(current.canBecomeKey)
        XCTAssertFalse(current.canBecomeMain)
        XCTAssertTrue(current.isVisible, "The visual fade may outlive the finished routing request")

        present(controller) { _ in }
        XCTAssertTrue(panel === current, "The next panel must wait for the outside click to finish changing focus")
        XCTAssertEqual(mouse.globalHandlers.count, 1, "Do not monitor clicks for an invisible successor")
        // The display callback marks the end of the handoff. Bound the wait for a missing callback.
        let queued = ContinuousClock.now
        let result = await XCTWaiter.fulfillment(of: [successorDisplayed], timeout: 10)
        print("CHOOSER_FADE initialDisplay=\(started.duration(to: clicked))",
              "enqueue=\(clicked.duration(to: queued))", "successorWait=\(queued.duration(to: .now))")
        XCTAssertEqual(result, .completed)
        XCTAssertFalse(current.isVisible, "Fade completion must orderOut the old panel")
        let next = try XCTUnwrap(panel)
        XCTAssertFalse(next === current)
        XCTAssertEqual(mouse.globalHandlers.count, 2)
        XCTAssertTrue(next.isVisible)
    }

    func testNativeLocalMonitorDefersOutsideClickWithoutSwallowingItsDelivery() throws {
        let mouse = ChooserMouseEventSource()
        let native = ChooserMouseEvents()
        // Exercise NSApplication -> real NSEvent local monitor -> controller.
        // Only the cross-application listener is isolated from the user's input.
        let events = ChooserMouseEvents(
            addLocal: native.addLocal,
            addGlobal: mouse.events.addGlobal,
            remove: { token in
                if token is Int { mouse.events.remove(token) }
                else { native.remove(token) }
            }
        )
        var deferred: [IncomingLink] = []
        let controller = ChooserWindowController(
            appLanguageStore: makeEnglishAppLanguageStore(), displayPanel: { _ in }, mouseEvents: events,
            onDeferLink: { deferred.append($0) }
        )
        var cancellations = 0
        present(controller) { _ in cancellations += 1 }
        let receiver = ClickReceivingPanel(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
        let event = mouse.click(in: receiver, at: ProcessInfo.processInfo.systemUptime + 1)
        NSApplication.shared.sendEvent(event)
        XCTAssertEqual(cancellations, 1)
        XCTAssertEqual(deferred.count, 1)
        XCTAssertEqual(receiver.received.count, 1)
        XCTAssertTrue(receiver.received.first === event)
    }

    private func findButton(_ title: String, in view: NSView?) -> NSButton? {
        if let button = view as? NSButton, button.title == title { return button }
        return view?.subviews.lazy.compactMap { self.findButton(title, in: $0) }.first
    }

    private func present(_ controller: ChooserWindowController, completion: @escaping (OpenDestination?) -> Void) {
        controller.present(
            link: IncomingLink(url: URL(string: "https://example.com")!),
            destinations: [OpenDestination(browser: makeBrowser(name: "Test", bundleIdentifier: "test.browser"), mode: .normal)],
            recentBrowserID: nil,
            completion: completion
        )
    }
}

private final class SimulatedPanelSpace: NSPanel {
    var shown = true
    var onSpace = true
    var unobscured = true
    override var isVisible: Bool { shown }
    override var isOnActiveSpace: Bool { onSpace }
    override var occlusionState: NSWindow.OcclusionState { unobscured ? [.visible] : [] }
}

@MainActor
private final class ClickReceivingPanel: NSPanel {
    var received: [NSEvent] = []

    override func sendEvent(_ event: NSEvent) {
        received.append(event)
    }
}
