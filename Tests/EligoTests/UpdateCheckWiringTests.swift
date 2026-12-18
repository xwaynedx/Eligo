import AppKit
import Foundation
import XCTest
@testable import Eligo

/// Covers the settings toggle action, the activation trigger,
/// and their interaction with the checker's throttling. The checker's own
/// judgment rules are covered in `UpdateCheckerTests`; these tests exercise the
/// entry points the UI actually calls.
@MainActor
final class UpdateCheckWiringTests: XCTestCase {
    private let startDate = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeFixture(
        outcomes: [UpdateReleaseFetchOutcome]
    ) throws -> (checker: UpdateChecker, clock: UpdateCheckerTestClock, fetcher: StubUpdateReleaseFetcher, cleanup: () -> Void) {
        let (defaults, cleanup) = makeIsolatedUserDefaults()
        let clock = UpdateCheckerTestClock(startDate)
        let fetcher = StubUpdateReleaseFetcher(outcomes: outcomes)
        let checker = UpdateChecker(
            currentVersion: "0.2.0",
            now: { clock.now() },
            userDefaults: defaults,
            releaseFetcher: fetcher
        )
        return (checker, clock, fetcher, cleanup)
    }

    private func upToDateOutcome(tag: String = "v0.2.0") throws -> UpdateReleaseFetchOutcome {
        updateOutcome(statusCode: 200, body: try validReleaseBody(tag: tag))
    }

    // Acceptance: first turn-on with no throttling sends one request; later
    // reactivation does not repeat it.
    func testFirstToggleOnSendsOneRequestAndReactivationDoesNotRepeat() async throws {
        let (checker, _, fetcher, cleanup) = try makeFixture(outcomes: [try upToDateOutcome()])
        defer { cleanup() }

        checker.userToggledAutomaticChecks(enabled: true)
        XCTAssertTrue(checker.automaticChecksEnabled)
        try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 1 }
        try await waitForUpdateCheckerTestCondition { checker.lastCheckResult == .upToDate }

