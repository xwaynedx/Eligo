import AppKit
import Foundation
import ServiceManagement
import SwiftUI
import XCTest
@testable import Eligo

/// Exercises the real controls with isolated preferences and an injected release fetcher.
@MainActor
final class UpdateCheckSettingsIntegrationTests: XCTestCase {
    private let startDate = Date(timeIntervalSince1970: 1_800_000_000)

    private func enableAccessibility() -> () -> Void {
        let app = NSApplication.shared
        let enhancedUI = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let wasEnhanced = app.accessibilityAttributeValue(enhancedUI) as? Bool ?? false
        app.accessibilitySetValue(true, forAttribute: enhancedUI)
        return { app.accessibilitySetValue(wasEnhanced, forAttribute: enhancedUI) }
    }

    private func a11yChildren(of node: AnyObject) -> [AnyObject] {
        guard let object = node as? NSObject else { return [] }
        let selector = NSSelectorFromString("accessibilityChildren")
        guard object.responds(to: selector), let result = object.perform(selector)?.takeUnretainedValue() else { return [] }
        return (result as? [AnyObject]) ?? []
    }

    private func a11yLabel(of node: AnyObject) -> String? {
        guard let object = node as? NSObject else { return nil }
        let selector = NSSelectorFromString("accessibilityLabel")
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue() as? String
    }

    private func a11yRole(of node: AnyObject) -> String {
        guard let object = node as? NSObject else { return "?" }
        let selector = NSSelectorFromString("accessibilityRole")
        guard object.responds(to: selector), let raw = object.perform(selector)?.takeUnretainedValue() else { return "?" }
        return String(describing: raw)
    }

    private func a11yPress(_ node: AnyObject, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(node.accessibilityPerformPress?() == true, file: file, line: line)
    }

