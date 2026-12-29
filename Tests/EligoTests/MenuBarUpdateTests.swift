import AppKit
import Foundation
import XCTest
@testable import Eligo

/// Covers the update entries in the status item menu, the
/// transient result panel, and language switching.
@MainActor
final class MenuBarUpdateTests: XCTestCase {
    private let startDate = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeController(
        checker: UpdateChecker,
        language: AppLanguageStore? = nil,
        urlOpener: ((URL) -> Void)? = nil
    ) -> MenuBarController {
        MenuBarController(
            onOpenSettings: {}, onRescanBrowsers: {}, onHelpSetDefaultBrowser: {},
            onOpenAbout: {}, onShowWelcomeGuide: {},
            routingPreferencesStore: makeIsolatedRoutingPreferencesStore(),
            appLanguageStore: language ?? makeEnglishAppLanguageStore(),
            updateChecker: checker,
            router: URLRouter(), activator: ImmediateTestActivator(),
            urlOpener: urlOpener ?? { _ in },
            onQuit: {}
        )
    }

    private func makeChecker(
        outcomes: [UpdateReleaseFetchOutcome]
    ) -> (checker: UpdateChecker, fetcher: StubUpdateReleaseFetcher, cleanup: () -> Void) {
        let (isolatedDefaults, cleanup) = makeIsolatedUserDefaults()
        let clock = UpdateCheckerTestClock(startDate)
        let fetcher = StubUpdateReleaseFetcher(outcomes: outcomes)
        let checker = UpdateChecker(
            currentVersion: "0.2.0",
            now: { clock.now() },
            userDefaults: isolatedDefaults,
            releaseFetcher: fetcher
        )
        return (checker, fetcher, cleanup)
    }

    private func updateAvailableOutcome(tag: String = "v0.5.0") throws -> UpdateReleaseFetchOutcome {
        updateOutcome(statusCode: 200, body: try validReleaseBody(tag: tag))
    }

    private func upToDateOutcome() throws -> UpdateReleaseFetchOutcome {
        updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.2.0"))
    }

    private func clickItem(_ menu: NSMenu, _ item: NSMenuItem) {
        menu.performActionForItem(at: menu.index(of: item))
    }

    private func feedbackText(_ controller: MenuBarController) -> String? {
        let view = controller.confirmationPanel?.contentView
        return view?.subviews.compactMap { $0 as? NSTextField }.first?.stringValue
    }

    func testCheckForUpdatesItemIsAlwaysPresentAndEnabledWhenIdle() throws {
        let (checker, _, cleanup) = makeChecker(outcomes: [])
        defer { cleanup() }
        let controller = makeController(checker: checker)
        let item = try XCTUnwrap(controller.menu.item(withTitle: "Check for Updates…"))
        XCTAssertTrue(item.isEnabled)
        XCTAssertNil(controller.menu.item(withTitle: "Update Available: 0.5.0…"))
    }

    func testItemIsDisabledAndRenamedWhileCheckingThenRestoredWithResultPanel() async throws {
        let (defaults, cleanup) = makeIsolatedUserDefaults()
        defer { cleanup() }
        let clock = UpdateCheckerTestClock(startDate)
        let fetcher = ControlledUpdateReleaseFetcher()
        let checker = UpdateChecker(
            currentVersion: "0.2.0",
            now: { clock.now() },
            userDefaults: defaults,
            releaseFetcher: fetcher
        )
        // Release the held response even if a wait fails, so the menu action
        // task cannot leak into later tests.
        let outcome = try upToDateOutcome()
        defer { fetcher.finishAll(outcome) }
        let controller = makeController(checker: checker)
        let menu = controller.menu
        let item = try XCTUnwrap(menu.item(withTitle: "Check for Updates…"))

        clickItem(menu, item)
        try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 1 }
        try await waitForUpdateCheckerTestCondition { !item.isEnabled }
        XCTAssertEqual(item.title, "Checking for Updates…")

