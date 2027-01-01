import AppKit
import XCTest
@testable import Eligo

@MainActor
final class MenuBarDeferredLinkTests: XCTestCase {
    private func makeController(
        router: URLRouter, language: AppLanguageStore? = nil,
        statusItem: NSStatusItem = NSStatusItem(),
        presentClearConfirmation: @escaping (LinkMenuPanel) -> Void = { _ in
            XCTFail("Unexpected confirmation")
        }
    ) -> MenuBarController {
        // NSMenu dispatches actions through NSApp even in an isolated XCTest run.
        _ = NSApplication.shared
        return MenuBarController(
            onOpenSettings: {}, onRescanBrowsers: {}, onHelpSetDefaultBrowser: {},
            onOpenAbout: {}, onShowWelcomeGuide: {},
            routingPreferencesStore: makeIsolatedRoutingPreferencesStore(),
            appLanguageStore: language ?? makeEnglishAppLanguageStore(),
            updateChecker: makeThrowawayTestUpdateChecker(),
            router: router, activator: ImmediateTestActivator(), statusItem: statusItem,
            presentClearConfirmation: presentClearConfirmation, onQuit: {}
        )
    }

    private func deferredItems(in menu: NSMenu) -> [NSMenuItem] {
        menu.items.filter { $0.representedObject is DeferredID }
    }