    private func a11yValue(of node: AnyObject) -> Any? {
        let selector = #selector(NSAccessibilityProtocol.accessibilityValue)
        guard let object = node as? NSObject, object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    private func findElement(in node: AnyObject, label: String, depth: Int = 0) -> AnyObject? {
        guard depth < 14 else { return nil }
        if a11yLabel(of: node) == label || a11yValue(of: node) as? String == label { return node }
        for child in a11yChildren(of: node) {
            if let found = findElement(in: child, label: label, depth: depth + 1) {
                return found
            }
        }
        return nil
    }

    private func treeDescription(of node: AnyObject, indent: String = "", depth: Int = 0) -> String {
        guard depth < 14 else { return "" }
        var lines = "\(indent)\(a11yRole(of: node)) label=\(a11yLabel(of: node) ?? "") type=\(type(of: node))\n"
        for child in a11yChildren(of: node) {
            lines += treeDescription(of: child, indent: indent + "  ", depth: depth + 1)
        }
        return lines
    }

    private func element(
        _ label: String, in view: NSView, file: StaticString = #filePath, line: UInt = #line
    ) async throws -> AnyObject {
        var match: AnyObject?
        try await waitForUpdateCheckerTestCondition({
            view.layoutSubtreeIfNeeded()
            match = self.findElement(in: view, label: label)
            return match != nil
        }, file: file, line: line)
        return try XCTUnwrap(match, "Missing \(label): \(treeDescription(of: view))", file: file, line: line)
    }

    private func control(
        _ name: String, in view: NSView, role: String = "AXButton",
        file: StaticString = #filePath, line: UInt = #line
    ) async throws -> AnyObject {
        let node = try await element(name, in: view, file: file, line: line)
        XCTAssertEqual(a11yRole(of: node), role, file: file, line: line)
        XCTAssertEqual(a11yLabel(of: node), name, file: file, line: line)
        return node
    }

    private func showFinalStep(_ guide: WelcomeWindowController, activated: Bool = false) async throws -> NSView {
        guide.show()
        let view = try XCTUnwrap(guide.window?.contentView)
        for heading in ["Welcome to Eligo", "How Eligo Routes Your Links", "Rules and Routing Scope",
                        "Make Eligo the Default Browser"] {
            a11yPress(try await element("Next", in: view))
            _ = try await element(heading, in: view)
        }
        a11yPress(try await element(activated ? "Next" : "Set Up Later", in: view))
        _ = try await element("Start Using Eligo", in: view)
        return view
    }

    func testWelcomeCompletionSavesBeforeNavigationAndOnlyChecksWhenEnabled() async throws {
        let restore = enableAccessibility()
        defer { restore() }
        let cases: [(button: String, previous: Bool?, enabled: Bool)] = [
            ("Start Using Eligo", nil, true), ("Start Using Eligo", nil, false),
            ("Open Settings", nil, true), ("Add Your First Rule", nil, true),
            ("Start Using Eligo", true, false), ("Start Using Eligo", false, true),
            ("Open Settings", true, false), ("Open Settings", false, true),
            ("Add Your First Rule", true, false), ("Add Your First Rule", false, true)
        ]
        for (button, previous, enabled) in cases {
            let (defaults, cleanup) = makeIsolatedUserDefaults()
            defer { cleanup() }
            let destination = try ScopeDestinationFixture(userDefaults: defaults)
            defer { destination.cleanup() }
            let activated = button == "Add Your First Rule"
            let handlers = ControlledDefaultBrowserHandlers()
            if activated { handlers.handlers = ["http": "test.eligo", "https": "test.eligo"] }
            let fetcher = StubUpdateReleaseFetcher(outcomes: [
                updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.3.0"))
            ])
            let checker = UpdateChecker(currentVersion: "0.3.0", userDefaults: defaults, releaseFetcher: fetcher)
            if let previous {
                checker.saveAutomaticCheckChoice(enabled: previous)
                if previous {
                    try await waitForUpdateCheckerTestCondition { checker.lastCheckResult == .upToDate }
                }
            }
            var navigation: [String] = []
            func navigate(_ target: String) {
                XCTAssertTrue(checker.hasUserMadeAutomaticCheckChoice)
                XCTAssertEqual(checker.automaticChecksEnabled, enabled)
                navigation.append(target)
            }
            let guide = WelcomeWindowController(
                appLanguageStore: AppLanguageStore(userDefaults: defaults, systemPreferredLanguages: ["en-US"]),
                browserRepository: destination.repository,
                defaultBrowserController: DefaultBrowserController(manager: handlers, bundleIdentifier: "test.eligo"),
                updateChecker: checker, applicationPresentationController: ApplicationPresentationController(),
                onOpenSettings: { navigate("Open Settings") }, onAddFirstRule: { navigate("Add Your First Rule") }
            )
            defer { guide.window?.close() }
            let view = try await showFinalStep(guide, activated: activated)
            let toggle = try await control("Automatically Check for Updates", in: view, role: "AXCheckBox")
            let initial = previous ?? true
            XCTAssertEqual((a11yValue(of: toggle) as? NSNumber)?.boolValue, initial, button)
            if initial != enabled { a11yPress(toggle) }
            XCTAssertEqual(checker.hasUserMadeAutomaticCheckChoice, previous != nil, button)
            XCTAssertEqual(checker.automaticChecksEnabled, previous ?? false, button)
            a11yPress(try await element(button, in: view))
            try await waitForUpdateCheckerTestCondition { guide.window?.isVisible == false }
            XCTAssertEqual(checker.automaticChecksEnabled, enabled)
            XCTAssertTrue(checker.hasUserMadeAutomaticCheckChoice)
            XCTAssertEqual(navigation, button == "Start Using Eligo" ? [] : [button])
            if enabled {
                try await waitForUpdateCheckerTestCondition { checker.lastCheckResult == .upToDate }
            }
            XCTAssertEqual(fetcher.requestCount, previous == true || enabled ? 1 : 0, button)
        }
    }

    func testWelcomeBackRetainsDraftAndSkipOrCloseDiscardsIt() async throws {
        let restore = enableAccessibility()
        defer { restore() }
        let (defaults, cleanup) = makeIsolatedUserDefaults()
        defer { cleanup() }
        let fetcher = StubUpdateReleaseFetcher(outcomes: [
            updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.3.0"))
        ])
        let checker = UpdateChecker(currentVersion: "0.3.0", userDefaults: defaults, releaseFetcher: fetcher)
        let guide = WelcomeWindowController(
            appLanguageStore: AppLanguageStore(userDefaults: defaults, systemPreferredLanguages: ["en-US"]),
            browserRepository: BrowserRepository(
                scanner: StubBrowserScanner(result: []), preferences: BrowserPreferences(userDefaults: defaults)
            ),
            defaultBrowserController: DefaultBrowserController(
                manager: ControlledDefaultBrowserHandlers(), bundleIdentifier: "test.eligo"
            ),
            updateChecker: checker, applicationPresentationController: ApplicationPresentationController(),
            onOpenSettings: { XCTFail("Unexpected navigation") }, onAddFirstRule: { XCTFail("Unexpected navigation") }
        )
        defer { guide.window?.close() }
        let label = "Automatically Check for Updates"
        for close in [false, true] {
            for finalStep in [false, true] {
                if finalStep {
                    let view = try await showFinalStep(guide)
                    a11yPress(try await element(label, in: view))
                    a11yPress(try await element("Back", in: view))
                    a11yPress(try await element("Set Up Later", in: view))
                    let toggle = try await element(label, in: view)
                    XCTAssertEqual((a11yValue(of: toggle) as? NSNumber)?.boolValue, false)
                    XCTAssertFalse(checker.hasUserMadeAutomaticCheckChoice)
                } else {
                    guide.show()
                }
                let window = try XCTUnwrap(guide.window)
                if close {
                    window.performClose(nil)
                } else {
                    let content = try XCTUnwrap(window.contentView)
                    a11yPress(try await element("Skip", in: content))
                }
                try await waitForUpdateCheckerTestCondition { !window.isVisible }
                XCTAssertFalse(checker.automaticChecksEnabled)
                XCTAssertFalse(checker.hasUserMadeAutomaticCheckChoice)
                XCTAssertNil(defaults.data(forKey: UpdateChecker.storageKey))
            }
        }

        checker.saveAutomaticCheckChoice(enabled: true)
        try await waitForUpdateCheckerTestCondition { checker.lastCheckResult == .upToDate }
        let previous = try await showFinalStep(guide)
        a11yPress(try await element(label, in: previous))
        a11yPress(try await element("Skip", in: previous))
        try await waitForUpdateCheckerTestCondition { guide.window?.isVisible == false }
        XCTAssertTrue(checker.automaticChecksEnabled)

        checker.saveAutomaticCheckChoice(enabled: false)
        let reopened = try await showFinalStep(guide)
        let off = try await element(label, in: reopened)
        XCTAssertEqual((a11yValue(of: off) as? NSNumber)?.boolValue, false)
        a11yPress(off)
        a11yPress(try await element("Start Using Eligo", in: reopened))
        try await waitForUpdateCheckerTestCondition { checker.automaticChecksEnabled }
        _ = try await performUpdateCheckerCheck(on: checker, trigger: .automatic)
        XCTAssertEqual(fetcher.requestCount, 1)
    }

    func testAutomaticCheckToggleExistsWithAccessibleNameAndWiresThroughToChecker() async throws {
        let restore = enableAccessibility()
        defer { restore() }

        let (defaults, cleanup) = makeIsolatedUserDefaults()
        defer { cleanup() }
        let clock = UpdateCheckerTestClock(startDate)
        let outcome = updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.2.0"))
        let fetcher = StubUpdateReleaseFetcher(outcomes: [outcome])
        let checker = UpdateChecker(
            currentVersion: "0.2.0",
            now: { clock.now() },
            userDefaults: defaults,
            releaseFetcher: fetcher
        )
        let repository = BrowserRepository(
            scanner: StubBrowserScanner(result: []),
            preferences: BrowserPreferences(userDefaults: defaults)
        )
        let language = AppLanguageStore(userDefaults: defaults, systemPreferredLanguages: ["en-US"])
        let controller = SettingsWindowController(
            browserRepository: repository,
            routingPreferencesStore: RoutingPreferencesStore(userDefaults: defaults),
            appLanguageStore: language,
            launchAtLoginController: LaunchAtLoginController(service: StubLaunchItemService(status: .notRegistered)),
            defaultBrowserController: DefaultBrowserController(manager: ControlledDefaultBrowserHandlers(), bundleIdentifier: "test.eligo"),
            applicationPresentationController: ApplicationPresentationController(),
            updateChecker: checker
        )
        controller.show()
        defer { controller.window?.close() }

        guard let window = controller.window, let contentView = window.contentView else {
            XCTFail("settings window missing")
            return
        }
        window.orderFrontRegardless()

        var toggle: AnyObject?
        try await waitForUpdateCheckerTestCondition {
            toggle = self.findElement(in: contentView, label: "Automatically Check for Updates")
            return toggle != nil
        }
        let found = try XCTUnwrap(toggle, "toggle not found; tree:\n\(self.treeDescription(of: window))")
        XCTAssertEqual(a11yRole(of: found), "AXCheckBox")

        XCTAssertFalse(checker.automaticChecksEnabled)
        XCTAssertFalse(checker.hasUserMadeAutomaticCheckChoice)

        // Exercise the accessibility action independently of keyboard focus traversal.
        a11yPress(found)
        try await waitForUpdateCheckerTestCondition { checker.automaticChecksEnabled }
        XCTAssertTrue(checker.hasUserMadeAutomaticCheckChoice)
        try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 1 }

        a11yPress(found)
        try await waitForUpdateCheckerTestCondition { !checker.automaticChecksEnabled }
        XCTAssertTrue(checker.hasUserMadeAutomaticCheckChoice)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(fetcher.requestCount, 1)

        // The real settings control re-renders when the language changes.
        language.select(.simplifiedChinese)
        _ = try await control("自动检查更新", in: contentView, role: "AXCheckBox")
        let chineseExplanation = "启用此项时、Eligo 被激活或收到网页链接时，Eligo 会直接向 GitHub 检查更新，每天最多一次。请求不含链接、设备信息或使用数据。Eligo 不下载也不安装更新。"
        let englishExplanation = "Eligo checks GitHub directly for updates at most once a day when you enable this setting, when Eligo becomes active, or when it receives a web link. Requests include no links, device details, or usage data. Eligo never downloads or installs updates."
        _ = try await element(chineseExplanation, in: contentView)
        language.select(.english)
        _ = try await control("Automatically Check for Updates", in: contentView, role: "AXCheckBox")
        _ = try await element(englishExplanation, in: contentView)
        window.close()

        // This user's only choices so far were made in the real General settings window.
        let guide = WelcomeWindowController(
            appLanguageStore: language, browserRepository: repository,
            defaultBrowserController: DefaultBrowserController(
                manager: ControlledDefaultBrowserHandlers(), bundleIdentifier: "test.eligo"
            ),
            updateChecker: checker, applicationPresentationController: ApplicationPresentationController(),
            onOpenSettings: { XCTFail("Unexpected navigation") }, onAddFirstRule: { XCTFail("Unexpected navigation") }
        )
        defer { guide.window?.close() }
        let finalStep = try await showFinalStep(guide)
        let guideToggle = try await control("Automatically Check for Updates", in: finalStep, role: "AXCheckBox")
        XCTAssertEqual((a11yValue(of: guideToggle) as? NSNumber)?.boolValue, false)
        _ = try await element(englishExplanation, in: finalStep)
        language.select(.simplifiedChinese)
        let translated = try await control("自动检查更新", in: finalStep, role: "AXCheckBox")
        XCTAssertEqual((a11yValue(of: translated) as? NSNumber)?.boolValue, false)
        _ = try await element(chineseExplanation, in: finalStep)
        XCTAssertEqual(fetcher.requestCount, 1)
    }