        fetcher.finishAll(outcome)
        try await waitForUpdateCheckerTestCondition { controller.confirmationPanel != nil }
        XCTAssertEqual(feedbackText(controller), "Eligo is up to date")
        let feedback = try XCTUnwrap(controller.confirmationPanel)
        XCTAssertFalse(feedback.canBecomeKey)
        XCTAssertFalse(feedback.canBecomeMain)
        XCTAssertTrue(feedback.ignoresMouseEvents)
        try await waitForUpdateCheckerTestCondition { item.isEnabled }
        XCTAssertEqual(item.title, "Check for Updates…")
    }

    func testRealMenuValidationKeepsCheckingItemDisabledWhileCheckIsInFlight() async throws {
        let (defaults, cleanup) = makeIsolatedUserDefaults()
        defer { cleanup() }
        let clock = UpdateCheckerTestClock(startDate)
        let fetcher = ControlledUpdateReleaseFetcher()
        let checker = UpdateChecker(
            currentVersion: "0.2.0",
            now: { clock.now() },
            userDefaults: defaults,
            releaseFetcher: fetcher
        )
        // Release the held response even if a wait fails, so the menu action
        // task cannot leak into later tests.
        let outcome = try upToDateOutcome()
        defer { fetcher.finishAll(outcome) }
        let controller = makeController(checker: checker)
        let menu = controller.menu
        let item = try XCTUnwrap(menu.item(withTitle: "Check for Updates…"))

        clickItem(menu, item)
        try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 1 }
        try await waitForUpdateCheckerTestCondition { !item.isEnabled }

        menu.update()

        XCTAssertFalse(item.isEnabled)
        XCTAssertEqual(item.title, "Checking for Updates…")
        fetcher.finishAll(outcome)
        try await waitForUpdateCheckerTestCondition { item.isEnabled }
    }

    func testUpdateAvailableItemAppearsDisappearsAndOpensReleasePage() async throws {
        let (checker, _, cleanup) = makeChecker(outcomes: [try updateAvailableOutcome(), try upToDateOutcome()])
        defer { cleanup() }
        var openedURLs: [URL] = []
        let controller = makeController(checker: checker, urlOpener: { openedURLs.append($0) })
        let menu = controller.menu
        let checkItem = try XCTUnwrap(menu.item(withTitle: "Check for Updates…"))
        XCTAssertNil(menu.item(withTitle: "Update Available: 0.5.0…"))

        clickItem(menu, checkItem)
        try await waitForUpdateCheckerTestCondition { menu.item(withTitle: "Update Available: 0.5.0…") != nil }
        // The menu item updates inside the check, before the result panel is
        // posted; wait for the panel text itself rather than reading once.
        try await waitForUpdateCheckerTestCondition { self.feedbackText(controller) == "Update available: 0.5.0" }

        let updateItem = try XCTUnwrap(menu.item(withTitle: "Update Available: 0.5.0…"))
        clickItem(menu, updateItem)
        XCTAssertEqual(openedURLs, [URL(string: "https://github.com/xwaynedx/Eligo/releases/tag/v0.5.0")!])

        // A later up-to-date answer clears the known update and the item.
        clickItem(menu, checkItem)
        try await waitForUpdateCheckerTestCondition { checker.knownUpdate == nil }
        XCTAssertNil(menu.item(withTitle: "Update Available: 0.5.0…"))
        try await waitForUpdateCheckerTestCondition { self.feedbackText(controller) == "Eligo is up to date" }
    }

    func testFailedManualCheckKeepsKnownUpdateItemAndShowsFailurePanel() async throws {
        let (checker, _, cleanup) = makeChecker(outcomes: [
            try updateAvailableOutcome(),
            .transportFailure(.networkUnavailable)
        ])
        defer { cleanup() }
        let controller = makeController(checker: checker)
        let menu = controller.menu
        let checkItem = try XCTUnwrap(menu.item(withTitle: "Check for Updates…"))

        clickItem(menu, checkItem)
        try await waitForUpdateCheckerTestCondition { menu.item(withTitle: "Update Available: 0.5.0…") != nil }

        clickItem(menu, checkItem)
        try await waitForUpdateCheckerTestCondition { checker.lastCheckResult == .failure(.networkUnavailable) }
        XCTAssertNotNil(menu.item(withTitle: "Update Available: 0.5.0…"))
        try await waitForUpdateCheckerTestCondition { self.feedbackText(controller) == "Could not check for updates: network unavailable" }
    }

    func testUpdateAvailableItemIsPresentAtLaunchWhenPersisted() async throws {
        let (defaults, cleanup) = makeIsolatedUserDefaults()
        defer { cleanup() }
        let clock = UpdateCheckerTestClock(startDate)
        let fetcher = StubUpdateReleaseFetcher(outcomes: [try updateAvailableOutcome()])
        let first = UpdateChecker(
            currentVersion: "0.2.0",
            now: { clock.now() },
            userDefaults: defaults,
            releaseFetcher: fetcher
        )
        _ = try await performUpdateCheckerCheck(on: first, trigger: .manual)
        XCTAssertNotNil(first.knownUpdate)

        // Recreate the checker as after a restart; the menu must already list
        // the known update before any new check.
        let restored = UpdateChecker(
            currentVersion: "0.2.0",
            now: { clock.now() },
            userDefaults: defaults,
            releaseFetcher: StubUpdateReleaseFetcher()
        )
        let controller = makeController(checker: restored)
        XCTAssertNotNil(controller.menu.item(withTitle: "Update Available: 0.5.0…"))
    }

    func testAutomaticCheckShowsNoPanel() async throws {
        let (checker, _, cleanup) = makeChecker(outcomes: [try updateAvailableOutcome()])
        defer { cleanup() }
        let controller = makeController(checker: checker)
        checker.setAutomaticChecksEnabled(true)
        _ = try await performUpdateCheckerCheck(on: checker, trigger: .automatic)
        XCTAssertEqual(checker.lastCheckResult, .updateAvailable)
        try await waitForUpdateCheckerTestCondition {
            controller.menu.item(withTitle: "Update Available: 0.5.0…") != nil
        }
        XCTAssertNil(controller.confirmationPanel)
    }

    func testResultMessagesCoverEveryOutcomeInBothLanguages() async throws {
        let (checker, _, cleanup) = makeChecker(outcomes: [try updateAvailableOutcome()])
        defer { cleanup() }
        let (languageDefaults, languageCleanup) = makeIsolatedUserDefaults()
        defer { languageCleanup() }
        let language = AppLanguageStore(userDefaults: languageDefaults, systemPreferredLanguages: ["en-US"])
        _ = try await performUpdateCheckerCheck(on: checker, trigger: .manual)
        XCTAssertNotNil(checker.knownUpdate)

        XCTAssertNil(language.updateCheckResultMessage(for: .idle, knownUpdate: checker.knownUpdate))
        XCTAssertNil(language.updateCheckResultMessage(for: .checking, knownUpdate: checker.knownUpdate))

        let calendar = Calendar.current
        let now = try XCTUnwrap(calendar.date(
            from: DateComponents(year: 2027, month: 3, day: 10, hour: 12, minute: 0)
        ))
        let retryAt = try XCTUnwrap(calendar.date(
            from: DateComponents(year: 2027, month: 3, day: 10, hour: 15, minute: 5)
        ))
        let cases: [(UpdateCheckResult, String, String)] = [
            (.upToDate, "Eligo is up to date", "已是最新版本"),
            (.updateAvailable, "Update available: 0.5.0", "发现新版本 0.5.0"),
            (.releaseUnavailable, "No release information available", "暂无可用发布信息"),
            (.rateLimited(retryAt: retryAt), "Too many requests. Try again later.", "请求过于频繁，请稍后重试。"),
            (.failure(.networkUnavailable), "Could not check for updates: network unavailable", "检查更新失败：网络不可用"),
            (.failure(.timeout), "Could not check for updates: request timed out", "检查更新失败：请求超时"),
            (.failure(.cancelled), "Could not check for updates: cancelled", "检查更新失败：已取消"),
            (.failure(.invalidResponse), "Could not check for updates: invalid response", "检查更新失败：响应无效"),
            (.failure(.serverError(statusCode: 503)), "Could not check for updates: server error (503)", "检查更新失败：服务器错误（503）"),
            (.failure(.unexpectedHTTPStatus(statusCode: 302)), "Could not check for updates: unexpected HTTP status (302)", "检查更新失败：意外的 HTTP 状态（302）"),
            (.failure(.invalidCurrentVersion), "Could not check for updates: invalid current version", "检查更新失败：当前版本号无效")
        ]
        for (result, english, chinese) in cases {
            language.select(.english)
            XCTAssertEqual(language.updateCheckResultMessage(for: result, knownUpdate: checker.knownUpdate, now: now), english, "English text for \(result)")
            language.select(.simplifiedChinese)
            XCTAssertEqual(language.updateCheckResultMessage(for: result, knownUpdate: checker.knownUpdate, now: now), chinese, "Chinese text for \(result)")
        }
    }

    // The rate-limit copy deliberately carries no clock time or date: retrying
    // early is free (no request is sent while limited), so the only distinction
    // that matters is whether the local wait is over. This keeps the message in
    // the same real-elapsed-time domain as the limiter — there is no calendar
    // arithmetic left that DST transitions could break.
    func testRateLimitMessageDistinguishesPastNowAndFutureRetryTimes() throws {
        let (checker, _, cleanup) = makeChecker(outcomes: [])
        defer { cleanup() }
        let (languageDefaults, languageCleanup) = makeIsolatedUserDefaults()
        defer { languageCleanup() }
        let language = AppLanguageStore(userDefaults: languageDefaults, systemPreferredLanguages: ["en-US"])
        let calendar = Calendar.current
        let now = try XCTUnwrap(calendar.date(
            from: DateComponents(year: 2027, month: 3, day: 10, hour: 12, minute: 0)
        ))
        let sameDayRetryAt = try XCTUnwrap(calendar.date(
            from: DateComponents(year: 2027, month: 3, day: 10, hour: 15, minute: 5)
        ))

        for (retryAt, english, chinese) in [
            (now.addingTimeInterval(-1), "Too many requests. Try again now.", "请求过于频繁，现在可以重试。"),
            (now, "Too many requests. Try again now.", "请求过于频繁，现在可以重试。"),
            (sameDayRetryAt, "Too many requests. Try again later.", "请求过于频繁，请稍后重试。"),
            // 24 real hours out — the span that crosses calendar-day and DST
            // boundaries — still renders the same simple copy.
            (now.addingTimeInterval(24 * 60 * 60), "Too many requests. Try again later.", "请求过于频繁，请稍后重试。")
        ] {
            language.select(.english)
            XCTAssertEqual(language.updateCheckResultMessage(for: .rateLimited(retryAt: retryAt), knownUpdate: checker.knownUpdate, now: now), english)
            language.select(.simplifiedChinese)
            XCTAssertEqual(language.updateCheckResultMessage(for: .rateLimited(retryAt: retryAt), knownUpdate: checker.knownUpdate, now: now), chinese)
        }
    }

    func testMenuTitlesSwitchLanguage() async throws {
        let (checker, _, cleanup) = makeChecker(outcomes: [try updateAvailableOutcome()])
        defer { cleanup() }
        let (defaults, languageCleanup) = makeIsolatedUserDefaults()
        defer { languageCleanup() }
        let language = AppLanguageStore(userDefaults: defaults, systemPreferredLanguages: ["en-US"])
        let controller = makeController(checker: checker, language: language)

        _ = try await performUpdateCheckerCheck(on: checker, trigger: .manual)
        let menu = controller.menu
        XCTAssertNotNil(menu.item(withTitle: "Check for Updates…"))
        try await waitForUpdateCheckerTestCondition { menu.item(withTitle: "Update Available: 0.5.0…") != nil }

        language.select(.simplifiedChinese)
        XCTAssertNotNil(menu.item(withTitle: "检查更新…"))
        XCTAssertNotNil(menu.item(withTitle: "发现新版本（0.5.0）…"))
        XCTAssertNil(menu.item(withTitle: "Check for Updates…"))

        language.select(.english)
        XCTAssertNotNil(menu.item(withTitle: "Check for Updates…"))
        XCTAssertNotNil(menu.item(withTitle: "Update Available: 0.5.0…"))
    }
}
