import AppKit
import Foundation
import XCTest
@testable import Eligo

/// Covers the Automatically Check for Updates toggle
/// in the real settings window — presence, accessibility label, and the wiring
/// of a flip all the way to the checker.
@MainActor
final class UpdateCheckSettingsIntegrationTests: XCTestCase {
    private let startDate = Date(timeIntervalSince1970: 1_800_000_000)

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

    private func a11yPress(_ node: AnyObject) {
        guard let object = node as? NSObject else { return }
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return }
        _ = object.perform(selector)
    }

    private func findToggle(in node: AnyObject, label: String, depth: Int = 0) -> AnyObject? {
        guard depth < 14 else { return nil }
        if a11yLabel(of: node) == label { return node }
        for child in a11yChildren(of: node) {
            if let found = findToggle(in: child, label: label, depth: depth + 1) {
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

    func testAutomaticCheckToggleExistsWithAccessibleNameAndWiresThroughToChecker() async throws {
        let app = NSApplication.shared
        let enhancedUI = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let wasEnhanced = app.accessibilityAttributeValue(enhancedUI) as? Bool ?? false
        app.accessibilitySetValue(true, forAttribute: enhancedUI)
        defer { app.accessibilitySetValue(wasEnhanced, forAttribute: enhancedUI) }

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
            launchAtLoginController: LaunchAtLoginController(),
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
            toggle = self.findToggle(in: contentView, label: "Automatically Check for Updates")
            return toggle != nil
        }
        let found = try XCTUnwrap(toggle, "toggle not found; tree:\n\(self.treeDescription(of: window))")
        XCTAssertEqual(a11yRole(of: found), "AXCheckBox")

        XCTAssertFalse(checker.automaticChecksEnabled)
        XCTAssertFalse(checker.hasUserMadeAutomaticCheckChoice)

        // Press through the accessibility action: the same activation a
        // keyboard or VoiceOver user performs on the focused control.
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
        try await waitForUpdateCheckerTestCondition {
            self.findToggle(in: contentView, label: "自动检查更新") != nil
        }
        language.select(.english)
        try await waitForUpdateCheckerTestCondition {
            self.findToggle(in: contentView, label: "Automatically Check for Updates") != nil
        }
    }

    // Acceptance 12 with both real entries in one fixture: the menu action
    // starts a manual check whose response is held; pressing the actual
    // settings toggle joins the same in-flight check instead of starting a
    // second request.
    func testMenuActionAndSettingsToggleJoinTheSameInFlightCheck() async throws {
        let app = NSApplication.shared
        let enhancedUI = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let wasEnhanced = app.accessibilityAttributeValue(enhancedUI) as? Bool ?? false
        app.accessibilitySetValue(true, forAttribute: enhancedUI)
        defer { app.accessibilitySetValue(wasEnhanced, forAttribute: enhancedUI) }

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
        let menuController = MenuBarController(
            onOpenSettings: {}, onRescanBrowsers: {}, onHelpSetDefaultBrowser: {},
            onOpenAbout: {}, onShowWelcomeGuide: {},
            routingPreferencesStore: routing,
            appLanguageStore: language,
            updateChecker: checker,
            router: URLRouter(), activator: ImmediateTestActivator(),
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
            launchAtLoginController: LaunchAtLoginController(),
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
            toggle = self.findToggle(in: contentView, label: "Automatically Check for Updates")
            return toggle != nil
        }
        let found = try XCTUnwrap(toggle, "toggle not found; tree:\n\(self.treeDescription(of: window))")

        // The real menu action starts the manual check and holds its response.
        let menu = menuController.menu
        let item = try XCTUnwrap(menu.item(withTitle: "Check for Updates…"))
        menu.performActionForItem(at: menu.index(of: item))
        try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 1 }

        // Pressing the real settings toggle joins the in-flight check.
        a11yPress(found)
        try await waitForUpdateCheckerTestCondition { checker.inFlightCheckWaiterCount == 2 }

        fetcher.finishAll(outcome)
        try await waitForUpdateCheckerTestCondition { checker.lastCheckResult == .upToDate }
        XCTAssertEqual(fetcher.requestCount, 1)
    }
}