    func testMenuActionAndSettingsToggleJoinTheSameInFlightCheck() async throws {
        let restore = enableAccessibility()
        defer { restore() }

        let (defaults, cleanup) = makeIsolatedUserDefaults()
        defer { cleanup() }
        let clock = UpdateCheckerTestClock(startDate)
        let fetcher = ControlledUpdateReleaseFetcher()
        let outcome = updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.2.0"))
        // Release the held response even if a wait fails, so neither the menu
        // action task nor the toggle's check task can leak into later tests.
        defer { fetcher.finishAll(outcome) }
        let checker = UpdateChecker(
            currentVersion: "0.2.0",
            now: { clock.now() },
            userDefaults: defaults,
            releaseFetcher: fetcher
        )
        let language = AppLanguageStore(userDefaults: defaults, systemPreferredLanguages: ["en-US"])
        let routing = RoutingPreferencesStore(userDefaults: defaults)
        let presentation = ApplicationPresentationController()
        let about = AboutWindowController(
            appLanguageStore: language, updateChecker: checker, applicationPresentationController: presentation
        )
        about.show()
        defer { about.window?.close() }
        let aboutView = try XCTUnwrap(about.window?.contentView)
        let menuController = MenuBarController(
            onOpenSettings: {}, onRescanBrowsers: {}, onHelpSetDefaultBrowser: {},
            onOpenAbout: {}, onShowWelcomeGuide: {},
            routingPreferencesStore: routing,
            appLanguageStore: language,
            updateChecker: checker,
            router: URLRouter(), activator: ImmediateTestActivator(),
            // Keep the menu from consuming a reminder the window failed to acknowledge.
            visibleAnchor: { _ in nil },
            urlOpener: { _ in },
            onQuit: {}
        )
        let controller = SettingsWindowController(
            browserRepository: BrowserRepository(
                scanner: StubBrowserScanner(result: []),
                preferences: BrowserPreferences(userDefaults: defaults)
            ),
            routingPreferencesStore: routing,
            appLanguageStore: language,
            launchAtLoginController: LaunchAtLoginController(service: StubLaunchItemService(status: .notRegistered)),
            defaultBrowserController: DefaultBrowserController(manager: ControlledDefaultBrowserHandlers(), bundleIdentifier: "test.eligo"),
            applicationPresentationController: presentation,
            updateChecker: checker
        )
        controller.show()
        defer { controller.window?.close() }

        guard let window = controller.window, let contentView = window.contentView else {
            XCTFail("settings window missing")
            return
        }
        window.orderFrontRegardless()

        var toggle: AnyObject?
        try await waitForUpdateCheckerTestCondition {
            toggle = self.findElement(in: contentView, label: "Automatically Check for Updates")
            return toggle != nil
        }
        let found = try XCTUnwrap(toggle, "toggle not found; tree:\n\(self.treeDescription(of: window))")

        func updateFrames(_ title: String) async throws -> [NSRect] {
            var frames: [NSRect] = []
            for view in [aboutView, contentView] {
                let button = try await control(title, in: view)
                let frame = try XCTUnwrap(button.accessibilityFrame?())
                XCTAssertFalse(frame.isEmpty)
                frames.append(frame)
            }
            for label in ["Privacy", "Support", "Copy Support Info"] {
                let item = try await element(language.text(label), in: aboutView)
                frames.append(try XCTUnwrap(item.accessibilityFrame?()))
            }
            return frames
        }
        let initialFrames = try await updateFrames("Check for Updates")

        // The real menu action starts the manual check and holds its response.
        let menu = menuController.menu
        let item = try XCTUnwrap(menu.item(withTitle: "Check for Updates…"))
        menu.performActionForItem(at: menu.index(of: item))
        try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 1 }
        XCTAssertFalse(item.isEnabled)
        for view in [aboutView, contentView] {
            let button = try await control("Checking for Updates…", in: view)
            XCTAssertEqual(button.isAccessibilityEnabled?(), false)
        }
        let busyFrames = try await updateFrames("Checking for Updates…")
        XCTAssertEqual(busyFrames, initialFrames)