        // The same trigger the activation hook uses.
        _ = try await performUpdateCheckerCheck(on: checker, trigger: .automatic)
        XCTAssertEqual(fetcher.requestCount, 1)
    }

    // Acceptance: turning the switch off and back on within 24 hours of the
    // last automatic attempt does not send another request.
    func testToggleOffAndOnWithin24HoursDoesNotRepeatRequest() async throws {
        let (checker, clock, fetcher, cleanup) = try makeFixture(outcomes: [try upToDateOutcome(), try upToDateOutcome()])
        defer { cleanup() }

        checker.userToggledAutomaticChecks(enabled: true)
        try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 1 }
        try await waitForUpdateCheckerTestCondition { checker.lastCheckResult == .upToDate }

        checker.userToggledAutomaticChecks(enabled: false)
        checker.userToggledAutomaticChecks(enabled: true)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(fetcher.requestCount, 1)

        clock.advance(by: UpdateChecker.automaticCheckInterval + 1)
        checker.userToggledAutomaticChecks(enabled: false)
        checker.userToggledAutomaticChecks(enabled: true)
        try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 2 }
    }

    // Acceptance: while the rate limit is still active, turning the switch on
    // does not send a request. The limit is established through a manual check
    // so the 24-hour automatic-attempt throttle cannot mask this case.
    func testToggleOnDuringRateLimitDoesNotSendRequest() async throws {
        let rateLimited = updateOutcome(statusCode: 429, headers: ["Retry-After": "120"])
        let (checker, clock, fetcher, cleanup) = try makeFixture(outcomes: [rateLimited, try upToDateOutcome()])
        defer { cleanup() }

        let limited = try await performUpdateCheckerCheck(on: checker, trigger: .manual)
        XCTAssertEqual(limited, .rateLimited(retryAt: startDate.addingTimeInterval(120)))
        XCTAssertEqual(fetcher.requestCount, 1)

        checker.userToggledAutomaticChecks(enabled: true)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(fetcher.requestCount, 1)

        clock.advance(by: 121)
        checker.userToggledAutomaticChecks(enabled: false)
        checker.userToggledAutomaticChecks(enabled: true)
        try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 2 }
    }

    // Acceptance: flipping the switch in either direction records the choice;
    // never touching it does not.
    func testTogglingEitherDirectionMarksChoiceAndUntouchedDoesNot() async throws {
        let (checker, _, _, cleanup) = try makeFixture(outcomes: [try upToDateOutcome()])
        defer { cleanup() }

        XCTAssertFalse(checker.hasUserMadeAutomaticCheckChoice)
        checker.userToggledAutomaticChecks(enabled: true)
        XCTAssertTrue(checker.hasUserMadeAutomaticCheckChoice)

        let (second, _, _, secondCleanup) = try makeFixture(outcomes: [])
        defer { secondCleanup() }
        XCTAssertFalse(second.hasUserMadeAutomaticCheckChoice)
        second.userToggledAutomaticChecks(enabled: true)
        second.userToggledAutomaticChecks(enabled: false)
        XCTAssertTrue(second.hasUserMadeAutomaticCheckChoice)
    }

    // Only the settings toggle action records the user's choice.
    func testDirectEnableWithoutToggleActionDoesNotMarkChoice() async throws {
        let (checker, _, _, cleanup) = try makeFixture(outcomes: [])
        defer { cleanup() }

        checker.setAutomaticChecksEnabled(true)
        XCTAssertTrue(checker.automaticChecksEnabled)
        XCTAssertFalse(checker.hasUserMadeAutomaticCheckChoice)
    }

    // Acceptance: a manual trigger (menu) and an automatic trigger (settings or
    // activation) racing each other produce a single request.
    func testConcurrentManualAndAutomaticTriggersSendOneRequest() async throws {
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
        checker.setAutomaticChecksEnabled(true)

        let outcome = try upToDateOutcome()
        let manualTask = Task { await checker.performCheck(trigger: .manual) }
        let automaticTask = Task { await checker.performCheck(trigger: .automatic) }
        // Release the held response and cancel the tasks even if a wait fails,
        // so neither can leak into later tests.
        defer {
            fetcher.finishAll(outcome)
            manualTask.cancel()
            automaticTask.cancel()
        }
        try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 1 }
        try await waitForUpdateCheckerTestCondition { checker.inFlightCheckWaiterCount == 2 }
        fetcher.finishAll(outcome)
        let manualResult = try await awaitUpdateCheckerTaskResult(manualTask)
        let automaticResult = try await awaitUpdateCheckerTaskResult(automaticTask)

        XCTAssertEqual(fetcher.requestCount, 1)
        XCTAssertEqual(manualResult, .upToDate)
        XCTAssertEqual(automaticResult, .upToDate)
    }

    // The activation hook: enabled and due checks fire once; a second
    // activation does not repeat; a disabled switch never fires.
    func testActivationTriggerChecksOnlyWhenEnabledAndDue() async throws {
        let (defaults, cleanup) = makeIsolatedUserDefaults()
        defer { cleanup() }
        let clock = UpdateCheckerTestClock(startDate)
        let fetcher = StubUpdateReleaseFetcher(outcomes: [try upToDateOutcome()])
        let checker = UpdateChecker(
            currentVersion: "0.2.0",
            now: { clock.now() },
            userDefaults: defaults,
            releaseFetcher: fetcher
        )
        let delegate = AppDelegate(
            browserRepository: BrowserRepository(
                scanner: StubBrowserScanner(result: []),
                preferences: BrowserPreferences(userDefaults: defaults)
            ),
            routingPreferencesStore: RoutingPreferencesStore(userDefaults: defaults),
            setupGuideStore: SetupGuideStore(userDefaults: defaults),
            appLanguageStore: AppLanguageStore(userDefaults: defaults, systemPreferredLanguages: ["en-US"]),
            defaultBrowserController: DefaultBrowserController(manager: ControlledDefaultBrowserHandlers(), bundleIdentifier: "test.eligo"),
            updateChecker: checker
        )
        let notification = Notification(name: NSApplication.didBecomeActiveNotification)

        // Switch off: activation must not send anything.
        delegate.applicationDidBecomeActive(notification)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(fetcher.requestCount, 0)

        // Switch on: the first activation sends one request…
        checker.setAutomaticChecksEnabled(true)
        delegate.applicationDidBecomeActive(notification)
        try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 1 }
        try await waitForUpdateCheckerTestCondition { checker.lastCheckResult == .upToDate }

        // …and further activations within 24 hours do not repeat it.
        delegate.applicationDidBecomeActive(notification)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(fetcher.requestCount, 1)
    }
}