    func testDeferredRowsAreNewestFirstWithSourceTextTooltipsAndSessionBoundary() throws {
        let router = URLRouter()
        let source = LinkSource.app(AppSender(name: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap", appURL: nil))
        let web = router.deferLink(IncomingLink(url: URL(string: "https://example.com/web?x=1#fragment")!, source: source))
        let fileURL = URL(fileURLWithPath: "/tmp/report final.html")
        let file = router.deferLink(IncomingLink(url: fileURL))
        let controller = makeController(router: router)
        let menu = controller.menu

        controller.menuNeedsUpdate(menu)

        let rows = deferredItems(in: menu)
        XCTAssertEqual(rows.map { $0.representedObject as? DeferredID }, [file.id, web.id])
        XCTAssertEqual(rows.map(\.title), ["report final.html — Local file", "example.com — Slack"])
        XCTAssertEqual(rows.map(\.toolTip), [fileURL.absoluteString, "https://example.com/web?x=1#fragment"])
        let boundary = try XCTUnwrap(menu.items.first { $0.title == "Deferred links are cleared when Eligo quits." })
        XCTAssertFalse(boundary.isEnabled)
        XCTAssertNil(boundary.action)
        XCTAssertNotNil(menu.item(withTitle: "2 links waiting"))
    }

    func testEarlierLinksKeepOrderAndRecallIdentityAcrossTheTenRowBoundary() throws {
        let router = URLRouter()
        var requests: [RoutingRequest] = []
        router.setHandler { requests.append($0) }
        let first = router.deferLink(IncomingLink(url: URL(string: "https://example.com/first")!))
        let second = router.deferLink(IncomingLink(url: URL(string: "https://example.com/second")!))
        for index in 2..<10 {
            router.deferLink(IncomingLink(url: URL(fileURLWithPath: "/tmp/\(index).html")))
        }
        let statusItem = NSStatusItem()
        let controller = makeController(router: router, statusItem: statusItem)
        let menu = try XCTUnwrap(statusItem.menu)
        XCTAssertTrue(menu === controller.menu)
        XCTAssertEqual(deferredItems(in: menu).count, 10)
        XCTAssertFalse(menu.items.contains { $0.hasSubmenu })

        router.deferLink(IncomingLink(url: URL(fileURLWithPath: "/tmp/10.html")))
        XCTAssertEqual(menu.item(withTitle: "1 Earlier Link")?.submenu?.numberOfItems, 1)
        router.deferLink(IncomingLink(url: URL(string: "https://example.com/latest")!))
        let older = try XCTUnwrap(menu.item(withTitle: "2 Earlier Links")?.submenu)
        let rows = deferredItems(in: menu)
        let earlierRows = deferredItems(in: older)
        XCTAssertEqual(rows.count, 10)
        XCTAssertEqual(rows.first?.title, "example.com/latest — Unknown source")
        XCTAssertEqual(earlierRows.map(\.title), ["example.com/second — Unknown source", "example.com/first — Unknown source"])
        XCTAssertEqual((rows + earlierRows).compactMap { $0.representedObject as? DeferredID }, router.deferredLinkStore.items.map(\.id))
        XCTAssertEqual(earlierRows.map(\.toolTip), [second.link.url.absoluteString, first.link.url.absoluteString])
        XCTAssertNotNil(menu.item(withTitle: "12 links waiting"))

        older.performActionForItem(at: 0)
        let request = try XCTUnwrap(requests.first)
        XCTAssertTrue(request.explicitDecisionRequired)
        XCTAssertEqual(request.link, second.link)
        XCTAssertFalse(router.deferredLinkStore.contains(second.id))
        XCTAssertTrue(router.deferredLinkStore.contains(first.id))
        let remaining = try XCTUnwrap(menu.item(withTitle: "1 Earlier Link")?.submenu)
        remaining.update()
        XCTAssertFalse(try XCTUnwrap(remaining.items.first).isEnabled)
        request.finish()
        XCTAssertTrue(try XCTUnwrap(menu.item(withTitle: "1 Earlier Link")?.submenu?.items.first).isEnabled)
    }

    func testRepeatedEarlierURLReturnsToTopWithNewestSourceAndSameCount() throws {
        let router = URLRouter()
        let url = URL(string: "https://example.com/item")!
        let first = router.deferLink(IncomingLink(url: url, source: .app(AppSender(name: "Mail", bundleIdentifier: nil, appURL: nil))))
        for n in 0..<10 {
            router.deferLink(IncomingLink(url: URL(string: "https://example.com/\(n)")!))
        }
        let controller = makeController(router: router)
        let menu = controller.menu
        XCTAssertEqual(menu.item(withTitle: "1 Earlier Link")?.submenu?.items.first?.representedObject as? DeferredID, first.id)
        let latest = router.deferLink(IncomingLink(url: url, source: .app(AppSender(name: "Notes", bundleIdentifier: nil, appURL: nil))))
        XCTAssertEqual(deferredItems(in: menu).count, 10)
        XCTAssertEqual(deferredItems(in: menu).first?.title, "example.com/item — Notes")
        XCTAssertEqual(deferredItems(in: menu).first?.representedObject as? DeferredID, latest.id)
        XCTAssertFalse(router.deferredLinkStore.contains(first.id))
        XCTAssertNotNil(menu.item(withTitle: "11 links waiting"))
        XCTAssertEqual(menu.item(withTitle: "1 Earlier Link")?.submenu?.items.first?.toolTip, "https://example.com/0")
    }

    func testQueueAndClearPanelsUseTheirOwnRoundedMasksInBothLanguages() throws {
        _ = NSApplication.shared
        let language = makeEnglishAppLanguageStore()
        for locale in [AppLanguage.english, .simplifiedChinese] {
            language.select(locale)
            let notice = LinkMenuPanel(language: language, purpose: .queued)
            let clear = LinkMenuPanel(language: language, purpose: .clearDeferredLinks(count: 12) { _ in })
            try assertRoundedPanel(notice, radius: 14)
            try assertRoundedPanel(clear, radius: 14)
        }
    }

    func testQueuedLinkNoticeIsVisibleAcrossSpacesWithoutAcceptingInput() {
        _ = NSApplication.shared
        let language = makeEnglishAppLanguageStore()
        let notice = LinkMenuPanel(language: language, purpose: .queued)
        XCTAssertFalse(notice.canBecomeKey)
        XCTAssertFalse(notice.canBecomeMain)
        XCTAssertTrue(notice.ignoresMouseEvents)
        XCTAssertTrue(notice.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(notice.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
        XCTAssertFalse(notice.hidesOnDeactivate)
        XCTAssertEqual(notice.title, "Link queued")
        XCTAssertTrue(notice.detail.stringValue.contains("Return to Pending Link"))
        language.select(.simplifiedChinese)
        let localized = LinkMenuPanel(language: language, purpose: .queued)
        XCTAssertEqual(localized.title, "新链接已排队")
        XCTAssertTrue(localized.detail.stringValue.contains("返回当前待处理链接"))
    }

    func testClearPanelCancelsOnEscapeAndIgnoresFurtherClicks() {
        _ = NSApplication.shared
        var decisions: [Bool] = []
        let panel = LinkMenuPanel(language: makeEnglishAppLanguageStore(), purpose: .clearDeferredLinks(count: 2) {
            decisions.append($0)
        })
        panel.contentView?.layoutSubtreeIfNeeded()
        for button in panel.buttons {
            XCTAssertGreaterThan(button.frame.width, 0)
            XCTAssertTrue(panel.contentView!.bounds.contains(button.convert(button.bounds, to: panel.contentView)))
        }
        let escape = chooserKeyEvent(keyCode: 53, characters: "\u{1b}", windowNumber: panel.windowNumber)
        panel.sendEvent(escape)
        XCTAssertEqual(decisions, [false])
        panel.buttons[1].performClick(nil)
        XCTAssertEqual(decisions, [false])
    }

    func testClearPanelCyclesBetweenButtonsAndStopsEditShortcuts() {
        _ = NSApplication.shared
        let panel = LinkMenuPanel(language: makeEnglishAppLanguageStore(), purpose: .clearDeferredLinks(count: 1) { _ in
            XCTFail("An edit shortcut must not answer the confirmation")
        }, isPanelVisible: { _ in true })
        XCTAssertTrue(panel.canBecomeMain)
        XCTAssertTrue(panel.initialFirstResponder === panel.buttons[0])
        XCTAssertTrue(panel.buttons[0].nextKeyView === panel.buttons[1])
        XCTAssertTrue(panel.buttons[1].nextKeyView === panel.buttons[0])
        XCTAssertTrue(panel.firstResponder === panel.buttons[0])
        for expected in [panel.buttons[1], panel.buttons[0]] {
            panel.sendEvent(chooserKeyEvent(keyCode: ChooserKeyTranslator.tab, characters: "\t",
                                           windowNumber: panel.windowNumber))
            XCTAssertTrue(panel.firstResponder === expected, "Tab should focus \(expected.title)")
        }
        for (code, character) in [(UInt16(7), "x"), (8, "c"), (9, "v"), (0, "a")] {
            let event = chooserKeyEvent(keyCode: code, characters: character, modifiers: .command,
                                        windowNumber: panel.windowNumber)
            XCTAssertTrue(panel.performKeyEquivalent(with: event))
        }
    }

    func testClearAgainAfterRecallUsesOnlyTheNewSnapshot() throws {
        let router = URLRouter()
        router.setHandler { $0.finish() }
        let link = IncomingLink(url: URL(string: "https://example.com/repeated")!)
        let other = IncomingLink(url: URL(string: "https://example.com/other")!)
        router.deferLink(link)
        router.deferLink(other)
        var prompts: [LinkMenuPanel] = []
        let controller = makeController(router: router) { prompts.append($0) }
        let menu = controller.menu
        func requestClear() throws -> LinkMenuPanel {
            let item = try XCTUnwrap(menu.item(withTitle: "Clear All Deferred Links…"))
            menu.performActionForItem(at: menu.index(of: item))
            return try XCTUnwrap(prompts.last)
        }
        let original = try requestClear()
        for _ in 0..<2 {
            let item = try XCTUnwrap(deferredItems(in: menu).first)
            menu.performActionForItem(at: menu.index(of: item))
        }
        XCTAssertTrue(router.deferredLinkStore.items.isEmpty)
        XCTAssertFalse(controller.isMenuInteraction(in: original, at: .zero))

        let first = router.deferLink(link)
        let refreshed = try requestClear()
        XCTAssertEqual(refreshed.heading.stringValue, "Clear 1 deferred link?")
        original.buttons[1].performClick(nil)
        XCTAssertTrue(controller.isMenuInteraction(in: refreshed, at: .zero))
        let second = router.deferLink(other)
        let latest = try requestClear()
        XCTAssertEqual(latest.heading.stringValue, "Clear 2 deferred links?")
        refreshed.buttons[1].performClick(nil)
        XCTAssertEqual(router.deferredLinkStore.items, [second, first])
        let later = router.deferLink(link)
        XCTAssertNotEqual(later.id, first.id)
        XCTAssertEqual(router.deferredLinkStore.items, [later, second])
        latest.buttons[1].performClick(nil)
        XCTAssertEqual(router.deferredLinkStore.items, [later])
    }

    func testClearRequiresConfirmationAndOnlyRemovesTheDisplayedDeferredLinks() throws {
        let router = URLRouter()
        let repeated = IncomingLink(url: URL(string: "https://example.com/deferred")!)
        for n in 0..<12 { router.deferLink(IncomingLink(url: URL(string: "https://example.com/\(n)")!)) }
        let original = router.deferredLinkStore.items
        var requests: [RoutingRequest] = []
        router.setHandler { requests.append($0) }
        router.route(IncomingLink(url: URL(string: "https://example.com/editing")!))
        let active = try XCTUnwrap(requests.first)
        active.enter(.awaitingUser(UserInteractionContext(.ruleEditor, isInFront: { false }, bringToFront: {})))
        let queued = IncomingLink(url: URL(string: "https://example.com/queued")!)
        router.route(queued)

        var prompts: [LinkMenuPanel] = []
        let controller = makeController(router: router) { prompts.append($0) }
        let menu = controller.menu
        let clearTitle = "Clear All Deferred Links…"
        XCTAssertNotNil(menu.item(withTitle: "14 links waiting"))
        let clear = try XCTUnwrap(menu.item(withTitle: clearTitle))
        XCTAssertTrue(clear.isEnabled)
        menu.performActionForItem(at: menu.index(of: clear))
        XCTAssertEqual(prompts.count, 1)
        let panel = try XCTUnwrap(prompts.first)
        XCTAssertEqual(panel.heading.stringValue, "Clear 12 deferred links?")
        XCTAssertEqual(panel.buttons.map(\.title), ["Cancel", "Clear"])
        XCTAssertEqual(panel.buttons.first?.keyEquivalent, "\u{1b}")
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
        XCTAssertTrue(panel.buttons.last?.hasDestructiveAction == true)
        XCTAssertEqual(panel.buttons.last?.keyEquivalent, "")
        XCTAssertTrue(controller.isMenuInteraction(in: panel, at: .zero))
        XCTAssertFalse(controller.isMenuInteraction(in: nil, at: .zero))
        panel.buttons[0].performClick(nil)
        XCTAssertFalse(controller.isMenuInteraction(in: panel, at: .zero))
        XCTAssertEqual(router.deferredLinkStore.items, original)

        menu.performActionForItem(at: menu.index(of: clear))
        XCTAssertEqual(prompts.count, 2)
        let second = try XCTUnwrap(prompts.last)
        XCTAssertFalse(panel === second)
        let newLink = router.deferLink(repeated)
        panel.buttons[1].performClick(nil)
        XCTAssertEqual(router.deferredLinkStore.items.count, 13, "A cancelled prompt cannot clear a newer snapshot")
        second.buttons[1].performClick(nil)
        XCTAssertEqual(router.deferredLinkStore.items, [newLink])
        XCTAssertNil(menu.item(withTitle: "2 Earlier Links"))
        XCTAssertNotNil(menu.item(withTitle: "3 links waiting"))
        XCTAssertNotNil(menu.item(withTitle: "Return to Pending Link"))
        XCTAssertEqual(router.activeRequestID, active.id)
        XCTAssertEqual(router.pendingCount, 1)
        NSApp.sendAction(try XCTUnwrap(clear.action), to: clear.target, from: clear)
        XCTAssertEqual(prompts.count, 2, "A detached menu item cannot clear newer links")
        active.finish()
        XCTAssertEqual(requests.last?.link, queued)
        requests.last?.finish()
    }

    func testClearLastDeferredLinkRemovesMenuSectionAndLocalizesConfirmation() throws {
        let (defaults, cleanup) = makeIsolatedUserDefaults()
        defer { cleanup() }
        let language = AppLanguageStore(userDefaults: defaults, systemPreferredLanguages: ["en-US"])
        let router = URLRouter()
        let controller = makeController(router: router, language: language) { panel in
            XCTAssertEqual(panel.heading.stringValue, "清除这 1 条已挂起链接？")
            XCTAssertEqual(panel.buttons.map(\.title), ["取消", "清除"])
            panel.buttons[1].performClick(nil)
        }
        let menu = controller.menu
        XCTAssertNil(menu.item(withTitle: "Clear All Deferred Links…"))
        router.deferLink(IncomingLink(url: URL(fileURLWithPath: "/tmp/report.html")))
        language.select(.simplifiedChinese)
        let clear = try XCTUnwrap(menu.item(withTitle: "清除全部已挂起链接…"))
        menu.performActionForItem(at: menu.index(of: clear))
        XCTAssertTrue(router.deferredLinkStore.items.isEmpty)
        XCTAssertNil(menu.item(withTitle: clear.title))
        XCTAssertNil(menu.item(withTitle: "退出 Eligo 后会清空待处理链接。"))
        XCTAssertTrue(deferredItems(in: menu).isEmpty)
    }

    func testRepeatedHostRowsIncludeEnoughPathToDistinguishThem() {
        let router = URLRouter()
        let source = LinkSource.app(AppSender(name: "Slack", bundleIdentifier: nil, appURL: nil))
        router.deferLink(IncomingLink(url: URL(string: "https://example.com/first?x=1")!, source: source))
        router.deferLink(IncomingLink(url: URL(string: "https://example.com/a-very-long-path-component-that-needs-truncation?x=2#fragment")!, source: source))
        let controller = makeController(router: router)
        let menu = controller.menu

        controller.menuNeedsUpdate(menu)

        let rows = deferredItems(in: menu)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[1].title, "example.com/first?x=1 — Slack")
        XCTAssertTrue(rows[0].title.contains("…"), rows[0].title)
        XCTAssertTrue(rows[0].title.hasPrefix("example.com/a-very-long-path"), rows[0].title)
        XCTAssertTrue(rows[0].title.hasSuffix(" — Slack"), rows[0].title)
        XCTAssertEqual(rows[0].toolTip, "https://example.com/a-very-long-path-component-that-needs-truncation?x=2#fragment")
    }

    func testRecallStartsRoutingSynchronouslyConsumesIDAndCannotBeReused() throws {
        let router = URLRouter()
        let link = IncomingLink(url: URL(string: "https://example.com/recalled")!, source: .unknown)
        let deferred = router.deferLink(link)
        var requests: [RoutingRequest] = []
        router.setHandler { requests.append($0) }
        let controller = makeController(router: router)
        let menu = controller.menu
        controller.menuNeedsUpdate(menu)
        let item = try XCTUnwrap(deferredItems(in: menu).first { $0.representedObject as? DeferredID == deferred.id })

        menu.performActionForItem(at: menu.index(of: item))

        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(request.link, link)
        XCTAssertTrue(request.explicitDecisionRequired)
        XCTAssertEqual(router.activeRequestID, request.id)
        XCTAssertTrue(router.deferredLinkStore.items.isEmpty)
        XCTAssertTrue(deferredItems(in: menu).isEmpty)

        NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item)
        XCTAssertEqual(requests.count, 1, "A stale DeferredID click is a silent no-op")
        request.finish()
    }

    func testRealMenuValidationGreysDeferredRowsWheneverRoutingHasAnyActiveRequest() throws {
        let router = URLRouter()
        let deferred = router.deferLink(IncomingLink(url: URL(string: "https://example.com/deferred")!))
        var finishActive: (@MainActor @Sendable () -> Void)?
        var requests: [RoutingRequest] = []
        router.setHandler { request in
            requests.append(request)
            finishActive = request.finish
        }
        let controller = makeController(router: router)
        let menu = controller.menu
        controller.menuNeedsUpdate(menu)
        func deferredItem() throws -> NSMenuItem {
            try XCTUnwrap(deferredItems(in: menu).first { $0.representedObject as? DeferredID == deferred.id })
        }
        let item = try deferredItem()

        menu.update()
        XCTAssertTrue(item.isEnabled)

        router.route(IncomingLink(url: URL(string: "https://example.com/active")!))
        controller.menuNeedsUpdate(menu)
        let request = try XCTUnwrap(requests.first)

        let scanItem = try deferredItem()
        scanItem.isEnabled = true
        menu.update()
        XCTAssertFalse(scanItem.isEnabled, "menu.update() must revalidate an active scan")

        NSApp.sendAction(try XCTUnwrap(scanItem.action), to: scanItem.target, from: scanItem)
        XCTAssertEqual(requests.count, 1, "A click lost to a newly active request is a silent no-op")
        XCTAssertTrue(router.deferredLinkStore.contains(deferred.id), "The losing DeferredID stays in the store")

        for surface in [UserInteractionSurface.chooser, .recovery, .ruleEditor] {
            request.enter(.awaitingUser(UserInteractionContext(surface, isInFront: { false }, bringToFront: {})))
            controller.menuNeedsUpdate(menu)
            let awaitingItem = try deferredItem()
            awaitingItem.isEnabled = true
            menu.update()
            XCTAssertFalse(awaitingItem.isEnabled, "\(surface) or a Cmd+Tab-frozen chooser keeps recall unavailable")
        }
        request.enter(.launching(LaunchToken()))
        controller.menuNeedsUpdate(menu)
        let launchingItem = try deferredItem()
        launchingItem.isEnabled = true
        menu.update()
        XCTAssertFalse(launchingItem.isEnabled, "Launching keeps recall unavailable")
        request.enter(.settlingActivation(ActivationToken()))
        controller.menuNeedsUpdate(menu)
        let settlingItem = try deferredItem()
        settlingItem.isEnabled = true
        menu.update()
        XCTAssertFalse(settlingItem.isEnabled, "Settling keeps recall unavailable")

        try XCTUnwrap(finishActive)()
        controller.menuNeedsUpdate(menu)
        let inactiveItem = try deferredItem()
        inactiveItem.isEnabled = false
        menu.update()
        XCTAssertTrue(inactiveItem.isEnabled)
    }

    func testWaitingCountIncludesDeferredPendingAndOnlyNonFrontmostAwaitingActiveRequests() throws {
        let router = URLRouter()
        router.deferLink(IncomingLink(url: URL(string: "https://example.com/deferred")!))
        var isInFront = true
        var activeRequest: RoutingRequest?
        router.setHandler { request in
            activeRequest = request
            request.enter(.awaitingUser(UserInteractionContext(.chooser, isInFront: { isInFront }, bringToFront: {})))
        }
        router.route(IncomingLink(url: URL(string: "https://example.com/active")!))
        router.route(IncomingLink(url: URL(string: "https://example.com/pending")!))
        let controller = makeController(router: router)
        let menu = controller.menu
        let request = try XCTUnwrap(activeRequest)

        controller.menuNeedsUpdate(menu)
        XCTAssertNotNil(menu.item(withTitle: "2 links waiting"))
        XCTAssertNil(menu.item(withTitle: "3 links waiting"))

        isInFront = false
        for surface in [UserInteractionSurface.chooser, .recovery, .ruleEditor] {
            request.enter(.awaitingUser(UserInteractionContext(surface, isInFront: { isInFront }, bringToFront: {})))
            controller.menuNeedsUpdate(menu)
            XCTAssertNotNil(menu.item(withTitle: "3 links waiting"), "\(surface) counts once while awaiting away from the front")
        }

        request.enter(.launching(LaunchToken()))
        controller.menuNeedsUpdate(menu)
        XCTAssertNotNil(menu.item(withTitle: "2 links waiting"))
        request.enter(.settlingActivation(ActivationToken()))
        controller.menuNeedsUpdate(menu)
        XCTAssertNotNil(menu.item(withTitle: "2 links waiting"))

        isInFront = true
        try XCTUnwrap(activeRequest).finish()
        controller.menuNeedsUpdate(menu)
        XCTAssertNotNil(menu.item(withTitle: "1 link waiting"))
    }

    func testDeferredFeedbackCannotTakeFocusWhenTheChooserOrdersOut() async throws {
        let router = URLRouter()
        let controller = makeController(router: router, statusItem: NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength))

        controller.showDeferredLinkFeedback()
        XCTAssertNil(controller.confirmationPanel, "The click event finishes before feedback is posted")
        await nextMainQueueTurn()

        let feedback = try XCTUnwrap(controller.confirmationPanel)
        let message = try XCTUnwrap(feedback.contentView?.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertEqual(message.stringValue, "Link still pending — return to it from the Eligo menu")
        XCTAssertFalse(message.stringValue.contains("https://"))
        XCTAssertTrue(feedback.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(feedback.canBecomeKey)
        XCTAssertFalse(feedback.canBecomeMain)
        XCTAssertTrue(feedback.ignoresMouseEvents)
        XCTAssertFalse(feedback.isKeyWindow)

        let toggle = try XCTUnwrap(controller.menu.item(withTitle: "Always Show Chooser"))
        controller.menu.performActionForItem(at: controller.menu.index(of: toggle))
        let replacement = try XCTUnwrap(controller.confirmationPanel)
        XCTAssertFalse(feedback.isVisible)
        XCTAssertEqual(replacement.title, "Always Show Chooser is On")
        XCTAssertFalse(replacement.canBecomeKey)
        XCTAssertFalse(replacement.canBecomeMain)
    }

    func testDeferredFeedbackWithoutAnIconStaysAtTheTopWithoutAnArrow() async throws {
        let item = NSStatusItem()
        let controller = makeController(router: URLRouter(), statusItem: item)
        defer { controller.confirmationPanel?.orderOut(nil) }
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        XCTAssertNil(MenuFeedbackAnchor.visible(for: item))
        let anchor = try XCTUnwrap(MenuFeedbackAnchor.actionFeedback(for: item))
        XCTAssertFalse(anchor.showsArrow)

        controller.showDeferredLinkFeedback()
        await nextMainQueueTurn()
        let panel = try XCTUnwrap(controller.confirmationPanel)
        XCTAssertEqual(panel.title, "Link still pending — return to it from the Eligo menu")
        XCTAssertEqual(panel.frame.midX, screen.midX, accuracy: 0.5)
        XCTAssertEqual(panel.frame.maxY, screen.maxY - 6, accuracy: 0.5)
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.ignoresMouseEvents)

        let plainFrame = panel.frame
        let content = try XCTUnwrap(panel.contentView)
        let message = try XCTUnwrap(content.subviews.compactMap { $0 as? NSTextField }.first)
        func assertMessageCenteredInBody() {
            content.layoutSubtreeIfNeeded()
            let rect = content.convert(message.alignmentRect(forFrame: message.frame), to: nil)
            XCTAssertEqual(message.alignment, .center)
            XCTAssertEqual(rect.midX, plainFrame.width / 2, accuracy: 0.5)
            XCTAssertEqual(rect.midY, plainFrame.height / 2, accuracy: 0.5)
        }
        assertMessageCenteredInBody()
        let icon = MenuFeedbackAnchor(point: NSPoint(x: screen.minX + 18, y: screen.maxY), screen: screen)
        panel.position(at: icon)
        XCTAssertEqual(panel.frame.height, plainFrame.height + 7, accuracy: 0.5)
        XCTAssertEqual(panel.frame.minX + panel.tipX, icon.point.x, accuracy: 0.5)
        assertMessageCenteredInBody()
        panel.position(at: anchor)
        XCTAssertEqual(panel.frame, plainFrame)
        assertMessageCenteredInBody()

        let toggle = try XCTUnwrap(controller.menu.item(withTitle: "Always Show Chooser"))
        controller.menu.performActionForItem(at: controller.menu.index(of: toggle))
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(controller.confirmationPanel?.title, "Always Show Chooser is On")
    }

    func testDeferredCopySwitchesLanguage() throws {
        let (defaults, cleanup) = makeIsolatedUserDefaults()
        defer { cleanup() }
        let language = AppLanguageStore(userDefaults: defaults, systemPreferredLanguages: ["en-US"])
        let router = URLRouter()
        router.deferLink(IncomingLink(url: URL(string: "https://example.com/deferred")!, source: .unknown))
        let controller = makeController(router: router, language: language)
        let menu = controller.menu

        language.select(.simplifiedChinese)
        XCTAssertEqual(deferredItems(in: menu).first?.title, "example.com — 来源未知")
        XCTAssertNotNil(menu.items.first { $0.title == "退出 Eligo 后会清空待处理链接。" })

        language.select(.english)
        XCTAssertEqual(deferredItems(in: menu).first?.title, "example.com — Unknown source")
        XCTAssertNotNil(menu.items.first { $0.title == "Deferred links are cleared when Eligo quits." })
    }

    private func nextMainQueueTurn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}