        // Pressing the real settings toggle joins the in-flight check.
        a11yPress(found)
        try await waitForUpdateCheckerTestCondition { checker.inFlightCheckWaiterCount == 2 }

        fetcher.finishAll(outcome)
        try await waitForUpdateCheckerTestCondition { checker.lastCheckResult == .upToDate }
        XCTAssertEqual(fetcher.requestCount, 1)
        for view in [aboutView, contentView] {
            _ = try await element("Eligo is up to date", in: view)
        }
        let resultFrames = try await updateFrames("Check for Updates")
        XCTAssertEqual(resultFrames, initialFrames)

        // Send all three manual actions in the same main-actor turn, before
        // SwiftUI has a chance to disable the other two buttons.
        let settingsButton = try await control("Check for Updates", in: contentView)
        let aboutButton = try await control("Check for Updates", in: aboutView)
        XCTAssertEqual(settingsButton.isAccessibilityEnabled?(), true)
        XCTAssertEqual(aboutButton.isAccessibilityEnabled?(), true)
        XCTAssertTrue(item.isEnabled)
        a11yPress(settingsButton)
        a11yPress(aboutButton)
        menu.performActionForItem(at: menu.index(of: item))
        try await waitForUpdateCheckerTestCondition {
            checker.inFlightCheckWaiterCount == 3 && fetcher.requestCount == 2
        }
        let repeatedFrames = try await updateFrames("Checking for Updates…")
        XCTAssertEqual(repeatedFrames, initialFrames)
        for view in [aboutView, contentView] {
            _ = try await element("Eligo is up to date", in: view)
        }
        fetcher.finishAll(updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.5.0")))
        try await waitForUpdateCheckerTestCondition { checker.lastCheckResult == .updateAvailable }
        XCTAssertEqual(fetcher.requestCount, 2)
        XCTAssertNotNil(menu.item(withTitle: "Update Available: 0.5.0…"))
        let versionLabel = language.format("Version %@ (Build %@)", AppMetadata.version, AppMetadata.build)
        func linkFrames(in view: NSView, beside label: String) async throws -> [NSRect] {
            let link = try await control("Update available: 0.5.0", in: view, role: "AXLink")
            let reference = try await element(label, in: view)
            let linkFrame = try XCTUnwrap(link.accessibilityFrame?())
            let referenceFrame = try XCTUnwrap(reference.accessibilityFrame?())
            XCTAssertGreaterThan(linkFrame.minX, referenceFrame.maxX)
            XCTAssertEqual(linkFrame.midY, referenceFrame.midY, accuracy: 2)
            return [referenceFrame, linkFrame]
        }
        let aboutLink = try await linkFrames(in: aboutView, beside: versionLabel)
        let settingsLink = try await linkFrames(in: contentView, beside: "Check for Updates")
        let knownFrames = try await updateFrames("Check for Updates")
        XCTAssertEqual(knownFrames, initialFrames)
        a11yPress(try await control("Check for Updates", in: aboutView))
        try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 3 }
        let recheckingFrames = try await updateFrames("Checking for Updates…")
        XCTAssertEqual(recheckingFrames, knownFrames)
        let busyAboutLink = try await linkFrames(in: aboutView, beside: versionLabel)
        let busySettingsLink = try await linkFrames(in: contentView, beside: "Checking for Updates…")
        XCTAssertEqual(busyAboutLink, aboutLink)
        XCTAssertEqual(busySettingsLink, settingsLink)
        fetcher.finishAll(updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.5.0")))
        try await waitForUpdateCheckerTestCondition { checker.lastCheckResult == .updateAvailable }
        let checkedFrames = try await updateFrames("Check for Updates")
        XCTAssertEqual(checkedFrames, knownFrames)
        let checkedAboutLink = try await linkFrames(in: aboutView, beside: versionLabel)
        let checkedSettingsLink = try await linkFrames(in: contentView, beside: "Check for Updates")
        XCTAssertEqual(checkedAboutLink, aboutLink)
        XCTAssertEqual(checkedSettingsLink, settingsLink)

        let restored = UpdateChecker(currentVersion: "0.2.0", userDefaults: defaults, releaseFetcher: fetcher)
        XCTAssertEqual(restored.lastCheckResult, .idle)
        let reopened = AboutWindowController(
            appLanguageStore: language, updateChecker: restored, applicationPresentationController: presentation
        )
        reopened.show()
        _ = try await linkFrames(in: XCTUnwrap(reopened.window?.contentView), beside: versionLabel)
        reopened.window?.close()

        clock.advance(by: UpdateChecker.automaticCheckInterval + 1)
        let background = Task { await checker.performCheck(trigger: .automatic) }
        try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 4 }
        fetcher.finishAll(.transportFailure(.networkUnavailable))
        let backgroundResult = try await awaitUpdateCheckerTaskResult(background)
        XCTAssertEqual(backgroundResult, .failure(.networkUnavailable))
        let backgroundFrames = try await updateFrames("Check for Updates")
        XCTAssertEqual(backgroundFrames, knownFrames)
        let retainedAbout = try await linkFrames(in: aboutView, beside: versionLabel)
        let retainedSettings = try await linkFrames(in: contentView, beside: "Check for Updates")
        XCTAssertEqual(retainedAbout, aboutLink)
        XCTAssertEqual(retainedSettings, settingsLink)

