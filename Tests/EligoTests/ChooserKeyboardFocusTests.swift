import AppKit
import XCTest
@testable import Eligo

@MainActor
final class ChooserKeyboardFocusTests: XCTestCase {
    func testRecoveryKeyboardKeepsFocusedActionsAndDefaultSeparate() throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for settingsOnly in [false, true] {
            for (key, characters, command) in [(UInt16(36), "\r", false), (76, "\u{3}", false), (36, "\r", true), (76, "\u{3}", true)] {
                var panel: NSPanel?
                var actions: [String] = []
                let controller = ChooserWindowController(appLanguageStore: makeEnglishAppLanguageStore(),
                    displayPanel: { panel = $0 }, isPanelVisible: { $0.isVisible },
                    mouseEvents: ChooserMouseEventSource().events, pasteboard: board)
                let url = URL(string: "https://example.com/recovery")!
                controller.presentRecovery(link: IncomingLink(url: url, source: .unknown), message: "Recovery required",
                    actions: settingsOnly ? [] : [
                        ChooserRecoveryAction(title: "Open Again") { actions.append("reopen") },
                        ChooserRecoveryAction(title: "Choose Another Browser", isDefault: true) { actions.append("choose") }
                    ], copyAndOpenSettings: ChooserRecoveryAction(title: "Copy Link and Open Settings", isDefault: settingsOnly) {
                        XCTAssertEqual(board.string(forType: .string), url.absoluteString)
                        actions.append("settings")
                    }, onCancel: { actions.append("cancel") })
                let window = try XCTUnwrap(panel)
                window.orderFront(nil)
                XCTAssertTrue(window.styleMask.contains(.nonactivatingPanel))
                XCTAssertTrue(window.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
                XCTAssertFalse(window.hidesOnDeactivate)
                XCTAssertTrue(window.allowsToolTipsWhenApplicationIsInactive)
                let root = try XCTUnwrap(window.initialFirstResponder)
                XCTAssertTrue(window.firstResponder === root)
                XCTAssertEqual(root.accessibilityLabel(), "Action needed")
                XCTAssertEqual(root.accessibilityValue() as? String, "Recovery required")
                func descendants(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants($0) } }
                let views = descendants(root)
                let source = try XCTUnwrap(views.compactMap { $0 as? LinkSourceView }.first)
                let title = try XCTUnwrap(views.compactMap { $0 as? URLTitleView }.first)
                let message = try XCTUnwrap(views.compactMap { $0 as? NSTextField }.first { $0.stringValue == "Recovery required" })
                root.layoutSubtreeIfNeeded()
                XCTAssertEqual(source.frame.height, LinkSourceView.lineHeight)
                XCTAssertEqual(source.frame.width, title.frame.width)
                XCTAssertFalse(source.convert(source.bounds, to: root).intersects(title.convert(title.bounds, to: root)))
                XCTAssertFalse(source.convert(source.bounds, to: root).intersects(message.convert(message.bounds, to: root)))
                sendTab(to: window)
                XCTAssertTrue(window.firstResponder === title.copyButton)
                try pressActivationKey(36, characters: "\r", in: window)
                XCTAssertEqual(board.string(forType: .string), url.absoluteString)
                XCTAssertTrue(actions.isEmpty, "Focused Copy must not run the default action")
                sendTab(to: window, backwards: true)
                XCTAssertTrue(window.firstResponder === root)
                let count = settingsOnly ? 5 : 7
                for _ in 0..<count { sendTab(to: window) }
                XCTAssertTrue(window.firstResponder === root, "Tab must cycle through every recovery control")
                sendTab(to: window, backwards: true)
                XCTAssertEqual((window.firstResponder as? NSButton)?.title, "Cancel")
                XCTAssertTrue(window.makeFirstResponder(root))
                try pressActivationKey(key, characters: characters, modifiers: command ? .command : [], in: window)
                XCTAssertEqual(actions, [settingsOnly ? "settings" : "choose"])
                XCTAssertFalse(window.isVisible)
                withExtendedLifetime(controller) {}
            }
        }
    }

    func testScanTimeoutChooserCanTabToRescanAndActivateItFromTheKeyboard() throws {
        for (key, characters) in [(UInt16(36), "\r"), (UInt16(49), " ")] {
            var rescans = 0
            let presentation = try makePresentation(browsers: [], onRescan: { rescans += 1 }) { _ in XCTFail("Rescan must keep the request") }
            defer { presentation.pasteboard.releaseGlobally() }
            for _ in 0..<3 { sendTab(to: presentation.panel) }
            XCTAssertEqual((presentation.panel.firstResponder as? NSView)?.accessibilityIdentifier(), "chooser.rescan")
            presentation.panel.sendEvent(chooserKeyEvent(keyCode: key, characters: characters, windowNumber: presentation.panel.windowNumber))
            XCTAssertEqual(rescans, 1)
        }
    }

    func testFocusedCancelDiscardsOnceWithReturnKeypadEnterOrSpace() throws {
        for browsers in [makeBrowsers(), []] {
            for (keyCode, characters) in [(UInt16(36), "\r"), (76, "\u{3}"), (49, " ")] {
                var completions: [OpenDestinationID?] = []
                let presentation = try makePresentation(browsers: browsers) { completions.append($0?.id) }
                defer { presentation.pasteboard.releaseGlobally() }
                defer { withExtendedLifetime(presentation.controller) {} }
                let panel = presentation.panel
                sendTab(to: panel, backwards: true)
                let cancel = try XCTUnwrap(panel.firstResponder as? NSButton)
                XCTAssertEqual(cancel.accessibilityIdentifier(), "chooser.cancel")
                XCTAssertEqual(cancel.accessibilityLabel(), "Cancel")
                XCTAssertEqual(cancel.accessibilityHelp(), "Escape: discard this link")
                XCTAssertTrue(completions.isEmpty)

                try pressActivationKey(keyCode, characters: characters, in: panel)
                XCTAssertFalse(cancel.isEnabled)
                XCTAssertFalse(cancel.accessibilityPerformPress())
                XCTAssertEqual(completions, [nil])
            }
        }
    }

    func testCommandReturnAndVisibleRuleButtonUseCurrentSelection() throws {
        let browsers = makeBrowsers()
        for keyCode: UInt16 in [36, 76] {
            let presentation = try makePresentation(browsers: browsers) { _ in XCTFail("创建规则不能取消或打开链接") }
            defer { presentation.pasteboard.releaseGlobally() }
            defer { presentation.view.onCancel = nil }
            var requests: [OpenDestinationID] = []
            presentation.view.onCreateRule = { host, destination in
                XCTAssertEqual(host, "example.com")
                requests.append(destination.id)
            }
            let rows = browserChooserRows(in: presentation.view)
            let safari = try XCTUnwrap(rows.first)
            let chrome = try XCTUnwrap(rows.dropFirst().first)
            XCTAssertTrue(presentation.panel.makeFirstResponder(try XCTUnwrap(browserChooserPrivateButton(in: chrome))))
            safari.mouseEntered(with: chooserMouseEvent(
                location: safari.convert(NSPoint(x: 10, y: 20), to: nil), windowNumber: presentation.panel.windowNumber
            ))
            XCTAssertTrue(presentation.panel.performKeyEquivalent(with: chooserKeyEvent(
                keyCode: keyCode, characters: "\r", modifiers: .command, windowNumber: presentation.panel.windowNumber
            )))
            let button = try XCTUnwrap(presentation.view.subviews.compactMap { $0 as? NSButton }.first {
                $0.accessibilityIdentifier() == "chooser.createRule"
            })
            XCTAssertTrue(presentation.panel.makeFirstResponder(button))
            presentation.panel.sendEvent(chooserKeyEvent(keyCode: 36, characters: "\r", windowNumber: presentation.panel.windowNumber))
            XCTAssertEqual(requests, Array(repeating: OpenDestinationID(browserID: browsers[0].id, mode: .normal), count: 2))
        }
    }

    func testRoutingHintMarksExactModeWithoutChangingRecentSelection() throws {
        _ = NSApplication.shared
        let browsers = [
            Browser(name: "Safari", bundleIdentifier: "com.apple.Safari", appURL: URL(fileURLWithPath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"), priority: 1, isCustom: false),
            Browser(name: "Google Chrome", bundleIdentifier: "com.google.Chrome", appURL: URL(fileURLWithPath: "/Applications/Google Chrome.app"), priority: 2, isCustom: false),
            Browser(name: "Firefox", bundleIdentifier: "org.mozilla.firefox", appURL: URL(fileURLWithPath: "/Applications/Firefox.app"), priority: 3, isCustom: false)
        ]
        let cases: [(OpeningMode, String?, String)] = [
            (.normal, "github.com", "规则目标：github.com → Google Chrome（普通）"),
            (.privateBrowsing, "github.com", "规则目标：github.com → Google Chrome（隐私）"),
            (.normal, nil, "范围外默认目标：Google Chrome（普通）")
        ]
        for (mode, matchedDomain, tooltip) in cases {
            let target = OpenDestinationID(browserID: browsers[1].id, mode: mode)
            let hint = matchedDomain.map { ChooserRoutingHint.domainRule(target, domain: $0) } ?? .bypass(target)
            let view = ChooserView(link: IncomingLink(url: URL(string: "https://github.com/openai/codex/pull/42?tab=files#discussion")!),
                destinations: DestinationCatalog(enabledBrowsers: browsers).destinations, recentBrowserID: browsers[0].id,
                routingHint: hint, language: .simplifiedChinese)
            view.onSelect = { _ in }
            view.onCreateRule = { _, _ in }
            let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            window.appearance = NSAppearance(named: .aqua)
            defer { window.close() }
            view.layoutSubtreeIfNeeded()
            let rows = browserChooserRows(in: view)
            XCTAssertEqual(rows[0].accessibilityValue() as? String, "已选择")
            let markers = rows.flatMap(\.subviews).filter { $0.accessibilityIdentifier() == "chooser.routingHint" }
            XCTAssertEqual(markers.count, 1)
            XCTAssertTrue(markers[0].superview === rows[1])
            XCTAssertEqual(markers[0].toolTip, tooltip)
            var selected: OpenDestinationID?
            view.onSelect = { selected = $0.id }
            _ = view.handleKeyDown(chooserKeyEvent(keyCode: 36, characters: "\r"))
            XCTAssertEqual(selected, OpenDestinationID(browserID: browsers[0].id, mode: .normal))
            if mode == .privateBrowsing {
                let marker = try XCTUnwrap(markers.first)
                let button = try XCTUnwrap(browserChooserPrivateButton(in: rows[1]))
                let point = marker.convert(NSPoint(x: marker.bounds.midX, y: marker.bounds.midY), to: nil)
                for hidden in [false, true] {
                    marker.isHidden = hidden
                    selected = nil
                    let hit = try XCTUnwrap(view.hitTest(point) as? NSButton)
                    XCTAssertTrue(hit === button)
                    hit.performClick(nil)
                    XCTAssertEqual(selected, target)
                }
                marker.isHidden = false
            }
            if matchedDomain != nil, let directory = ProcessInfo.processInfo.environment["ELIGO_UX_PREVIEW_DIR"] {
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent("rule-\(mode.rawValue).png"))
            }
        }
    }

    func testPanelDigitShortcutsOpenOnlyTheRequestedMode() throws {
        let browsers = makeBrowsers()
        let cases: [(NSEvent.ModifierFlags, String, OpeningMode)] = [([], "2", .normal), (.shift, "@", .privateBrowsing)]
        for (modifiers, characters, mode) in cases {
            var opened: [OpenDestinationID?] = []
            let presentation = try makePresentation(browsers: browsers) { opened.append($0?.id) }
            defer { presentation.pasteboard.releaseGlobally() }
            let panel = presentation.panel
            panel.sendEvent(chooserKeyEvent(keyCode: 18, characters: "!", modifiers: .shift, windowNumber: panel.windowNumber))
            panel.sendEvent(chooserKeyEvent(keyCode: 19, characters: "2", modifiers: .command, windowNumber: panel.windowNumber))
            XCTAssertTrue(opened.isEmpty)
            panel.sendEvent(chooserKeyEvent(keyCode: 19, characters: characters, modifiers: modifiers, windowNumber: panel.windowNumber))
            XCTAssertEqual(opened, [OpenDestinationID(browserID: browsers[1].id, mode: mode)])
            withExtendedLifetime(presentation.controller) {}
        }
    }

    func testEditShortcutsStopAtChooserAndLeaveItsCurrentSelectionIntact() throws {
        let browsers = makeBrowsers()
        var selections: [OpenDestinationID?] = []
        let presentation = try makePresentation(browsers: browsers) { selections.append($0?.id) }
        defer { presentation.pasteboard.releaseGlobally() }
        defer { withExtendedLifetime(presentation.controller) { presentation.view.onCancel?() } }
        let panel = presentation.panel
        XCTAssertTrue(panel.canBecomeMain)
        for (code, character) in [(UInt16(7), "x"), (8, "c"), (9, "v"), (0, "a")] {
            let event = chooserKeyEvent(keyCode: code, characters: character, modifiers: .command,
                                        windowNumber: panel.windowNumber)
            XCTAssertTrue(panel.performKeyEquivalent(with: event))
            XCTAssertTrue(panel.firstResponder === presentation.view)
            XCTAssertTrue(selections.isEmpty)
        }
        panel.sendEvent(chooserKeyEvent(keyCode: 36, characters: "\r", windowNumber: panel.windowNumber))
        XCTAssertEqual(selections, [OpenDestinationID(browserID: browsers[0].id, mode: .normal)])
    }

    func testTabToNormalRowHighlightsAndActivatesThatBrowser() throws {
        let browsers = makeBrowsers()
        for (keyCode, characters) in [(UInt16(36), "\r"), (76, "\u{3}"), (49, " ")] {
            var completions: [OpenDestinationID?] = []
            let presentation = try makePresentation(browsers: browsers) {
                completions.append($0?.id)
            }
            defer { withExtendedLifetime(presentation.controller) { presentation.view.onCancel?() } }
            defer { presentation.pasteboard.releaseGlobally() }
            let changeCount = presentation.pasteboard.changeCount
            let rows = browserChooserRows(in: presentation.view)
            let safari = try XCTUnwrap(rows.first)
            let chrome = try XCTUnwrap(rows.dropFirst().first)
            XCTAssertEqual(safari.accessibilityValue() as? String, "Selected")
            XCTAssertTrue(presentation.panel.firstResponder === presentation.view)
            XCTAssertFalse(presentation.panel.autorecalculatesKeyViewLoop)

            sendTab(to: presentation.panel)
            XCTAssertEqual((presentation.panel.firstResponder as? NSView)?.accessibilityIdentifier(), "chooser.copyLink")
            sendTab(to: presentation.panel)
            XCTAssertEqual((presentation.panel.firstResponder as? NSView)?.accessibilityIdentifier(), "chooser.expandLink")
            sendTab(to: presentation.panel)
            XCTAssertTrue(presentation.panel.firstResponder === safari)
            sendTab(to: presentation.panel)
            assertFocused(chrome, in: presentation.panel)
            XCTAssertEqual(safari.accessibilityValue() as? String, "Not selected")
            XCTAssertTrue(completions.isEmpty, "Tab must only focus and highlight, never open")

            try pressActivationKey(keyCode, characters: characters, in: presentation.panel)
            XCTAssertEqual(completions, [OpenDestinationID(browserID: browsers[1].id, mode: .normal)])
            XCTAssertEqual(presentation.pasteboard.changeCount, changeCount)
            XCTAssertFalse(chrome.isEnabled, "Completed controls must not remain actionable")
        }
    }

    func testTabbedPrivateButtonOpensItsBrowserWhenAnotherRowIsHighlighted() throws {
        let browsers = Array(makeBrowsers().prefix(2))
        for backwards in [false, true] {
            for (keyCode, characters) in [(UInt16(36), "\r"), (76, "\u{3}"), (49, " ")] {
                var opened: [OpenDestinationID?] = []
                let presentation = try makePresentation(browsers: browsers, onCreateRule: { _, _ in
                    XCTFail("键盘只应触发聚焦的隐私按钮")
                }) { opened.append($0?.id) }
                defer { withExtendedLifetime(presentation.controller) { presentation.view.onCancel?() } }
                defer { presentation.pasteboard.releaseGlobally() }
                let panel = presentation.panel
                let rows = browserChooserRows(in: presentation.view)
                let safari = try XCTUnwrap(rows.first)
                let chrome = try XCTUnwrap(rows.last)
                let privateButton = try XCTUnwrap(browserChooserPrivateButton(in: chrome))

                if backwards {
                    sendTab(to: panel, backwards: true)
                    XCTAssertEqual((panel.firstResponder as? NSView)?.accessibilityIdentifier(), "chooser.cancel")
                    sendTab(to: panel, backwards: true)
                    XCTAssertEqual((panel.firstResponder as? NSView)?.accessibilityIdentifier(), "chooser.createRule")
                    sendTab(to: panel, backwards: true)
                } else {
                    for _ in 0..<5 { sendTab(to: panel) }
                }
                safari.mouseEntered(with: chooserMouseEvent(
                    location: safari.convert(NSPoint(x: 10, y: 20), to: nil), windowNumber: panel.windowNumber
                ))
                XCTAssertTrue(panel.firstResponder === privateButton)
                XCTAssertEqual(safari.accessibilityValue() as? String, "Selected")
                XCTAssertTrue(opened.isEmpty)

                try pressActivationKey(keyCode, characters: characters, in: panel)
                XCTAssertEqual(opened, [OpenDestinationID(browserID: browsers[1].id, mode: .privateBrowsing)])
            }
        }
    }

    func testTabSkipsHiddenAndDisabledRowActionsUntilTheyAreAvailableAgain() throws {
        let presentation = try makePresentation(browsers: makeBrowsers()) { destination in XCTAssertNil(destination) }
        defer { withExtendedLifetime(presentation.controller) { presentation.view.onCancel?() } }
        defer { presentation.pasteboard.releaseGlobally() }
        let panel = presentation.panel
        let rows = browserChooserRows(in: presentation.view)
        let safari = try XCTUnwrap(rows.first)
        let chrome = try XCTUnwrap(rows.dropFirst().first)
        let chromePrivate = try XCTUnwrap(browserChooserPrivateButton(in: chrome))
        let zen = try XCTUnwrap(rows.last)

        XCTAssertTrue(panel.makeFirstResponder(chrome))
        chromePrivate.isHidden = true
        sendTab(to: panel)
        XCTAssertTrue(panel.firstResponder === zen)
        chromePrivate.isHidden = false
        sendTab(to: panel, backwards: true)
        XCTAssertTrue(panel.firstResponder === chromePrivate)

        XCTAssertTrue(panel.makeFirstResponder(zen))
        chrome.isHidden = true
        sendTab(to: panel, backwards: true)
        XCTAssertTrue(panel.firstResponder === safari)
        chrome.isHidden = false
        chrome.isEnabled = false
        sendTab(to: panel)
        XCTAssertTrue(panel.firstResponder === zen)
        chrome.isEnabled = true
        sendTab(to: panel, backwards: true)
        XCTAssertTrue(panel.firstResponder === chromePrivate)
    }

    func testReverseTabToZenNormalHighlightsAndActivatesZen() throws {
        let browsers = makeBrowsers()
        var completions: [OpenDestinationID?] = []
        let presentation = try makePresentation(browsers: browsers) { completions.append($0?.id) }
        defer { withExtendedLifetime(presentation.controller) { presentation.view.onCancel?() } }
        defer { presentation.pasteboard.releaseGlobally() }
        let rows = browserChooserRows(in: presentation.view)
        let zen = try XCTUnwrap(rows.last)
        let zenPrivate = try XCTUnwrap(browserChooserPrivateButton(in: zen))

        sendTab(to: presentation.panel, backwards: true)
        XCTAssertEqual((presentation.panel.firstResponder as? NSView)?.accessibilityIdentifier(), "chooser.cancel")
        sendTab(to: presentation.panel, backwards: true)
        XCTAssertTrue(presentation.panel.firstResponder === zenPrivate)
        sendTab(to: presentation.panel, backwards: true)
        assertFocused(zen, in: presentation.panel)
        XCTAssertEqual(rows.first?.accessibilityValue() as? String, "Not selected")
        XCTAssertTrue(completions.isEmpty)
        presentation.panel.sendEvent(chooserKeyEvent(
            keyCode: 36, characters: "\r", windowNumber: presentation.panel.windowNumber
        ))
        XCTAssertEqual(completions, [OpenDestinationID(browserID: browsers[2].id, mode: .normal)])
    }

    func testFocusedNormalActionWinsOverSubsequentMouseHover() throws {
        let browsers = makeBrowsers()
        var completions: [OpenDestinationID?] = []
        let presentation = try makePresentation(browsers: browsers) { completions.append($0?.id) }
        defer { withExtendedLifetime(presentation.controller) { presentation.view.onCancel?() } }
        defer { presentation.pasteboard.releaseGlobally() }
        let rows = browserChooserRows(in: presentation.view)
        let safari = try XCTUnwrap(rows.first)
        let chrome = try XCTUnwrap(rows.dropFirst().first)
        for _ in 0..<4 { sendTab(to: presentation.panel) }
        assertFocused(chrome, in: presentation.panel)

        safari.mouseEntered(with: chooserMouseEvent(
            location: safari.convert(NSPoint(x: 10, y: 20), to: nil),
            windowNumber: presentation.panel.windowNumber
        ))
        XCTAssertEqual(safari.accessibilityValue() as? String, "Selected")
        XCTAssertTrue(presentation.panel.firstResponder === chrome)
        XCTAssertTrue(chrome.isAccessibilityFocused())
        presentation.panel.sendEvent(chooserKeyEvent(
            keyCode: 36, characters: "\r", windowNumber: presentation.panel.windowNumber
        ))
        XCTAssertEqual(completions, [OpenDestinationID(browserID: browsers[1].id, mode: .normal)])
    }

    func testShiftEnterFromTabbedNormalRowPreservesPrivateContract() throws {
        let browsers = makeBrowsers()
        for browserIndex in [0, 1] {
            for keyCode: UInt16 in [36, 76] {
                var completions: [OpenDestinationID?] = []
                let presentation = try makePresentation(browsers: browsers) { completions.append($0?.id) }
                defer { withExtendedLifetime(presentation.controller) { presentation.view.onCancel?() } }
                defer { presentation.pasteboard.releaseGlobally() }
                let changeCount = presentation.pasteboard.changeCount
                let row = try XCTUnwrap(browserChooserRows(in: presentation.view).dropFirst(browserIndex).first)
                for _ in 0..<(browserIndex + 3) { sendTab(to: presentation.panel) }
                assertFocused(row, in: presentation.panel)
                presentation.panel.sendEvent(chooserKeyEvent(
                    keyCode: keyCode, characters: keyCode == 36 ? "\r" : "\u{3}",
                    modifiers: .shift, windowNumber: presentation.panel.windowNumber
                ))
                if browserIndex == 1 {
                    XCTAssertEqual(completions, [OpenDestinationID(browserID: browsers[1].id, mode: .privateBrowsing)])
                } else {
                    XCTAssertTrue(completions.isEmpty)
                    assertFocused(row, in: presentation.panel)
                }
                XCTAssertEqual(presentation.pasteboard.changeCount, changeCount)
            }
        }
    }

    func testShiftEnterOnFocusedPrivateButtonUsesTheHighlightedBrowser() throws {
        let browsers = makeBrowsers()
        for (keyCode, characters) in [(UInt16(36), "\r"), (76, "\u{3}")] {
            var opened: [OpenDestinationID?] = []
            let presentation = try makePresentation(browsers: browsers, showPanel: true) { opened.append($0?.id) }
            defer { withExtendedLifetime(presentation.controller) { presentation.view.onCancel?() } }
            defer { presentation.pasteboard.releaseGlobally() }
            let panel = presentation.panel
            let rows = browserChooserRows(in: presentation.view)
            let safari = try XCTUnwrap(rows.first)
            let chrome = try XCTUnwrap(rows.dropFirst().first)
            let zen = try XCTUnwrap(rows.last)
            let chromePrivate = try XCTUnwrap(browserChooserPrivateButton(in: chrome))
            XCTAssertTrue(panel.makeFirstResponder(chromePrivate))

            func hover(_ row: NSControl) {
                row.mouseEntered(with: chooserMouseEvent(
                    location: row.convert(NSPoint(x: 10, y: 20), to: nil), windowNumber: panel.windowNumber
                ))
                XCTAssertEqual(row.accessibilityValue() as? String, "Selected")
                XCTAssertTrue(panel.firstResponder === chromePrivate)
            }

            hover(safari)
            XCTAssertTrue(panel.isVisible)
            try pressActivationKey(keyCode, characters: characters, modifiers: .shift, in: panel)
            XCTAssertTrue(panel.isVisible, "Safari 不支持隐私模式，按键后选择器应保持可见")
            XCTAssertTrue(opened.isEmpty)
            XCTAssertTrue(panel.firstResponder === chromePrivate)
            XCTAssertTrue(chromePrivate.isEnabled)

            hover(zen)
            try pressActivationKey(keyCode, characters: characters, modifiers: .shift, in: panel)
            XCTAssertEqual(opened, [OpenDestinationID(browserID: browsers[2].id, mode: .privateBrowsing)])
        }
    }

    func testReopenedForegroundPanelStartsAtChooserAndTabsToCopy() throws {
        let app = NSApplication.shared
        try XCTSkipUnless(app.isRunning && app.activationPolicy() != .prohibited,
                          "此用例需要运行 AppKit 事件循环且可激活的应用宿主")
        let board = NSPasteboard(name: .init("EligoTests.Reopen.\(UUID())"))
        defer { board.releaseGlobally() }
        let settings = EligoWindow(contentRect: NSRect(x: 100, y: 100, width: 320, height: 240),
                                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        settings.isReleasedWhenClosed = false
        defer { settings.close() }
        let mouse = ChooserMouseEventSource()
        let controller = ChooserWindowController(appLanguageStore: makeEnglishAppLanguageStore(),
            mouseEvents: mouse.events, now: { mouse.now }, pasteboard: board)
        var completed: [OpenDestinationID?] = []
        func present(_ browsers: [Browser]) throws -> (panel: NSPanel, view: ChooserView) {
            controller.present(
                link: IncomingLink(url: URL(string: "https://example.com/reopen")!),
                destinations: DestinationCatalog(enabledBrowsers: browsers).destinations,
                recentBrowserID: browsers.last?.id
            ) { completed.append($0?.id) }
            let deadline = Date(timeIntervalSinceNow: 3)
            while !controller.isInFront && Date() < deadline {
                if let event = app.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.02),
                                             inMode: .default, dequeue: true) {
                    app.sendEvent(event)
                }
            }
            XCTAssertTrue(controller.isInFront)
            let panel = try XCTUnwrap(app.windows.compactMap { $0 as? NSPanel }.first { $0.delegate === controller })
            let view = try XCTUnwrap(browserChooserView(in: panel.contentView))
            XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
            XCTAssertTrue(panel.isOnActiveSpace)
            XCTAssertTrue(panel.occlusionState.contains(.visible))
            XCTAssertTrue(panel.isVisible)
            XCTAssertTrue(app.keyWindow === panel)
            XCTAssertTrue(app.mainWindow === panel)
            XCTAssertTrue(settings.isVisible)
            XCTAssertFalse(settings.isMiniaturized)
            return (panel, view)
        }

        let browsers = (0..<30).map { makeBrowser(name: "Browser \($0)", bundleIdentifier: "test.reopen.\($0)") }
        settings.makeKeyAndOrderFront(nil)
        let first = try present(browsers)
        defer { first.view.onCancel?() }
        let lastRow = try XCTUnwrap(browserChooserRows(in: first.view).last)
        XCTAssertTrue(first.panel.makeFirstResponder(lastRow))
        XCTAssertTrue(first.panel.firstResponder === lastRow)
        first.panel.sendEvent(chooserKeyEvent(keyCode: 53, characters: "\u{1B}", windowNumber: first.panel.windowNumber))
        XCTAssertEqual(completed, [nil])
        XCTAssertFalse(first.panel.isVisible)

        settings.makeKeyAndOrderFront(nil)
        let reopened = try present([browsers[29], browsers[0]])
        defer { reopened.view.onCancel?() }
        XCTAssertFalse(reopened.panel === first.panel)
        XCTAssertTrue(reopened.panel.firstResponder === reopened.view)
        settings.makeKeyAndOrderFront(nil)
        XCTAssertTrue(app.mainWindow === settings)
        XCTAssertFalse(controller.isInFront)
        controller.bringToFront()
        XCTAssertTrue(controller.isInFront)
        XCTAssertTrue(app.mainWindow === reopened.panel)
        XCTAssertTrue(reopened.panel.firstResponder === reopened.view)
        sendTab(to: reopened.panel)
        XCTAssertEqual((reopened.panel.firstResponder as? NSView)?.accessibilityIdentifier(), "chooser.copyLink")
        XCTAssertEqual(completed, [nil])

        // Only a running AppKit host can report the successor's occlusion and key window.
        let title = try XCTUnwrap((reopened.panel.firstResponder as? NSView)?.superview as? URLTitleView)
        title.expandButton.performClick(nil)
        XCTAssertTrue(reopened.panel.childWindows?.first?.isKeyWindow == true)
        try XCTUnwrap(mouse.globalHandlers.last)(mouse.click())
        XCTAssertFalse(settings.isKeyWindow)
        XCTAssertFalse(settings.isMainWindow)
        XCTAssertEqual(completed, [nil, nil])

        let next = try present([browsers[0]])
        defer { next.view.onCancel?() }
        XCTAssertTrue(LinkPanel.isOnScreen(next.panel))
        next.panel.sendEvent(chooserKeyEvent(keyCode: 18, characters: "1", windowNumber: next.panel.windowNumber))
        XCTAssertEqual(completed, [nil, nil, OpenDestinationID(browserID: browsers[0].id, mode: .normal)])
        XCTAssertTrue(settings.canBecomeKey)

        let pinned = try present([browsers[0]])
        defer { pinned.view.onCancel?() }
        sendTab(to: pinned.panel)
        let pinnedTitle = try XCTUnwrap((pinned.panel.firstResponder as? NSView)?.superview as? URLTitleView)
        pinnedTitle.expandButton.performClick(nil)
        XCTAssertTrue(pinned.panel.childWindows?.first?.isKeyWindow == true)
        let row = try XCTUnwrap(browserChooserRows(in: pinned.view).first)
        let center = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
        let click = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: center, modifierFlags: [], timestamp: mouse.now + 1,
            windowNumber: pinned.panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        // A synthetic click can still reach the row in a foreground test host.
        // Observe key status at hit testing, before AppKit handles activation.
        final class FocusProbe: NSView {
            var wasKeyAtFirstHit: Bool?

            override func hitTest(_ point: NSPoint) -> NSView? {
                if wasKeyAtFirstHit == nil { wasKeyAtFirstHit = window?.isKeyWindow }
                return nil
            }
        }
        let probe = FocusProbe(frame: row.bounds)
        row.addSubview(probe)
        pinned.panel.sendEvent(click)
        XCTAssertEqual(probe.wasKeyAtFirstHit, true)
        XCTAssertFalse(pinned.panel.isVisible)
        let destination = OpenDestinationID(browserID: browsers[0].id, mode: .normal)
        XCTAssertEqual(completed, [nil, nil, destination, destination])
    }

    func testOutsideClickFadeWithoutSuccessorDoesNotPromoteSettings() throws {
        let app = NSApplication.shared
        try XCTSkipUnless(app.isRunning && app.activationPolicy() != .prohibited,
                          "此用例需要运行 AppKit 事件循环且可激活的应用宿主")
        let settings = EligoWindow(contentRect: NSRect(x: 100, y: 100, width: 320, height: 240),
                                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        settings.isReleasedWhenClosed = false
        defer { settings.close() }
        settings.makeKeyAndOrderFront(nil)

        let mouse = ChooserMouseEventSource()
        var deferred: [URL] = []
        let controller = ChooserWindowController(
            appLanguageStore: makeEnglishAppLanguageStore(),
            mouseEvents: mouse.events, now: { mouse.now },
            onDeferLink: { deferred.append($0.url) }
        )
        let url = URL(string: "https://example.com/fade")!
        let browser = makeBrowser(name: "Browser", bundleIdentifier: "test.fade")
        controller.present(link: IncomingLink(url: url),
                           destinations: DestinationCatalog(enabledBrowsers: [browser]).destinations,
                           recentBrowserID: nil) { XCTAssertNil($0) }
        func waitWhile(_ condition: () -> Bool) {
            let deadline = Date(timeIntervalSinceNow: 3)
            while condition() && Date() < deadline {
                if let event = app.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.02),
                                             inMode: .default, dequeue: true) {
                    app.sendEvent(event)
                }
            }
        }
        waitWhile { !controller.isInFront }
        let panel = try XCTUnwrap(app.windows.compactMap { $0 as? NSPanel }.first { $0.delegate === controller })
        XCTAssertTrue(panel.isKeyWindow)
        XCTAssertTrue(panel.isMainWindow)
        try XCTUnwrap(mouse.globalHandlers.last)(mouse.click())
        XCTAssertEqual(deferred, [url])

        // No successor will take focus after the fade finishes.
        waitWhile { panel.isVisible }
        XCTAssertFalse(panel.isVisible)
        XCTAssertTrue(settings.isVisible)
        XCTAssertFalse(settings.isKeyWindow)
        XCTAssertFalse(settings.isMainWindow)
        XCTAssertTrue(settings.canBecomeKey)
        withExtendedLifetime(controller) {}
    }

    func testTabFocusRevealsOffscreenNormalRowAndArrowNavigationResumesSelection() throws {
        let browsers = (0..<30).map { makeBrowser(name: "Browser \($0)", bundleIdentifier: "test.focus.\($0)") }
        var completions: [OpenDestinationID?] = []
        let presentation = try makePresentation(browsers: browsers) { completions.append($0?.id) }
        defer { withExtendedLifetime(presentation.controller) { presentation.view.onCancel?() } }
        defer { presentation.pasteboard.releaseGlobally() }
        let rows = browserChooserRows(in: presentation.view)
        let last = try XCTUnwrap(rows.last)
        // Copy, then all thirty Normal actions (these browsers have no Private action).
        for _ in 0...(browsers.count + 1) { sendTab(to: presentation.panel) }
        assertFocused(last, in: presentation.panel)
        XCTAssertTrue(last.visibleRect.contains(last.bounds))
        presentation.panel.setContentSize(NSSize(width: presentation.panel.frame.width, height: 400))
        presentation.panel.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(last.visibleRect.contains(last.bounds))

        presentation.panel.sendEvent(chooserKeyEvent(
            keyCode: 126, characters: "\u{F700}", windowNumber: presentation.panel.windowNumber
        ))
        XCTAssertTrue(presentation.panel.firstResponder === presentation.view)
        XCTAssertFalse(last.isAccessibilityFocused())
        let previous = try XCTUnwrap(rows.dropLast().last)
        XCTAssertEqual(previous.accessibilityValue() as? String, "Selected")
        XCTAssertTrue(previous.visibleRect.contains(previous.bounds))
        presentation.panel.sendEvent(chooserKeyEvent(
            keyCode: 36, characters: "\r", windowNumber: presentation.panel.windowNumber
        ))
        XCTAssertEqual(completions, [OpenDestinationID(browserID: browsers[28].id, mode: .normal)])
    }

    private func pressActivationKey(
        _ keyCode: UInt16, characters: String, modifiers: NSEvent.ModifierFlags = [], in panel: NSPanel
    ) throws {
        panel.sendEvent(chooserKeyEvent(
            keyCode: keyCode, characters: characters, modifiers: modifiers, windowNumber: panel.windowNumber
        ))
        panel.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
            with: .keyUp, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: panel.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        )))
    }

    private func sendTab(to panel: NSPanel, backwards: Bool = false) {
        panel.sendEvent(chooserKeyEvent(
            keyCode: 48, characters: backwards ? "\u{19}" : "\t", modifiers: backwards ? .shift : [],
            windowNumber: panel.windowNumber
        ))
    }

    private func assertFocused(_ row: NSControl, in panel: NSPanel, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(panel.firstResponder === row, file: file, line: line)
        XCTAssertTrue(row.isAccessibilityFocused(), file: file, line: line)
        XCTAssertEqual(row.accessibilityValue() as? String, "Selected", file: file, line: line)
        XCTAssertEqual(row.focusRingType, .exterior, file: file, line: line)
        XCTAssertFalse(row.focusRingMaskBounds.isEmpty, file: file, line: line)
    }

    private func makeBrowsers() -> [Browser] {
        [
            makeBrowser(name: "Safari", bundleIdentifier: "com.apple.Safari"),
            makeBrowser(name: "Google Chrome", bundleIdentifier: "com.google.Chrome"),
            makeBrowser(name: "Zen", bundleIdentifier: "app.zen-browser.zen")
        ]
    }

    private func makePresentation(
        browsers: [Browser], onRescan: (() -> Void)? = nil, onCreateRule: ((String, OpenDestination) -> Void)? = nil,
        showPanel: Bool = false,
        completion: @escaping (OpenDestination?) -> Void
    ) throws -> (controller: ChooserWindowController, panel: NSPanel, view: ChooserView, pasteboard: NSPasteboard) {
        _ = NSApplication.shared
        let board = NSPasteboard(name: .init("EligoTests.Focus.\(UUID())"))
        board.setString("keep clipboard", forType: .string)
        var displayedPanel: NSPanel?
        let controller = ChooserWindowController(
            appLanguageStore: makeEnglishAppLanguageStore(), displayPanel: { panel in
                displayedPanel = panel
                if showPanel { panel.orderFront(nil) }
            },
            // Offscreen responders exercise key dispatch without a WindowServer.
            isPanelVisible: { !showPanel || $0.isVisible },
            screenGeometry: { (NSRect(x: 0, y: 0, width: 1280, height: 720), NSPoint(x: 640, y: 360)) },
            mouseEvents: ChooserMouseEventSource().events, pasteboard: board
        )
        controller.present(
            link: IncomingLink(url: URL(string: "https://example.com/focus")!),
            destinations: DestinationCatalog(enabledBrowsers: browsers).destinations,
            recentBrowserID: browsers.first?.id, onRescan: onRescan, onCreateRule: onCreateRule, completion: completion
        )
        let panel = try XCTUnwrap(displayedPanel)
        let view = try XCTUnwrap(browserChooserView(in: panel.contentView))
        panel.contentView?.layoutSubtreeIfNeeded()
        return (controller, panel, view, board)
    }
}