        language.select(.simplifiedChinese)
        let beforeFailure = try await updateFrames("检查更新")
        a11yPress(try await control("检查更新", in: aboutView))
        try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 5 }
        let whileChecking = try await updateFrames("正在检查更新…")
        XCTAssertEqual(whileChecking, beforeFailure)
        fetcher.finishAll(.transportFailure(.networkUnavailable))
        _ = try await element("检查失败（网络不可用）", in: aboutView)
        _ = try await element("检查更新失败：网络不可用", in: contentView)
        let afterFailure = try await updateFrames("检查更新")
        XCTAssertEqual(afterFailure, beforeFailure)
        for view in [aboutView, contentView] {
            XCTAssertNil(findElement(in: view, label: "发现新版本 0.5.0"))
        }
        XCTAssertNotNil(menu.item(withTitle: "发现新版本（0.5.0）…"))

        // Each window independently acknowledges the version it shows. An
        // automatic request a day later still refreshes the menu silently.
        for (index, view) in [aboutView, contentView].enumerated() {
            let host = try XCTUnwrap(view.window)
            host.orderFrontRegardless()
            try await waitForUpdateCheckerTestCondition { LinkPanel.isOnScreen(host) }
            let version = "0.\(6 + index).0"
            let release = updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v" + version))
            a11yPress(try await control("检查更新", in: view))
            try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 6 + index * 2 }
            fetcher.finishAll(release)
            _ = try await element("发现新版本 " + version, in: view)
            clock.advance(by: UpdateChecker.automaticCheckInterval + 1)
            let automatic = Task { await checker.performCheck(trigger: .automatic) }
            try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 7 + index * 2 }
            fetcher.finishAll(release)
            let result = try await awaitUpdateCheckerTaskResult(automatic)
            XCTAssertEqual(result, .updateAvailable)
            XCTAssertNil(checker.pendingAutomaticReminder)
            XCTAssertNotNil(menu.item(withTitle: "发现新版本（\(version)）…"))
        }
    }

    func testClosingAboutBeforeSharedCheckReturnsPreservesAutomaticReminder() async throws {
        let restore = enableAccessibility()
        defer { restore() }
        let (defaults, cleanup) = makeIsolatedUserDefaults()
        defer { cleanup() }
        let fetcher = ControlledUpdateReleaseFetcher()
        let release = updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.5.0"))
        defer { fetcher.finishAll(release) }
        let checker = UpdateChecker(currentVersion: "0.2.0", userDefaults: defaults, releaseFetcher: fetcher)
        checker.setAutomaticChecksEnabled(true)
        let about = AboutWindowController(
            appLanguageStore: AppLanguageStore(userDefaults: defaults, systemPreferredLanguages: ["en-US"]),
            updateChecker: checker, applicationPresentationController: ApplicationPresentationController()
        )
        about.show()
        let window = try XCTUnwrap(about.window)
        defer { window.close() }
        let view = try XCTUnwrap(window.contentView)
        try await waitForUpdateCheckerTestCondition { LinkPanel.isOnScreen(window) }
        a11yPress(try await control("Check for Updates", in: view))
        try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 1 }
        let automatic = Task { await checker.performCheck(trigger: .automatic) }
        try await waitForUpdateCheckerTestCondition { checker.inFlightCheckWaiterCount == 2 }

        window.close()
        try await waitForUpdateCheckerTestCondition { !window.isVisible }
        fetcher.finishAll(release)
        let result = try await awaitUpdateCheckerTaskResult(automatic)
        XCTAssertEqual(result, .updateAvailable)
        try await waitForUpdateCheckerTestCondition { checker.pendingAutomaticReminder?.tag == "v0.5.0" }
        XCTAssertEqual(fetcher.requestCount, 1)
    }

    func testVersionLinkOpensPersistedReleaseThroughSystemLinkAction() async throws {
        let restore = enableAccessibility()
        defer { restore() }
        let (defaults, cleanup) = makeIsolatedUserDefaults()
        defer { cleanup() }
        let checker = UpdateChecker(
            currentVersion: "0.3.0", userDefaults: defaults,
            releaseFetcher: StubUpdateReleaseFetcher(outcomes: [
                updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.5.0"))
            ])
        )
        _ = try await performUpdateCheckerCheck(on: checker, trigger: .manual)
        let restored = makeTestUpdateChecker(userDefaults: defaults)
        XCTAssertEqual(restored.lastCheckResult, .idle)
        let language = AppLanguageStore(userDefaults: defaults, systemPreferredLanguages: ["en-US"])
        var opened: [URL] = []
        let controls = UpdateCheckStatus(appLanguageStore: language, updateChecker: restored)
            .environment(\.openURL, OpenURLAction { url in
                opened.append(url)
                return .handled
            })
        let window = NSWindow(contentViewController: NSHostingController(rootView: controls))
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        let link = try await control("Update available: 0.5.0", in: content, role: "AXLink")
        a11yPress(link)

        let menu = MenuBarController(
            onOpenSettings: {}, onRescanBrowsers: {}, onHelpSetDefaultBrowser: {},
            onOpenAbout: {}, onShowWelcomeGuide: {},
            routingPreferencesStore: RoutingPreferencesStore(userDefaults: defaults), appLanguageStore: language,
            updateChecker: restored, router: URLRouter(), activator: ImmediateTestActivator(),
            urlOpener: { opened.append($0) }, onQuit: {}
        )
        let available = try XCTUnwrap(menu.menu.item(withTitle: "Update Available: 0.5.0…"))
        menu.menu.performActionForItem(at: menu.menu.index(of: available))
        let page = URL(string: "https://github.com/xwaynedx/Eligo/releases/tag/v0.5.0")!
        XCTAssertEqual(opened, [page, page])

        let url = try XCTUnwrap(opened.first)
        let policy = RoutingPolicy()
        let destination = OpenDestinationID(browserID: "test.browser", mode: .normal)
        let github = try DomainMatcher(host: "github.com", includesSubdomains: false)
        let rule = DomainRule(matcher: github, destinationID: destination)
        let settings = try RoutingSettings(scope: .allDomains, rules: [rule], alwaysShowChooser: false)
        XCTAssertEqual(policy.plan(for: url, settings: .default), .choose(reason: .noMatchingRule))
        XCTAssertEqual(policy.plan(for: url, settings: settings), .open(destinationID: destination, reason: .domainRule))
        let outside = try settings.replacing(scope: .allExceptThese(matchers: [github], bypassDestinationID: destination))
        XCTAssertEqual(policy.plan(for: url, settings: outside), .open(destinationID: destination, reason: .bypassed))
        XCTAssertEqual(policy.plan(for: url, settings: try outside.replacing(alwaysShowChooser: true)),
                       .choose(reason: .alwaysShowChooser(base: .bypassed)))
    }
}
