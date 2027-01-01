import Foundation
import XCTest
@testable import Eligo

@MainActor
final class UpdateCheckerTests: XCTestCase {
    private let startDate = Date(timeIntervalSince1970: 1_800_000_000)

    func testReminderHistorySurvivesRelaunchWithdrawalAndEquivalentTags() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        let clock = fixture.clock
        let fetcher = fixture.fetcher
        func reload() -> UpdateChecker {
            UpdateChecker(currentVersion: "0.3", now: { clock.now() }, userDefaults: fixture.userDefaults,
                          releaseFetcher: fetcher)
        }
        func discover(_ tag: String, on checker: UpdateChecker) async throws {
            clock.advance(by: UpdateChecker.automaticCheckInterval + 1)
            fetcher.enqueue(updateOutcome(statusCode: 200, body: try validReleaseBody(tag: tag)))
            let result = try await performUpdateCheckerCheck(on: checker, trigger: .automatic)
            XCTAssertEqual(result, .updateAvailable)
        }
        fixture.checker.setAutomaticChecksEnabled(true)
        try await discover("v0.5", on: fixture.checker)
        XCTAssertEqual(fixture.checker.pendingAutomaticReminder?.tag, "v0.5")

        // The pre-reminder format has a known release but no reminder history.
        let restored = reload()
        XCTAssertTrue(restored.automaticChecksEnabled)
        XCTAssertEqual(restored.knownUpdate?.tag, "v0.5")
        XCTAssertNil(restored.pendingAutomaticReminder)
        _ = try await performUpdateCheckerCheck(on: restored, trigger: .automatic)
        XCTAssertEqual(fetcher.requestCount, 1)
        XCTAssertNil(restored.pendingAutomaticReminder)
        try await discover("v0.5", on: restored)
        restored.acknowledgeUpdate(try XCTUnwrap(restored.pendingAutomaticReminder))
        XCTAssertNil(restored.pendingAutomaticReminder)

        let nextLaunch = reload()
        try await discover("v0.5.0", on: nextLaunch)
        XCTAssertNil(nextLaunch.pendingAutomaticReminder)
        try await discover("v0.6", on: nextLaunch)
        XCTAssertEqual(nextLaunch.pendingAutomaticReminder?.tag, "v0.6")
        nextLaunch.acknowledgeUpdate(try XCTUnwrap(nextLaunch.pendingAutomaticReminder))
        fetcher.enqueue(updateOutcome(statusCode: 404))
        _ = try await performUpdateCheckerCheck(on: nextLaunch, trigger: .manual)
        XCTAssertNil(nextLaunch.knownUpdate)
        let afterWithdrawal = reload()
        for tag in ["v0.5", "v0.6.0"] {
            try await discover(tag, on: afterWithdrawal)
            XCTAssertNil(afterWithdrawal.pendingAutomaticReminder)
        }
    }

    func testReminderWaitEndsWhenDisabledOrReleaseDisappears() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        let checker = fixture.checker
        let available = updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.5"))
        checker.setAutomaticChecksEnabled(true)
        fixture.fetcher.enqueue(available)
        _ = try await performUpdateCheckerCheck(on: checker, trigger: .automatic)
        XCTAssertNotNil(checker.pendingAutomaticReminder)
        checker.setAutomaticChecksEnabled(false)
        checker.setAutomaticChecksEnabled(true)
        _ = try await performUpdateCheckerCheck(on: checker, trigger: .automatic)
        XCTAssertNil(checker.pendingAutomaticReminder)
        XCTAssertEqual(fixture.fetcher.requestCount, 1)

        fixture.clock.advance(by: UpdateChecker.automaticCheckInterval + 1)
        fixture.fetcher.enqueue(available)
        _ = try await performUpdateCheckerCheck(on: checker, trigger: .automatic)
        XCTAssertNotNil(checker.pendingAutomaticReminder)
        fixture.fetcher.enqueue(updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.5", assets: [])))
        _ = try await performUpdateCheckerCheck(on: checker, trigger: .manual)
        XCTAssertNil(checker.pendingAutomaticReminder)
        XCTAssertNil(checker.knownUpdate)
    }

    func testReminderRequiresAnActualAutomaticResultAndAnUnseenVersion() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        let checker = fixture.checker
        let available = updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.5"))
        fixture.fetcher.enqueue(available)
        await checker.checkManually { result in
            XCTAssertEqual(result, .updateAvailable)
            return true
        }
        checker.setAutomaticChecksEnabled(true)
        for outcome in [
            available, .transportFailure(.timeout), .transportFailure(.cancelled),
            updateOutcome(statusCode: 429, headers: ["Retry-After": "60"]), updateOutcome(statusCode: 404),
            updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.3"))
        ] {
            fixture.clock.advance(by: UpdateChecker.automaticCheckInterval + 1)
            fixture.fetcher.enqueue(outcome)
            _ = try await performUpdateCheckerCheck(on: checker, trigger: .automatic)
            XCTAssertNil(checker.pendingAutomaticReminder)
        }
        XCTAssertEqual(fixture.fetcher.requestCount, 7)
    }

    func testReminderWhenManualAndAutomaticChecksShareARequest() async throws {
        for manualFirst in [false, true] {
            for presented in [false, true] {
                let fixture = makeControlledFixture()
                defer { fixture.cleanup() }
                let checker = fixture.checker
                checker.setAutomaticChecksEnabled(true)
                let available = updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.5"))
                defer { fixture.fetcher.finishAll(available) }
                func start(manual: Bool) -> Task<Void, Never> {
                    Task { @MainActor in
                        if manual {
                            await checker.checkManually { result in
                                XCTAssertEqual(result, .updateAvailable)
                                XCTAssertNil(checker.pendingAutomaticReminder)
                                return presented
                            }
                        } else {
                            await checker.performCheck(trigger: .automatic)
                        }
                    }
                }
                let first = start(manual: manualFirst)
                try await waitForUpdateCheckerTestCondition { fixture.fetcher.requestCount == 1 }
                let second = start(manual: !manualFirst)
                try await waitForUpdateCheckerTestCondition { checker.inFlightCheckWaiterCount == 2 }
                fixture.fetcher.finishAll(available)
                try await awaitUpdateCheckerTaskResult(first)
                try await awaitUpdateCheckerTaskResult(second)
                XCTAssertEqual(fixture.fetcher.requestCount, 1)
                XCTAssertEqual(checker.pendingAutomaticReminder?.tag, presented ? nil : "v0.5")
            }
        }
    }

    func testRecheckKeepsLastCompletedResultUntilResponseArrives() async throws {
        let fixture = makeControlledFixture()
        let checker = fixture.checker
        let release = updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.5.0"))
        defer {
            fixture.fetcher.finishAll(release)
            fixture.cleanup()
        }
        let checks: [(UpdateReleaseFetchOutcome, UpdateCheckResult)] = [
            (release, .updateAvailable),
            (release, .updateAvailable),
            (.transportFailure(.networkUnavailable), .failure(.networkUnavailable)),
            (release, .updateAvailable)
        ]
        var previous = UpdateCheckResult.idle
        for (index, check) in checks.enumerated() {
            let task = Task { await checker.performCheck(trigger: .manual) }
            try await waitForUpdateCheckerTestCondition { fixture.fetcher.requestCount == index + 1 }
            XCTAssertEqual(checker.lastCheckResult, .checking)
            XCTAssertEqual(checker.windowResult, previous)
            fixture.fetcher.finishAll(check.0)
            let result = try await awaitUpdateCheckerTaskResult(task)
            XCTAssertEqual(result, check.1)
            XCTAssertEqual(checker.windowResult, result)
            previous = result
        }
    }

    func testAutomaticFailureKeepsWindowResultUntilAConclusiveCheck() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        let checker = fixture.checker
        checker.setAutomaticChecksEnabled(true)

        func check(_ outcome: UpdateReleaseFetchOutcome, expected: UpdateCheckResult) async throws {
            fixture.clock.advance(by: UpdateChecker.automaticCheckInterval + 1)
            fixture.fetcher.enqueue(outcome)
            let result = try await performUpdateCheckerCheck(on: checker, trigger: .automatic)
            XCTAssertEqual(result, expected)
            XCTAssertEqual(checker.lastCheckResult, expected)
        }

        try await check(.transportFailure(.timeout), expected: .failure(.timeout))
        XCTAssertEqual(checker.windowResult, .idle)
        try await check(updateOutcome(statusCode: 200, body: validReleaseBody(tag: "v0.3")), expected: .upToDate)
        try await check(.transportFailure(.networkUnavailable), expected: .failure(.networkUnavailable))
        XCTAssertEqual(checker.windowResult, .upToDate)
        try await check(updateOutcome(statusCode: 200, body: validReleaseBody(tag: "v0.5")), expected: .updateAvailable)
        let known = try XCTUnwrap(checker.knownUpdate)
        try await check(updateOutcome(statusCode: 503), expected: .failure(.serverError(statusCode: 503)))
        XCTAssertEqual(checker.windowResult, .updateAvailable)
        XCTAssertEqual(checker.knownUpdate, known)
        try await check(updateOutcome(statusCode: 404), expected: .releaseUnavailable)
        XCTAssertEqual(checker.windowResult, .releaseUnavailable)
        XCTAssertNil(checker.knownUpdate)
    }

    func testRestoredVersionSurvivesAutomaticFailureAndLimitUntilManualCheck() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        _ = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.5")
        let checker = UpdateChecker(
            currentVersion: "0.3", now: { [clock = fixture.clock] in clock.now() },
            userDefaults: fixture.userDefaults, releaseFetcher: fixture.fetcher
        )
        checker.setAutomaticChecksEnabled(true)
        XCTAssertEqual(checker.lastCheckResult, .idle)
        XCTAssertEqual(checker.windowResult, .updateAvailable)
        fixture.fetcher.enqueue(.transportFailure(.invalidResponse))
        let failed = try await performUpdateCheckerCheck(on: checker, trigger: .automatic)
        XCTAssertEqual(failed, .failure(.invalidResponse))
        XCTAssertEqual(checker.windowResult, .updateAvailable)
        fixture.clock.advance(by: UpdateChecker.automaticCheckInterval + 1)
        fixture.fetcher.enqueue(updateOutcome(statusCode: 429, headers: ["Retry-After": "120"]))
        let limited = try await performUpdateCheckerCheck(on: checker, trigger: .automatic)
        XCTAssertEqual(limited, .rateLimited(retryAt: fixture.clock.now().addingTimeInterval(120)))
        XCTAssertEqual(checker.windowResult, .updateAvailable)
        let manual = try await performUpdateCheckerCheck(on: checker, trigger: .manual)
        XCTAssertEqual(manual, limited)
        XCTAssertEqual(checker.windowResult, limited)
        XCTAssertEqual(checker.knownUpdate?.tag, "v0.5")
        XCTAssertEqual(fixture.fetcher.requestCount, 3)
    }

    func testFailureOutcomesPreserveKnownUpdate() async throws {
        let invalidJSONOutcome = updateOutcome(statusCode: 200, body: Data("not json".utf8))
        let invalidTagBody = try validReleaseBody(tag: "not-a-version")
        let scenarios: [(String, UpdateReleaseFetchOutcome, UpdateCheckResult)] = [
            ("network unavailable", .transportFailure(.networkUnavailable), .failure(.networkUnavailable)),
            ("timeout", .transportFailure(.timeout), .failure(.timeout)),
            ("server error", updateOutcome(statusCode: 503), .failure(.serverError(statusCode: 503))),
            ("redirect", updateOutcome(statusCode: 302), .failure(.unexpectedHTTPStatus(statusCode: 302))),
            ("unparseable response", invalidJSONOutcome, .failure(.invalidResponse)),
            ("unparseable tag", updateOutcome(statusCode: 200, body: invalidTagBody), .failure(.invalidResponse))
        ]

        for (name, outcome, expected) in scenarios {
            let fixture = makeFixture()
            defer { fixture.cleanup() }
            let established = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")
            XCTAssertEqual(established, .updateAvailable, name)
            let known = try XCTUnwrap(fixture.checker.knownUpdate, name)

            fixture.fetcher.enqueue(outcome)
            let result = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

            XCTAssertEqual(result, expected, name)
            XCTAssertEqual(fixture.checker.knownUpdate, known, name)
            XCTAssertEqual(fixture.fetcher.requestCount, 2, name)
        }
    }

    func testFailureThenUpToDateClearsKnownUpdate() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }

        _ = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")
        let known = try XCTUnwrap(fixture.checker.knownUpdate)

        fixture.fetcher.enqueue(.transportFailure(.networkUnavailable))
        let failure = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        XCTAssertEqual(failure, .failure(.networkUnavailable))
        XCTAssertEqual(fixture.checker.knownUpdate, known)

        fixture.fetcher.enqueue(updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.3")))
        let upToDate = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        XCTAssertEqual(upToDate, .upToDate)
        XCTAssertNil(fixture.checker.knownUpdate)
    }

    func testFailureThen404ClearsKnownUpdatePersistently() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }

        _ = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")
        let known = try XCTUnwrap(fixture.checker.knownUpdate)

        fixture.fetcher.enqueue(.transportFailure(.networkUnavailable))
        let failure = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        XCTAssertEqual(failure, .failure(.networkUnavailable))
        XCTAssertEqual(fixture.checker.knownUpdate, known)

        fixture.fetcher.enqueue(updateOutcome(statusCode: 404))
        let missingRelease = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        XCTAssertEqual(missingRelease, .releaseUnavailable)
        XCTAssertNil(fixture.checker.knownUpdate)

        let reloaded = UpdateChecker(
            currentVersion: "0.3",
            now: { [clock = fixture.clock] in clock.now() },
            userDefaults: fixture.userDefaults,
            releaseFetcher: StubUpdateReleaseFetcher()
        )
        XCTAssertNil(reloaded.knownUpdate)
    }

    func testFailureThenIncompleteAssetsClearKnownUpdatePersistently() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }

        _ = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")
        let known = try XCTUnwrap(fixture.checker.knownUpdate)

        fixture.fetcher.enqueue(.transportFailure(.networkUnavailable))
        let failure = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        XCTAssertEqual(failure, .failure(.networkUnavailable))
        XCTAssertEqual(fixture.checker.knownUpdate, known)

        let incompleteAssets = customReleaseAssets(tag: "v0.4", includeArchive: true, includeChecksum: false)
        let incompleteBody = try validReleaseBody(tag: "v0.4", assets: incompleteAssets)
        fixture.fetcher.enqueue(updateOutcome(statusCode: 200, body: incompleteBody))
        let incomplete = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        XCTAssertEqual(incomplete, .releaseUnavailable)
        XCTAssertNil(fixture.checker.knownUpdate)

        let reloaded = UpdateChecker(
            currentVersion: "0.3",
            now: { [clock = fixture.clock] in clock.now() },
            userDefaults: fixture.userDefaults,
            releaseFetcher: StubUpdateReleaseFetcher()
        )
        XCTAssertNil(reloaded.knownUpdate)
    }

    func testHigherVersionWithCompleteReleaseUpdatesKnownAndResult() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }

        let result = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")

        XCTAssertEqual(result, .updateAvailable)
        let known = try XCTUnwrap(fixture.checker.knownUpdate)
        XCTAssertEqual(known.tag, "v0.4")
        XCTAssertEqual(known.releasePageURL.absoluteString, "https://github.com/xwaynedx/Eligo/releases/tag/v0.4")
        XCTAssertEqual(known.displayVersion, "0.4")
    }

    func testTwoPartTagRequiresUnnormalizedAssetNames() async throws {
        let fixture = makeFixture(currentVersion: "0.2")
        defer { fixture.cleanup() }

        let normalizedNames = customReleaseAssets(
            tag: "v0.3",
            archiveName: "Eligo-0.3.0-macos-universal.zip",
            checksumName: "Eligo-0.3.0-macos-universal.zip.sha256"
        )
        let normalizedBody = try validReleaseBody(tag: "v0.3", assets: normalizedNames)
        fixture.fetcher.enqueue(updateOutcome(statusCode: 200, body: normalizedBody))
        let normalized = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        XCTAssertEqual(normalized, .releaseUnavailable)
        XCTAssertNil(fixture.checker.knownUpdate)

        let result = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.3")
        XCTAssertEqual(result, .updateAvailable)
        XCTAssertEqual(fixture.checker.knownUpdate?.tag, "v0.3")
        XCTAssertEqual(fixture.checker.knownUpdate?.displayVersion, "0.3")
    }

    func testHigherVersionWithMismatchedReleasePageClearsKnownAndReportsUnavailable() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        _ = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")
        XCTAssertNotNil(fixture.checker.knownUpdate)

        let body = try validReleaseBody(
            tag: "v0.5",
            htmlURL: "https://github.com/xwaynedx/Eligo/releases/tag/v0.4"
        )
        fixture.fetcher.enqueue(updateOutcome(statusCode: 200, body: body))
        let result = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

        XCTAssertEqual(result, .releaseUnavailable)
        XCTAssertNil(fixture.checker.knownUpdate)
    }

    func testHigherVersionWithUnparseableReleasePageClearsKnownAndReportsUnavailable() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        _ = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")
        XCTAssertNotNil(fixture.checker.knownUpdate)

        let body = try validReleaseBody(tag: "v0.5", htmlURL: "http://[")
        fixture.fetcher.enqueue(updateOutcome(statusCode: 200, body: body))
        let result = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

        XCTAssertEqual(result, .releaseUnavailable)
        XCTAssertNil(fixture.checker.knownUpdate)
    }

    func testMissingOrMalformedReleaseMetadataIsUnavailableWhenVersionIsHigher() async throws {
        var missingHTML: [String: Any] = [
            "tag_name": "v0.5",
            "assets": customReleaseAssets(tag: "v0.5")
        ]
        var nonStringHTML = missingHTML
        nonStringHTML["html_url"] = 42
        missingHTML["html_url"] = nil

        let missingAssets: [String: Any] = [
            "tag_name": "v0.5",
            "html_url": "https://github.com/xwaynedx/Eligo/releases/tag/v0.5"
        ]
        let nonArrayAssets: [String: Any] = [
            "tag_name": "v0.5",
            "html_url": "https://github.com/xwaynedx/Eligo/releases/tag/v0.5",
            "assets": "not an array"
        ]
        let scenarios: [(String, [String: Any])] = [
            ("missing html_url", missingHTML),
            ("non-string html_url", nonStringHTML),
            ("missing assets", missingAssets),
            ("non-array assets", nonArrayAssets)
        ]

        for (name, object) in scenarios {
            let fixture = makeFixture()
            defer { fixture.cleanup() }
            _ = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")
            XCTAssertNotNil(fixture.checker.knownUpdate, name)

            fixture.fetcher.enqueue(updateOutcome(
                statusCode: 200,
                body: try JSONSerialization.data(withJSONObject: object)
            ))
            let result = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

            XCTAssertEqual(result, .releaseUnavailable, name)
            XCTAssertNil(fixture.checker.knownUpdate, name)
        }
    }

    func testNotHigherVersionIsUpToDateEvenWhenReleaseMetadataIsMalformed() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        _ = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")
        XCTAssertNotNil(fixture.checker.knownUpdate)

        let object: [String: Any] = [
            "tag_name": "v0.3",
            "html_url": "http://["
        ]
        fixture.fetcher.enqueue(updateOutcome(
            statusCode: 200,
            body: try JSONSerialization.data(withJSONObject: object)
        ))
        let result = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

        XCTAssertEqual(result, .upToDate)
        XCTAssertNil(fixture.checker.knownUpdate)
    }

    func testZeroByteOrMissingAssetsDoNotCount() async throws {
        let cases: [(String, [[String: Any]])] = [
            ("empty archive", customReleaseAssets(tag: "v0.4", archiveSize: 0)),
            ("empty checksum", customReleaseAssets(tag: "v0.4", checksumSize: 0)),
            ("archive only", customReleaseAssets(tag: "v0.4", includeChecksum: false)),
            ("checksum only", customReleaseAssets(tag: "v0.4", includeArchive: false))
        ]

        for (name, assets) in cases {
            let fixture = makeFixture()
            defer { fixture.cleanup() }
            let body = try validReleaseBody(tag: "v0.4", assets: assets)
            fixture.fetcher.enqueue(updateOutcome(statusCode: 200, body: body))

            let result = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

            XCTAssertEqual(result, .releaseUnavailable, name)
            XCTAssertNil(fixture.checker.knownUpdate, name)
        }
    }

    func testBooleanAssetSizesAreInvalidAndClearKnownUpdatePersistently() async throws {
        for (name, assetIndex) in [("archive", 0), ("checksum", 1)] {
            let fixture = makeFixture()
            defer { fixture.cleanup() }
            _ = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")
            XCTAssertNotNil(fixture.checker.knownUpdate, name)

            var assets = customReleaseAssets(tag: "v0.5")
            assets[assetIndex]["size"] = true
            let body = try validReleaseBody(tag: "v0.5", assets: assets)
            fixture.fetcher.enqueue(updateOutcome(statusCode: 200, body: body))
            let result = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

            XCTAssertEqual(result, .releaseUnavailable, name)
            XCTAssertNil(fixture.checker.knownUpdate, name)
            let reloaded = UpdateChecker(
                currentVersion: "0.3",
                now: { [clock = fixture.clock] in clock.now() },
                userDefaults: fixture.userDefaults,
                releaseFetcher: StubUpdateReleaseFetcher()
            )
            XCTAssertNil(reloaded.knownUpdate, name)
        }
    }

    func testNonIntegerAssetSizeTypesDoNotCount() async throws {
        for (name, invalidSize) in [
            ("boolean", true as Any),
            ("string", "100" as Any),
            ("decimal", 1.5 as Any),
            ("null", NSNull() as Any)
        ] {
            let fixture = makeFixture()
            defer { fixture.cleanup() }
            var assets = customReleaseAssets(tag: "v0.5")
            assets[0]["size"] = invalidSize
            let body = try validReleaseBody(tag: "v0.5", assets: assets)
            fixture.fetcher.enqueue(updateOutcome(statusCode: 200, body: body))

            let result = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

            XCTAssertEqual(result, .releaseUnavailable, name)
            XCTAssertNil(fixture.checker.knownUpdate, name)
        }
    }

    func testIntegralValuedDecimalAssetSizeDoesNotCount() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        let body = Data("""
        {
          "tag_name": "v0.5",
          "html_url": "https://github.com/xwaynedx/Eligo/releases/tag/v0.5",
          "assets": [
            {"name": "Eligo-0.5-macos-universal.zip", "size": 1.0},
            {"name": "Eligo-0.5-macos-universal.zip.sha256", "size": 64}
          ]
        }
        """.utf8)
        fixture.fetcher.enqueue(updateOutcome(statusCode: 200, body: body))

        let result = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

        XCTAssertEqual(result, .releaseUnavailable)
        XCTAssertNil(fixture.checker.knownUpdate)
    }

    func testOutOfRangeAssetSizesAreInvalidResponseAndPreserveKnownUpdate() async throws {
        let oversizedInteger = String(repeating: "9", count: 400)
        for tag in ["v0.2", "v0.5"] {
            for (sizeName, sizeLiteral) in [("exponent overflow", "1e309"), ("400 digit integer", oversizedInteger)] {
                let fixture = makeFixture()
                defer { fixture.cleanup() }
                _ = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")
                let known = try XCTUnwrap(fixture.checker.knownUpdate)
                let versionText = ReleaseVersion.displayText(forTag: tag)
                let body = Data("""
                {
                  "tag_name": "\(tag)",
                  "html_url": "https://github.com/xwaynedx/Eligo/releases/tag/\(tag)",
                  "assets": [
                    {"name": "Eligo-\(versionText)-macos-universal.zip", "size": \(sizeLiteral)},
                    {"name": "Eligo-\(versionText)-macos-universal.zip.sha256", "size": 64}
                  ]
                }
                """.utf8)
                fixture.fetcher.enqueue(updateOutcome(statusCode: 200, body: body))

                let result = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

                XCTAssertEqual(result, .failure(.invalidResponse), "\(tag) \(sizeName)")
                XCTAssertEqual(fixture.checker.knownUpdate, known, "\(tag) \(sizeName)")
                let reloaded = UpdateChecker(
                    currentVersion: "0.3",
                    now: { [clock = fixture.clock] in clock.now() },
                    userDefaults: fixture.userDefaults,
                    releaseFetcher: StubUpdateReleaseFetcher()
                )
                XCTAssertEqual(reloaded.knownUpdate, known, "\(tag) \(sizeName)")
            }
        }
    }

    func testMalformedExtraAssetsDoNotAffectValidRelease() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        var assets = customReleaseAssets(tag: "v0.5")
        assets.append(["name": 42, "size": true])
        assets.append(["size": "not an integer"])
        assets.append(["name": "unrelated.txt"])
        let body = try validReleaseBody(tag: "v0.5", assets: assets)
        fixture.fetcher.enqueue(updateOutcome(statusCode: 200, body: body))

        let result = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

        XCTAssertEqual(result, .updateAvailable)
        XCTAssertEqual(fixture.checker.knownUpdate?.tag, "v0.5")
    }

    func testReleasePageURLValidation() {
        let tag = "v0.4"

        XCTAssertTrue(UpdateChecker.isReleasePageURL("https://github.com/xwaynedx/Eligo/releases/tag/v0.4", forTag: tag))
        XCTAssertTrue(UpdateChecker.isReleasePageURL("https://github.com/XWAYNEDX/ELIGO/releases/tag/v0.4", forTag: tag))

        for (name, string) in [
            ("different owner", "https://github.com/other/Eligo/releases/tag/v0.4"),
            ("different repository", "https://github.com/xwaynedx/Other/releases/tag/v0.4"),
            ("empty port", "https://github.com:/xwaynedx/Eligo/releases/tag/v0.4"),
            ("numeric port", "https://github.com:443/xwaynedx/Eligo/releases/tag/v0.4"),
            ("out-of-range port", "https://github.com:99999/xwaynedx/Eligo/releases/tag/v0.4"),
            ("user information", "https://user@github.com/xwaynedx/Eligo/releases/tag/v0.4"),
            ("encoded host", "https://%67ithub.com/xwaynedx/Eligo/releases/tag/v0.4"),
            ("uppercase scheme", "HTTPS://github.com/xwaynedx/Eligo/releases/tag/v0.4"),
            ("uppercase host", "https://GITHUB.com/xwaynedx/Eligo/releases/tag/v0.4"),
            ("uppercase releases/tag", "https://github.com/xwaynedx/Eligo/RELEASES/TAG/v0.4"),
            ("encoded slash in releases/tag", "https://github.com/xwaynedx/Eligo/releases%2Ftag/v0.4"),
            ("extra path segment", "https://github.com/xwaynedx/Eligo/releases/tag/v0.4/extra"),
            ("double slash", "https://github.com/xwaynedx/Eligo//releases/tag/v0.4"),
            ("trailing slash", "https://github.com/xwaynedx/Eligo/releases/tag/v0.4/"),
            ("query", "https://github.com/xwaynedx/Eligo/releases/tag/v0.4?x=1"),
            ("fragment", "https://github.com/xwaynedx/Eligo/releases/tag/v0.4#x"),
            ("encoded owner", "https://github.com/xwayned%78/Eligo/releases/tag/v0.4"),
            ("encoded repository", "https://github.com/xwaynedx/Elig%6F/releases/tag/v0.4"),
            ("encoded tag", "https://github.com/xwaynedx/Eligo/releases/tag/v0.%34"),
            ("different tag", "https://github.com/xwaynedx/Eligo/releases/tag/v0.5"),
            ("not https", "http://github.com/xwaynedx/Eligo/releases/tag/v0.4"),
            ("not github.com", "https://example.com/xwaynedx/Eligo/releases/tag/v0.4")
        ] {
            XCTAssertFalse(UpdateChecker.isReleasePageURL(string, forTag: tag), name)
        }
    }

    func testInvalidRawReleasePageExamplesAreUnavailableForHigherVersion() async throws {
        for (name, releasePageURL) in invalidReleasePageShapeExamples(tag: "v0.5") {
            let fixture = makeFixture()
            defer { fixture.cleanup() }
            let body = try validReleaseBody(tag: "v0.5", htmlURL: releasePageURL)
            fixture.fetcher.enqueue(updateOutcome(statusCode: 200, body: body))

            let result = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

            XCTAssertEqual(result, .releaseUnavailable, name)
            XCTAssertNil(fixture.checker.knownUpdate, name)
        }
    }

    func testStoredInvalidRawReleasePageExamplesAreDiscarded() async throws {
        for (name, releasePageURL) in invalidReleasePageShapeExamples(tag: "v0.4") {
            let fixture = makeFixture()
            defer { fixture.cleanup() }
            _ = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")
            let storedData = try XCTUnwrap(fixture.userDefaults.data(forKey: UpdateChecker.storageKey), name)
            var storedObject = try XCTUnwrap(JSONSerialization.jsonObject(with: storedData) as? [String: Any], name)
            var knownObject = try XCTUnwrap(storedObject["knownUpdate"] as? [String: Any], name)
            knownObject["releasePageURL"] = releasePageURL
            storedObject["knownUpdate"] = knownObject
            fixture.userDefaults.set(try JSONSerialization.data(withJSONObject: storedObject), forKey: UpdateChecker.storageKey)

            let reloaded = UpdateChecker(
                currentVersion: "0.3",
                now: { [clock = fixture.clock] in clock.now() },
                userDefaults: fixture.userDefaults,
                releaseFetcher: StubUpdateReleaseFetcher()
            )

            XCTAssertNil(reloaded.knownUpdate, name)
            let rewrittenData = try XCTUnwrap(fixture.userDefaults.data(forKey: UpdateChecker.storageKey), name)
            let rewrittenObject = try XCTUnwrap(JSONSerialization.jsonObject(with: rewrittenData) as? [String: Any], name)
            XCTAssertNil(rewrittenObject["knownUpdate"], name)
        }
    }

    func testInvalidCurrentVersionDoesNotRequestOrExposeKnownUpdate() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        _ = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")

        let replacementFetcher = StubUpdateReleaseFetcher()
        let developmentChecker = UpdateChecker(
            currentVersion: "dev",
            now: { [clock = fixture.clock] in clock.now() },
            userDefaults: fixture.userDefaults,
            releaseFetcher: replacementFetcher
        )
        let result = try await performUpdateCheckerCheck(on: developmentChecker, trigger: .manual)

        XCTAssertEqual(result, .failure(.invalidCurrentVersion))
        XCTAssertEqual(developmentChecker.lastCheckResult, .failure(.invalidCurrentVersion))
        XCTAssertEqual(developmentChecker.windowResult, .failure(.invalidCurrentVersion))
        XCTAssertNil(developmentChecker.knownUpdate)
        XCTAssertEqual(replacementFetcher.requestCount, 0)
    }

    func testKnownUpdateHiddenUnderInvalidCurrentVersionIsRestoredForLaterValidVersion() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        _ = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")
        let known = try XCTUnwrap(fixture.checker.knownUpdate)

        let developmentChecker = UpdateChecker(
            currentVersion: "dev",
            now: { [clock = fixture.clock] in clock.now() },
            userDefaults: fixture.userDefaults,
            releaseFetcher: StubUpdateReleaseFetcher()
        )
        XCTAssertNil(developmentChecker.knownUpdate)

        developmentChecker.setAutomaticChecksEnabled(true)

        let validAgain = UpdateChecker(
            currentVersion: "0.3",
            now: { [clock = fixture.clock] in clock.now() },
            userDefaults: fixture.userDefaults,
            releaseFetcher: StubUpdateReleaseFetcher()
        )
        XCTAssertEqual(validAgain.knownUpdate, known)
    }

    func testTimeoutLeavesCheckingAndAllowsSubsequentManualCheck() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        fixture.fetcher.enqueue(.transportFailure(.timeout))

        let timedOut = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        XCTAssertEqual(timedOut, .failure(.timeout))
        XCTAssertEqual(fixture.checker.lastCheckResult, .failure(.timeout))

        let retry = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")
        XCTAssertEqual(retry, .updateAvailable)
        XCTAssertEqual(fixture.fetcher.requestCount, 2)
    }

    func testCancellationLeavesCheckingAndAllowsSubsequentManualCheck() async throws {
        let (userDefaults, cleanup) = makeIsolatedUserDefaults()
        defer { cleanup() }
        let clock = UpdateCheckerTestClock(startDate)
        let fetcher = ControlledUpdateReleaseFetcher(respondsToCancellation: false)
        let checker = UpdateChecker(
            currentVersion: "0.3",
            now: { clock.now() },
            userDefaults: userDefaults,
            releaseFetcher: fetcher
        )

        let first = Task { await checker.performCheck(trigger: .manual) }
        try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 1 }
        XCTAssertEqual(checker.lastCheckResult, .checking)
        let firstSharedCheck = try XCTUnwrap(checker.inFlightSharedCheck)

        first.cancel()
        let cancelled = try await awaitUpdateCheckerTaskResult(first)
        XCTAssertEqual(cancelled, .failure(.cancelled))
        XCTAssertEqual(checker.lastCheckResult, .failure(.cancelled))
        XCTAssertEqual(checker.windowResult, .failure(.cancelled))
        XCTAssertNil(checker.inFlightSharedCheck)

        let second = Task { await checker.performCheck(trigger: .manual) }
        try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 2 }
        fetcher.finishLast(updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.4")))
        let retried = try await awaitUpdateCheckerTaskResult(second)
        XCTAssertEqual(retried, .updateAvailable)
        XCTAssertEqual(fetcher.requestCount, 2)

        fetcher.finishNext(.transportFailure(.cancelled))
        try await waitForUpdateCheckerTestCondition { firstSharedCheck.isFinished }
        XCTAssertEqual(checker.lastCheckResult, .updateAvailable)
    }

    func testPartialCancellationKeepsCheckingAndInFlight() async throws {
        let (userDefaults, cleanup) = makeIsolatedUserDefaults()
        defer { cleanup() }
        let clock = UpdateCheckerTestClock(startDate)
        let fetcher = ControlledUpdateReleaseFetcher(respondsToCancellation: false)
        let checker = UpdateChecker(
            currentVersion: "0.3",
            now: { clock.now() },
            userDefaults: userDefaults,
            releaseFetcher: fetcher
        )

        let first = Task { await checker.performCheck(trigger: .manual) }
        try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 1 }
        let second = Task { await checker.performCheck(trigger: .manual) }
        try await waitForUpdateCheckerTestCondition { checker.inFlightCheckWaiterCount == 2 }
        let sharedCheck = try XCTUnwrap(checker.inFlightSharedCheck)

        first.cancel()
        let cancelled = try await awaitUpdateCheckerTaskResult(first)
        XCTAssertEqual(cancelled, .failure(.cancelled))
        XCTAssertEqual(checker.lastCheckResult, .checking)
        XCTAssertTrue(checker.inFlightSharedCheck === sharedCheck)

        fetcher.finishAll(updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.4")))
        let continued = try await awaitUpdateCheckerTaskResult(second)
        XCTAssertEqual(continued, .updateAvailable)
        XCTAssertEqual(checker.lastCheckResult, .updateAvailable)
    }

    func testFinalCancellationClearsInFlightAndIgnoresLateResponses() async throws {
        for (name, lateOutcome) in try overlappingOldOutcomes() {
            let fixture = makeControlledFixture()
            defer { fixture.cleanup() }
            let established = try await performControlledCheck(
                fixture: fixture,
                outcome: updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.4")),
                expectedRequestCount: 1
            )
            XCTAssertEqual(established, .updateAvailable, name)
            let knownBeforeCancellation = try XCTUnwrap(fixture.checker.knownUpdate, name)
            let storedDataBeforeCancellation = try XCTUnwrap(fixture.userDefaults.data(forKey: UpdateChecker.storageKey), name)

            let check = Task { await fixture.checker.performCheck(trigger: .manual) }
            try await waitForUpdateCheckerTestCondition { fixture.fetcher.requestCount == 2 }
            let sharedCheck = try XCTUnwrap(fixture.checker.inFlightSharedCheck)
            check.cancel()
            let cancelled = try await awaitUpdateCheckerTaskResult(check)
            XCTAssertEqual(cancelled, .failure(.cancelled), name)
            XCTAssertEqual(fixture.checker.lastCheckResult, .failure(.cancelled), name)
            XCTAssertNil(fixture.checker.inFlightSharedCheck, name)

            fixture.fetcher.finishNext(lateOutcome)
            try await waitForUpdateCheckerTestCondition { sharedCheck.isFinished }
            XCTAssertEqual(fixture.checker.lastCheckResult, .failure(.cancelled), name)
            XCTAssertNil(fixture.checker.inFlightSharedCheck, name)
            XCTAssertEqual(fixture.checker.knownUpdate, knownBeforeCancellation, name)
            XCTAssertEqual(fixture.userDefaults.data(forKey: UpdateChecker.storageKey), storedDataBeforeCancellation, name)
        }
    }

    func testConcurrentChecksReuseInFlightRequest() async throws {
        let (userDefaults, cleanup) = makeIsolatedUserDefaults()
        defer { cleanup() }
        let clock = UpdateCheckerTestClock(startDate)
        let fetcher = ControlledUpdateReleaseFetcher()
        let checker = UpdateChecker(
            currentVersion: "0.3",
            now: { clock.now() },
            userDefaults: userDefaults,
            releaseFetcher: fetcher
        )
        checker.setAutomaticChecksEnabled(true)

        let first = Task { await checker.performCheck(trigger: .manual) }
        try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 1 }
        let second = Task { await checker.performCheck(trigger: .manual) }
        let third = Task { await checker.performCheck(trigger: .automatic) }
        try await waitForUpdateCheckerTestCondition { checker.inFlightCheckWaiterCount == 3 }
        XCTAssertEqual(fetcher.requestCount, 1)

        fetcher.finishAll(updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.4")))
        let firstResult = try await awaitUpdateCheckerTaskResult(first)
        let secondResult = try await awaitUpdateCheckerTaskResult(second)
        let thirdResult = try await awaitUpdateCheckerTaskResult(third)
        XCTAssertEqual([firstResult, secondResult, thirdResult], [.updateAvailable, .updateAvailable, .updateAvailable])
        XCTAssertEqual(fetcher.requestCount, 1)
        XCTAssertEqual(checker.lastCheckResult, .updateAvailable)
    }

    func testManualJoiningAutomaticCheckShowsFailureOnlyWhileStillWaiting() async throws {
        for cancelManual in [false, true] {
            let fixture = makeControlledFixture()
            defer { fixture.cleanup() }
            let checker = fixture.checker
            checker.setAutomaticChecksEnabled(true)
            let failure = UpdateReleaseFetchOutcome.transportFailure(.timeout)
            defer { fixture.fetcher.finishAll(failure) }
            let automatic = Task { await checker.performCheck(trigger: .automatic) }
            try await waitForUpdateCheckerTestCondition { fixture.fetcher.requestCount == 1 }
            let manual = Task { await checker.performCheck(trigger: .manual) }
            try await waitForUpdateCheckerTestCondition { checker.inFlightCheckWaiterCount == 2 }
            if cancelManual {
                manual.cancel()
                try await waitForUpdateCheckerTestCondition { checker.inFlightCheckWaiterCount == 1 }
            }
            fixture.fetcher.finishAll(failure)
            let automaticResult = try await awaitUpdateCheckerTaskResult(automatic)
            let manualResult = try await awaitUpdateCheckerTaskResult(manual)
            XCTAssertEqual(automaticResult, .failure(.timeout))
            XCTAssertEqual(manualResult, cancelManual ? .failure(.cancelled) : .failure(.timeout))
            XCTAssertEqual(checker.windowResult, cancelManual ? .idle : .failure(.timeout))
            XCTAssertEqual(fixture.fetcher.requestCount, 1)
        }
    }

    func testAutomaticCheckReusingFailingManualCheckDoesNotRecordAutomaticAttempt() async throws {
        let fixture = makeControlledFixture()
        defer { fixture.cleanup() }
        fixture.checker.setAutomaticChecksEnabled(true)

        let manual = Task { await fixture.checker.performCheck(trigger: .manual) }
        try await waitForUpdateCheckerTestCondition { fixture.fetcher.requestCount == 1 }
        let automatic = Task { await fixture.checker.performCheck(trigger: .automatic) }
        try await waitForUpdateCheckerTestCondition { fixture.checker.inFlightCheckWaiterCount == 2 }
        fixture.fetcher.finishAll(.transportFailure(.networkUnavailable))

        let manualResult = try await awaitUpdateCheckerTaskResult(manual)
        let automaticResult = try await awaitUpdateCheckerTaskResult(automatic)
        XCTAssertEqual(manualResult, .failure(.networkUnavailable))
        XCTAssertEqual(automaticResult, .failure(.networkUnavailable))
        XCTAssertEqual(fixture.checker.windowResult, .failure(.networkUnavailable))
        let storedData = try XCTUnwrap(fixture.userDefaults.data(forKey: UpdateChecker.storageKey))
        let storedObject = try XCTUnwrap(JSONSerialization.jsonObject(with: storedData) as? [String: Any])
        XCTAssertNil(storedObject["lastAutomaticCheckAttemptAt"])

        let nextAutomatic = Task { await fixture.checker.performCheck(trigger: .automatic) }
        try await waitForUpdateCheckerTestCondition { fixture.fetcher.requestCount == 2 }
        fixture.fetcher.finishAll(updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.4")))
        let nextResult = try await awaitUpdateCheckerTaskResult(nextAutomatic)
        XCTAssertEqual(nextResult, .updateAvailable)
        XCTAssertEqual(fixture.fetcher.requestCount, 2)
    }

    func testControlledFetcherReturnsCancelledForAlreadyCancelledTask() async throws {
        let fetcher = ControlledUpdateReleaseFetcher()
        let url = try XCTUnwrap(URL(string: "https://api.github.com/repos/xwaynedx/Eligo/releases/latest"))
        let task = Task { await fetcher.fetchLatestRelease(from: url) }
        task.cancel()

        let outcome = try await awaitUpdateCheckerTaskResult(task)

        XCTAssertEqual(outcome, .transportFailure(.cancelled))
    }

    func testWaiterCancelledBeforeRegistrationKeepsCancellationAfterFinish() async throws {
        let sharedCheck = SharedUpdateCheck()
        let cancelledID = try XCTUnwrap(sharedCheck.addWaiter(trigger: .manual))
        let continuingID = try XCTUnwrap(sharedCheck.addWaiter(trigger: .automatic))

        sharedCheck.cancelWaiter(cancelledID)
        sharedCheck.finish(.updateAvailable)

        let cancelledResult = try await awaitUpdateCheckerTaskResult(Task { await sharedCheck.wait(for: cancelledID) })
        let continuingResult = try await awaitUpdateCheckerTaskResult(Task { await sharedCheck.wait(for: continuingID) })
        XCTAssertEqual(cancelledResult, .failure(.cancelled))
        XCTAssertEqual(continuingResult, .updateAvailable)
    }

    func testWaiterCancelledAfterFinishBeforeRegistrationReceivesFinishedResult() async throws {
        let sharedCheck = SharedUpdateCheck()
        let waiterID = try XCTUnwrap(sharedCheck.addWaiter(trigger: .manual))

        sharedCheck.finish(.updateAvailable)
        sharedCheck.cancelWaiter(waiterID)

        let result = try await awaitUpdateCheckerTaskResult(Task { await sharedCheck.wait(for: waiterID) })
        XCTAssertEqual(result, .updateAvailable)
    }

    func testCancellationBeforeCommitPrevents200StateWrite() async throws {
        let fixture = makeControlledFixture()
        defer { fixture.cleanup() }
        let outcome = updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.5"))

        try await cancelBeforeCommit(fixture: fixture, outcome: outcome, expectedRequestCount: 1)

        XCTAssertNil(fixture.checker.knownUpdate)
        XCTAssertEqual(fixture.checker.lastCheckResult, .failure(.cancelled))
        let retry = try await performControlledCheck(
            fixture: fixture,
            outcome: updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.5")),
            expectedRequestCount: 2
        )
        XCTAssertEqual(retry, .updateAvailable)
        XCTAssertEqual(fixture.checker.knownUpdate?.tag, "v0.5")
    }

    func testCommitBeforeCancellationCommits200Result() async throws {
        let fixture = makeControlledFixture()
        defer { fixture.cleanup() }
        let outcome = updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.5"))

        let result = try await commitBeforeCancellation(fixture: fixture, outcome: outcome, expectedRequestCount: 1)

        XCTAssertEqual(result, .updateAvailable)
        XCTAssertEqual(fixture.checker.lastCheckResult, .updateAvailable)
        XCTAssertEqual(fixture.checker.knownUpdate?.tag, "v0.5")
    }

    func testCancellationBeforeCommitPrevents404StateWrite() async throws {
        let fixture = makeControlledFixture()
        defer { fixture.cleanup() }
        let established = try await performControlledCheck(
            fixture: fixture,
            outcome: updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.4")),
            expectedRequestCount: 1
        )
        XCTAssertEqual(established, .updateAvailable)
        let known = try XCTUnwrap(fixture.checker.knownUpdate)

        try await cancelBeforeCommit(fixture: fixture, outcome: updateOutcome(statusCode: 404), expectedRequestCount: 2)

        XCTAssertEqual(fixture.checker.knownUpdate, known)
        XCTAssertEqual(fixture.checker.lastCheckResult, .failure(.cancelled))
        let reloaded = UpdateChecker(
            currentVersion: "0.3",
            now: { [clock = fixture.clock] in clock.now() },
            userDefaults: fixture.userDefaults,
            releaseFetcher: StubUpdateReleaseFetcher()
        )
        XCTAssertEqual(reloaded.knownUpdate, known)

        let retry = try await performControlledCheck(
            fixture: fixture,
            outcome: updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.5")),
            expectedRequestCount: 3
        )
        XCTAssertEqual(retry, .updateAvailable)
    }

    func testCommitBeforeCancellationCommits404Result() async throws {
        let fixture = makeControlledFixture()
        defer { fixture.cleanup() }
        let established = try await performControlledCheck(
            fixture: fixture,
            outcome: updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.4")),
            expectedRequestCount: 1
        )
        XCTAssertEqual(established, .updateAvailable)
        XCTAssertNotNil(fixture.checker.knownUpdate)

        let result = try await commitBeforeCancellation(fixture: fixture, outcome: updateOutcome(statusCode: 404), expectedRequestCount: 2)

        XCTAssertEqual(result, .releaseUnavailable)
        XCTAssertEqual(fixture.checker.lastCheckResult, .releaseUnavailable)
        XCTAssertNil(fixture.checker.knownUpdate)
    }

    func testCancellationBeforeCommitPrevents429StateWrite() async throws {
        let fixture = makeControlledFixture()
        defer { fixture.cleanup() }
        let outcome = updateOutcome(statusCode: 429, headers: ["Retry-After": "120"])

        try await cancelBeforeCommit(fixture: fixture, outcome: outcome, expectedRequestCount: 1)

        XCTAssertEqual(fixture.checker.lastCheckResult, .failure(.cancelled))
        let retry = try await performControlledCheck(
            fixture: fixture,
            outcome: updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.4")),
            expectedRequestCount: 2
        )
        XCTAssertEqual(retry, .updateAvailable)
    }

    func testCommitBeforeCancellationCommits429Result() async throws {
        let fixture = makeControlledFixture()
        defer { fixture.cleanup() }
        let retryAt = startDate.addingTimeInterval(120)
        let outcome = updateOutcome(statusCode: 429, headers: ["Retry-After": "120"])

        let result = try await commitBeforeCancellation(fixture: fixture, outcome: outcome, expectedRequestCount: 1)

        XCTAssertEqual(result, .rateLimited(retryAt: retryAt))
        XCTAssertEqual(fixture.checker.lastCheckResult, .rateLimited(retryAt: retryAt))
        let blocked = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        XCTAssertEqual(blocked, .rateLimited(retryAt: retryAt))
        XCTAssertEqual(fixture.fetcher.requestCount, 1)
    }

    func testCancelledOldCheckFinishingBeforeNewCheckDoesNotAffectFinalState() async throws {
        for (name, oldOutcome) in try overlappingOldOutcomes() {
            let fixture = makeControlledFixture()
            defer { fixture.cleanup() }
            let established = try await performControlledCheck(
                fixture: fixture,
                outcome: updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.4")),
                expectedRequestCount: 1
            )
            XCTAssertEqual(established, .updateAvailable, name)
            let knownBeforeOverlap = try XCTUnwrap(fixture.checker.knownUpdate, name)
            let storedDataBeforeOverlap = try XCTUnwrap(fixture.userDefaults.data(forKey: UpdateChecker.storageKey), name)

            let oldCheck = Task { await fixture.checker.performCheck(trigger: .manual) }
            try await waitForUpdateCheckerTestCondition { fixture.fetcher.requestCount == 2 }
            let oldSharedCheck = try XCTUnwrap(fixture.checker.inFlightSharedCheck)
            oldCheck.cancel()
            let oldResult = try await awaitUpdateCheckerTaskResult(oldCheck)
            XCTAssertEqual(oldResult, .failure(.cancelled), name)

            let newCheck = Task { await fixture.checker.performCheck(trigger: .manual) }
            try await waitForUpdateCheckerTestCondition { fixture.fetcher.requestCount == 3 }
            fixture.fetcher.finishNext(oldOutcome)
            try await waitForUpdateCheckerTestCondition { oldSharedCheck.isFinished }
            XCTAssertEqual(fixture.checker.lastCheckResult, .checking, name)
            XCTAssertEqual(fixture.checker.knownUpdate, knownBeforeOverlap, name)
            XCTAssertEqual(fixture.userDefaults.data(forKey: UpdateChecker.storageKey), storedDataBeforeOverlap, name)
            fixture.fetcher.finishNext(updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.5")))

            let newResult = try await awaitUpdateCheckerTaskResult(newCheck)
            XCTAssertEqual(newResult, .updateAvailable, name)
            try await assertNewCheckOwnsFinalState(fixture: fixture, name: name, expectedConfirmationRequestCount: 4)
        }
    }

    func testCancelledOldCheckFinishingAfterNewCheckDoesNotAffectFinalState() async throws {
        for (name, oldOutcome) in try overlappingOldOutcomes() {
            let fixture = makeControlledFixture()
            defer { fixture.cleanup() }
            let oldCheck = Task { await fixture.checker.performCheck(trigger: .manual) }
            try await waitForUpdateCheckerTestCondition { fixture.fetcher.requestCount == 1 }
            let oldSharedCheck = try XCTUnwrap(fixture.checker.inFlightSharedCheck)
            oldCheck.cancel()
            let oldResult = try await awaitUpdateCheckerTaskResult(oldCheck)
            XCTAssertEqual(oldResult, .failure(.cancelled), name)

            let newCheck = Task { await fixture.checker.performCheck(trigger: .manual) }
            try await waitForUpdateCheckerTestCondition { fixture.fetcher.requestCount == 2 }
            fixture.fetcher.finishLast(updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.5")))
            let newResult = try await awaitUpdateCheckerTaskResult(newCheck)
            XCTAssertEqual(newResult, .updateAvailable, name)

            fixture.fetcher.finishNext(oldOutcome)
            try await waitForUpdateCheckerTestCondition { oldSharedCheck.isFinished }
            try await assertNewCheckOwnsFinalState(fixture: fixture, name: name)
        }
    }

    func testAwaitTaskResultTimeoutCancelsOriginalTask() async throws {
        let fetcher = ControlledUpdateReleaseFetcher()
        let url = try XCTUnwrap(URL(string: "https://api.github.com/repos/xwaynedx/Eligo/releases/latest"))
        let task = Task { await fetcher.fetchLatestRelease(from: url) }
        try await waitForUpdateCheckerTestCondition { fetcher.requestCount == 1 }

        do {
            _ = try await awaitUpdateCheckerTaskResult(task, timeout: 0.01, failsOnTimeout: false)
            XCTFail("the first wait must time out so the original task can be cancelled")
        } catch UpdateCheckerTestTimeoutError.timedOut {}

        let outcome = try await awaitUpdateCheckerTaskResult(task)
        XCTAssertEqual(outcome, .transportFailure(.cancelled))
    }

    func testRetryAfterRateLimitIsHonoredPersistedAndLifted() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        _ = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")
        let known = try XCTUnwrap(fixture.checker.knownUpdate)
        fixture.fetcher.enqueue(updateOutcome(statusCode: 403, headers: ["Retry-After": "120"]))

        let limited = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        let retryAt = startDate.addingTimeInterval(120)
        XCTAssertEqual(limited, .rateLimited(retryAt: retryAt))
        XCTAssertEqual(fixture.checker.knownUpdate, known)
        XCTAssertEqual(fixture.fetcher.requestCount, 2)

        let blocked = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        XCTAssertEqual(blocked, .rateLimited(retryAt: retryAt))
        XCTAssertEqual(fixture.fetcher.requestCount, 2)

        let replacementFetcher = StubUpdateReleaseFetcher()
        let replacement = UpdateChecker(
            currentVersion: "0.3",
            now: { [clock = fixture.clock] in clock.now() },
            userDefaults: fixture.userDefaults,
            releaseFetcher: replacementFetcher
        )
        let blockedAfterRecreation = try await performUpdateCheckerCheck(on: replacement, trigger: .manual)
        XCTAssertEqual(blockedAfterRecreation, .rateLimited(retryAt: retryAt))
        XCTAssertEqual(replacementFetcher.requestCount, 0)

        fixture.clock.advance(by: 120)
        replacementFetcher.enqueue(updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.4")))
        let resumedAtExactExpiry = try await performUpdateCheckerCheck(on: replacement, trigger: .manual)
        XCTAssertEqual(resumedAtExactExpiry, .updateAvailable)
        XCTAssertEqual(replacementFetcher.requestCount, 1)
    }

    func testRetryAfterHTTPDateIsHonored() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        fixture.fetcher.enqueue(updateOutcome(
            statusCode: 403,
            headers: ["Retry-After": "Fri, 15 Jan 2027 08:02:00 GMT"]
        ))

        let result = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

        XCTAssertEqual(result, .rateLimited(retryAt: startDate.addingTimeInterval(120)))
    }

    func testRateLimitResetHeaderIsHonored() async throws {
        for statusCode in [403, 429] {
            let fixture = makeFixture()
            defer { fixture.cleanup() }
            let retryAt = startDate.addingTimeInterval(300)
            fixture.fetcher.enqueue(updateOutcome(
                statusCode: statusCode,
                headers: [
                    "X-RateLimit-Remaining": "0",
                    "X-RateLimit-Reset": String(Int(retryAt.timeIntervalSince1970))
                ]
            ))

            let result = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

            XCTAssertEqual(result, .rateLimited(retryAt: retryAt), "status \(statusCode)")
            XCTAssertNil(fixture.checker.knownUpdate, "status \(statusCode)")
        }
    }

    func testRateLimitWaitIsCappedAtTwentyFourHours() async throws {
        let cap = startDate.addingTimeInterval(UpdateChecker.maximumRateLimitInterval)
        let farReset = startDate.addingTimeInterval(30 * 24 * 60 * 60)
        let scenarios: [(String, UpdateReleaseFetchOutcome)] = [
            ("large Retry-After seconds", updateOutcome(statusCode: 429, headers: ["Retry-After": "999999999"])),
            ("far Retry-After date", updateOutcome(statusCode: 403, headers: ["Retry-After": "Thu, 15 Jan 2037 08:00:00 GMT"])),
            ("far X-RateLimit-Reset", updateOutcome(
                statusCode: 429,
                headers: [
                    "X-RateLimit-Remaining": "0",
                    "X-RateLimit-Reset": String(Int(farReset.timeIntervalSince1970))
                ]
            ))
        ]

        for (name, outcome) in scenarios {
            let fixture = makeFixture()
            defer { fixture.cleanup() }
            fixture.fetcher.enqueue(outcome)

            let result = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

            XCTAssertEqual(result, .rateLimited(retryAt: cap), name)
        }
    }

    func testStoredRateLimitIsCappedAtTwentyFourHoursAfterRecreation() async throws {
        let (userDefaults, cleanup) = makeIsolatedUserDefaults()
        defer { cleanup() }
        let farRateLimit = startDate.addingTimeInterval(30 * 24 * 60 * 60)
        let storedObject: [String: Any] = [
            "automaticChecksEnabled": false,
            "hasUserMadeAutomaticCheckChoice": false,
            "rateLimitUntil": farRateLimit.timeIntervalSinceReferenceDate
        ]
        userDefaults.set(try JSONSerialization.data(withJSONObject: storedObject), forKey: UpdateChecker.storageKey)
        let clock = UpdateCheckerTestClock(startDate)
        let fetcher = StubUpdateReleaseFetcher()
        let checker = UpdateChecker(
            currentVersion: "0.3",
            now: { clock.now() },
            userDefaults: userDefaults,
            releaseFetcher: fetcher
        )

        let result = try await performUpdateCheckerCheck(on: checker, trigger: .manual)

        XCTAssertEqual(result, .rateLimited(retryAt: startDate.addingTimeInterval(UpdateChecker.maximumRateLimitInterval)))
        XCTAssertEqual(fetcher.requestCount, 0)
    }

    func testManualRateLimitIsRewrittenWhenClockMovesBackward() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        fixture.fetcher.enqueue(updateOutcome(statusCode: 429, headers: ["Retry-After": "86400"]))
        let limited = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        XCTAssertEqual(limited, .rateLimited(retryAt: startDate.addingTimeInterval(24 * 60 * 60)))

        fixture.clock.advance(by: -48 * 60 * 60)
        let rewrittenRetryAt = startDate.addingTimeInterval(-24 * 60 * 60)
        let blocked = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        XCTAssertEqual(blocked, .rateLimited(retryAt: rewrittenRetryAt))
        XCTAssertEqual(fixture.fetcher.requestCount, 1)

        let storedData = try XCTUnwrap(fixture.userDefaults.data(forKey: UpdateChecker.storageKey))
        let storedObject = try XCTUnwrap(JSONSerialization.jsonObject(with: storedData) as? [String: Any])
        XCTAssertEqual(storedObject["rateLimitUntil"] as? Double, rewrittenRetryAt.timeIntervalSinceReferenceDate)

        fixture.clock.advance(by: 24 * 60 * 60)
        fixture.fetcher.enqueue(updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.4")))
        let resumed = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        XCTAssertEqual(resumed, .updateAvailable)
        XCTAssertEqual(fixture.fetcher.requestCount, 2)
    }

    func testAutomaticRateLimitAndLastAttemptAreRewrittenWhenClockMovesBackward() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        fixture.checker.setAutomaticChecksEnabled(true)
        fixture.fetcher.enqueue(updateOutcome(statusCode: 429, headers: ["Retry-After": "86400"]))
        let limited = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .automatic)
        XCTAssertEqual(limited, .rateLimited(retryAt: startDate.addingTimeInterval(24 * 60 * 60)))
        XCTAssertEqual(fixture.fetcher.requestCount, 1)

        fixture.clock.advance(by: -48 * 60 * 60)
        XCTAssertFalse(fixture.checker.shouldAutomaticallyCheckNow)
        let rewrittenNow = startDate.addingTimeInterval(-48 * 60 * 60)
        let rewrittenRetryAt = startDate.addingTimeInterval(-24 * 60 * 60)
        let storedData = try XCTUnwrap(fixture.userDefaults.data(forKey: UpdateChecker.storageKey))
        let storedObject = try XCTUnwrap(JSONSerialization.jsonObject(with: storedData) as? [String: Any])
        XCTAssertEqual(storedObject["rateLimitUntil"] as? Double, rewrittenRetryAt.timeIntervalSinceReferenceDate)
        XCTAssertEqual(storedObject["lastAutomaticCheckAttemptAt"] as? Double, rewrittenNow.timeIntervalSinceReferenceDate)

        fixture.clock.advance(by: 24 * 60 * 60)
        XCTAssertFalse(fixture.checker.shouldAutomaticallyCheckNow, "automatic checks still require time strictly later than the deadline")
        fixture.clock.advance(by: 0.1)
        XCTAssertTrue(fixture.checker.shouldAutomaticallyCheckNow)
        fixture.fetcher.enqueue(updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.4")))
        let resumed = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .automatic)
        XCTAssertEqual(resumed, .updateAvailable)
        XCTAssertEqual(fixture.fetcher.requestCount, 2)
    }

    func testClockRollbackReadAndCorrectionCanLiftLimitsEarlyAcceptedTradeoff() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        fixture.checker.setAutomaticChecksEnabled(true)
        fixture.fetcher.enqueue(updateOutcome(statusCode: 429, headers: ["Retry-After": "86400"]))
        let limited = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .automatic)
        XCTAssertEqual(limited, .rateLimited(retryAt: startDate.addingTimeInterval(24 * 60 * 60)))
        XCTAssertEqual(fixture.fetcher.requestCount, 1)

        fixture.clock.advance(by: -48 * 60 * 60)
        XCTAssertFalse(fixture.checker.shouldAutomaticallyCheckNow)
        fixture.clock.advance(by: 48 * 60 * 60 + 5)

        // Accepted trade-off: the read during the rollback already rewrote the persisted times, so correcting the clock does not restore the original deadlines.
        XCTAssertTrue(fixture.checker.shouldAutomaticallyCheckNow)
        fixture.fetcher.enqueue(updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.4")))
        let resumed = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .automatic)
        XCTAssertEqual(resumed, .updateAvailable)
        XCTAssertEqual(fixture.fetcher.requestCount, 2)
    }

    func test429WithoutWaitInformationUsesOneHour() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        fixture.fetcher.enqueue(updateOutcome(statusCode: 429))

        let result = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

        XCTAssertEqual(result, .rateLimited(retryAt: startDate.addingTimeInterval(3_600)))
        XCTAssertNil(fixture.checker.knownUpdate)
    }

    func testOrdinary403IsFailureAndDoesNotBlockLaterChecks() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        fixture.fetcher.enqueue(updateOutcome(statusCode: 403))

        let forbidden = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        XCTAssertEqual(forbidden, .failure(.unexpectedHTTPStatus(statusCode: 403)))

        let retry = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")
        XCTAssertEqual(retry, .updateAvailable)
        XCTAssertEqual(fixture.fetcher.requestCount, 2)
    }

    func testAutomaticChecksAreThrottledForTwentyFourHoursButManualChecksAreNot() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }

        XCTAssertFalse(fixture.checker.shouldAutomaticallyCheckNow)
        let disabled = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .automatic)
        XCTAssertEqual(disabled, .idle)
        XCTAssertEqual(fixture.fetcher.requestCount, 0)

        fixture.checker.setAutomaticChecksEnabled(true)
        XCTAssertTrue(fixture.checker.shouldAutomaticallyCheckNow)
        fixture.fetcher.enqueue(.transportFailure(.networkUnavailable))
        let first = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .automatic)
        XCTAssertEqual(first, .failure(.networkUnavailable))
        XCTAssertEqual(fixture.fetcher.requestCount, 1)
        XCTAssertFalse(fixture.checker.shouldAutomaticallyCheckNow)

        let persistedFetcher = StubUpdateReleaseFetcher()
        let reloaded = UpdateChecker(
            currentVersion: "0.3",
            now: { [clock = fixture.clock] in clock.now() },
            userDefaults: fixture.userDefaults,
            releaseFetcher: persistedFetcher
        )
        XCTAssertTrue(reloaded.automaticChecksEnabled)
        XCTAssertFalse(reloaded.shouldAutomaticallyCheckNow)

        _ = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")
        XCTAssertEqual(fixture.fetcher.requestCount, 2, "manual checks are not limited by the automatic interval")

        let throttled = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .automatic)
        XCTAssertEqual(throttled, .updateAvailable, "an automatic trigger that is not due leaves the prior result alone")
        XCTAssertEqual(fixture.fetcher.requestCount, 2)

        fixture.clock.advance(by: UpdateChecker.automaticCheckInterval)
        XCTAssertFalse(fixture.checker.shouldAutomaticallyCheckNow)
        fixture.clock.advance(by: 0.1)
        XCTAssertTrue(fixture.checker.shouldAutomaticallyCheckNow)
        fixture.fetcher.enqueue(updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.4")))
        let afterInterval = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .automatic)
        XCTAssertEqual(afterInterval, .updateAvailable)
        XCTAssertEqual(fixture.fetcher.requestCount, 3)
    }

    func testAutomaticCheckWaitsForRateLimitEvenAfterTwentyFourHours() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        fixture.checker.setAutomaticChecksEnabled(true)
        fixture.fetcher.enqueue(.transportFailure(.networkUnavailable))

        let first = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .automatic)
        XCTAssertEqual(first, .failure(.networkUnavailable))

        fixture.clock.advance(by: 23 * 60 * 60)
        fixture.fetcher.enqueue(updateOutcome(statusCode: 403, headers: ["Retry-After": "90000"]))
        let limited = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        let retryAt = startDate.addingTimeInterval(47 * 60 * 60)
        XCTAssertEqual(limited, .rateLimited(retryAt: retryAt))

        fixture.clock.advance(by: 60 * 60)
        fixture.clock.advance(by: 0.1)
        XCTAssertFalse(fixture.checker.shouldAutomaticallyCheckNow)
        fixture.clock.advance(by: 23 * 60 * 60 - 1)
        XCTAssertFalse(fixture.checker.shouldAutomaticallyCheckNow)
        fixture.clock.advance(by: 1)
        XCTAssertTrue(fixture.checker.shouldAutomaticallyCheckNow)
    }

    func testSuccessfulCheckAfterRateLimitRemovesStoredRateLimit() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        fixture.fetcher.enqueue(updateOutcome(statusCode: 429, headers: ["Retry-After": "120"]))
        let limited = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        XCTAssertEqual(limited, .rateLimited(retryAt: startDate.addingTimeInterval(120)))
        let storedLimitedData = try XCTUnwrap(fixture.userDefaults.data(forKey: UpdateChecker.storageKey))
        let storedLimitedObject = try XCTUnwrap(JSONSerialization.jsonObject(with: storedLimitedData) as? [String: Any])
        XCTAssertNotNil(storedLimitedObject["rateLimitUntil"])

        fixture.clock.advance(by: 120)
        fixture.fetcher.enqueue(updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.4")))
        let succeeded = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

        XCTAssertEqual(succeeded, .updateAvailable)
        let storedData = try XCTUnwrap(fixture.userDefaults.data(forKey: UpdateChecker.storageKey))
        let storedObject = try XCTUnwrap(JSONSerialization.jsonObject(with: storedData) as? [String: Any])
        XCTAssertNil(storedObject["rateLimitUntil"])
    }

    func testAutomaticEnabledAndUserChoicePersist() {
        let fixture = makeFixture()
        defer { fixture.cleanup() }

        XCTAssertFalse(fixture.checker.automaticChecksEnabled)
        XCTAssertFalse(fixture.checker.hasUserMadeAutomaticCheckChoice)
        fixture.checker.setAutomaticChecksEnabled(true)
        XCTAssertFalse(fixture.checker.hasUserMadeAutomaticCheckChoice, "The setter alone must not record a user choice")
        fixture.checker.markUserMadeAutomaticCheckChoice()

        let reloaded = UpdateChecker(
            currentVersion: "0.3",
            now: { [clock = fixture.clock] in clock.now() },
            userDefaults: fixture.userDefaults,
            releaseFetcher: StubUpdateReleaseFetcher()
        )
        XCTAssertTrue(reloaded.automaticChecksEnabled)
        XCTAssertTrue(reloaded.hasUserMadeAutomaticCheckChoice)
    }

    func testKnownUpdateRestoredAfterRecreation() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        _ = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")
        let known = try XCTUnwrap(fixture.checker.knownUpdate)

        let reloaded = UpdateChecker(
            currentVersion: "0.3",
            now: { [clock = fixture.clock] in clock.now() },
            userDefaults: fixture.userDefaults,
            releaseFetcher: StubUpdateReleaseFetcher()
        )

        XCTAssertEqual(reloaded.knownUpdate, known)
    }

    func testKnownUpdateIsClearedPersistentlyWhenCurrentVersionCatchesUp() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        _ = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")

        let caughtUp = UpdateChecker(
            currentVersion: "0.4",
            now: { [clock = fixture.clock] in clock.now() },
            userDefaults: fixture.userDefaults,
            releaseFetcher: StubUpdateReleaseFetcher()
        )
        XCTAssertNil(caughtUp.knownUpdate)

        let lowerAgain = UpdateChecker(
            currentVersion: "0.3",
            now: { [clock = fixture.clock] in clock.now() },
            userDefaults: fixture.userDefaults,
            releaseFetcher: StubUpdateReleaseFetcher()
        )
        XCTAssertNil(lowerAgain.knownUpdate, "the removal must be written back, not only applied in memory")
    }

    func testInvalidStoredReleasePageURLIsDiscarded() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        _ = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")
        let storedData = try XCTUnwrap(fixture.userDefaults.data(forKey: UpdateChecker.storageKey))
        var storedObject = try XCTUnwrap(JSONSerialization.jsonObject(with: storedData) as? [String: Any])
        var knownObject = try XCTUnwrap(storedObject["knownUpdate"] as? [String: Any])
        knownObject["releasePageURL"] = "https://github.com/xwaynedx/Eligo/releases/tag/v0.5"
        storedObject["knownUpdate"] = knownObject
        fixture.userDefaults.set(try JSONSerialization.data(withJSONObject: storedObject), forKey: UpdateChecker.storageKey)

        let reloaded = UpdateChecker(
            currentVersion: "0.3",
            now: { [clock = fixture.clock] in clock.now() },
            userDefaults: fixture.userDefaults,
            releaseFetcher: StubUpdateReleaseFetcher()
        )

        XCTAssertNil(reloaded.knownUpdate)
    }

    func testCorruptStoredKnownUpdateDropsOnlyThatRecord() async throws {
        let fixture = makeFixture()
        defer { fixture.cleanup() }
        _ = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")
        fixture.checker.setAutomaticChecksEnabled(true)
        fixture.checker.markUserMadeAutomaticCheckChoice()
        fixture.fetcher.enqueue(updateOutcome(statusCode: 403, headers: ["Retry-After": "120"]))
        let limited = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .automatic)
        let retryAt = startDate.addingTimeInterval(120)
        XCTAssertEqual(limited, .rateLimited(retryAt: retryAt))

        let storedData = try XCTUnwrap(fixture.userDefaults.data(forKey: UpdateChecker.storageKey))
        var storedObject = try XCTUnwrap(JSONSerialization.jsonObject(with: storedData) as? [String: Any])
        var knownObject = try XCTUnwrap(storedObject["knownUpdate"] as? [String: Any])
        knownObject["releasePageURL"] = "http://["
        storedObject["knownUpdate"] = knownObject
        fixture.userDefaults.set(try JSONSerialization.data(withJSONObject: storedObject), forKey: UpdateChecker.storageKey)

        let replacementFetcher = StubUpdateReleaseFetcher()
        let reloaded = UpdateChecker(
            currentVersion: "0.3",
            now: { [clock = fixture.clock] in clock.now() },
            userDefaults: fixture.userDefaults,
            releaseFetcher: replacementFetcher
        )

        XCTAssertNil(reloaded.knownUpdate)
        XCTAssertTrue(reloaded.automaticChecksEnabled)
        XCTAssertTrue(reloaded.hasUserMadeAutomaticCheckChoice)
        let blocked = try await performUpdateCheckerCheck(on: reloaded, trigger: .manual)
        XCTAssertEqual(blocked, .rateLimited(retryAt: retryAt))
        XCTAssertEqual(replacementFetcher.requestCount, 0)

        let rewrittenData = try XCTUnwrap(fixture.userDefaults.data(forKey: UpdateChecker.storageKey))
        let rewrittenObject = try XCTUnwrap(JSONSerialization.jsonObject(with: rewrittenData) as? [String: Any])
        XCTAssertNil(rewrittenObject["knownUpdate"])
        XCTAssertEqual(rewrittenObject["automaticChecksEnabled"] as? Bool, true)
        XCTAssertEqual(rewrittenObject["hasUserMadeAutomaticCheckChoice"] as? Bool, true)
        XCTAssertEqual(rewrittenObject["lastAutomaticCheckAttemptAt"] as? Double, startDate.timeIntervalSinceReferenceDate)
        XCTAssertEqual(rewrittenObject["rateLimitUntil"] as? Double, retryAt.timeIntervalSinceReferenceDate)

        fixture.clock.advance(by: 120)
        XCTAssertFalse(reloaded.shouldAutomaticallyCheckNow, "the last automatic attempt must survive the corrupt known-update record")
    }

    func testFutureStoredLastAutomaticAttemptIsRewrittenAndPersistedAfterRecreation() throws {
        let (userDefaults, cleanup) = makeIsolatedUserDefaults()
        defer { cleanup() }
        let futureAttempt = startDate.addingTimeInterval(60)
        let storedObject: [String: Any] = [
            "automaticChecksEnabled": true,
            "hasUserMadeAutomaticCheckChoice": false,
            "lastAutomaticCheckAttemptAt": futureAttempt.timeIntervalSinceReferenceDate
        ]
        userDefaults.set(try JSONSerialization.data(withJSONObject: storedObject), forKey: UpdateChecker.storageKey)
        let clock = UpdateCheckerTestClock(startDate)

        _ = UpdateChecker(
            currentVersion: "0.3",
            now: { clock.now() },
            userDefaults: userDefaults,
            releaseFetcher: StubUpdateReleaseFetcher()
        )

        let rewrittenData = try XCTUnwrap(userDefaults.data(forKey: UpdateChecker.storageKey))
        let rewrittenObject = try XCTUnwrap(JSONSerialization.jsonObject(with: rewrittenData) as? [String: Any])
        XCTAssertEqual(rewrittenObject["lastAutomaticCheckAttemptAt"] as? Double, startDate.timeIntervalSinceReferenceDate)
    }

    func testUnreadablePersistedStateIsTreatedAsAbsent() {
        for value in [Data("not json".utf8) as Any, "not data", 42] {
            let (userDefaults, cleanup) = makeIsolatedUserDefaults()
            defer { cleanup() }
            userDefaults.set(value, forKey: UpdateChecker.storageKey)
            let clock = UpdateCheckerTestClock(startDate)

            let checker = UpdateChecker(
                currentVersion: "0.3",
                now: { clock.now() },
                userDefaults: userDefaults,
                releaseFetcher: StubUpdateReleaseFetcher()
            )

            XCTAssertFalse(checker.automaticChecksEnabled)
            XCTAssertFalse(checker.hasUserMadeAutomaticCheckChoice)
            XCTAssertFalse(checker.shouldAutomaticallyCheckNow)
            XCTAssertNil(checker.knownUpdate)
            XCTAssertEqual(checker.lastCheckResult, .idle)
        }
    }

    func testTwoPartTagRestoresExactOriginalTagAndDisplayText() async throws {
        let fixture = makeFixture(currentVersion: "0.2")
        defer { fixture.cleanup() }
        _ = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.3")

        let reloaded = UpdateChecker(
            currentVersion: "0.2",
            now: { [clock = fixture.clock] in clock.now() },
            userDefaults: fixture.userDefaults,
            releaseFetcher: StubUpdateReleaseFetcher()
        )

        let restored = try XCTUnwrap(reloaded.knownUpdate)
        XCTAssertEqual(restored.tag, "v0.3")
        XCTAssertEqual(restored.releasePageURL.absoluteString, "https://github.com/xwaynedx/Eligo/releases/tag/v0.3")
        XCTAssertEqual(restored.displayVersion, "0.3")
    }

    func testProductionReleaseAddressIsFixedAndUsedByDefault() async throws {
        XCTAssertEqual(
            UpdateChecker.productionReleaseURL.absoluteString,
            "https://api.github.com/repos/xwaynedx/Eligo/releases/latest"
        )
        let fixture = makeFixture()
        defer { fixture.cleanup() }

        _ = try await establishKnownUpdate(on: fixture.checker, fetcher: fixture.fetcher, tag: "v0.4")

        XCTAssertEqual(fixture.fetcher.urls, [UpdateChecker.productionReleaseURL])
    }

    private func overlappingOldOutcomes() throws -> [(String, UpdateReleaseFetchOutcome)] {
        [
            ("old 200", updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.9"))),
            ("old 404", updateOutcome(statusCode: 404)),
            ("old 429", updateOutcome(statusCode: 429, headers: ["Retry-After": "120"]))
        ]
    }

    @MainActor
    private func assertNewCheckOwnsFinalState(
        fixture: ControlledUpdateCheckerFixture,
        name: String,
        expectedConfirmationRequestCount: Int = 3
    ) async throws {
        XCTAssertEqual(fixture.checker.lastCheckResult, .updateAvailable, name)
        XCTAssertEqual(fixture.checker.knownUpdate?.tag, "v0.5", name)
        let storedData = try XCTUnwrap(fixture.userDefaults.data(forKey: UpdateChecker.storageKey), name)
        let storedObject = try XCTUnwrap(JSONSerialization.jsonObject(with: storedData) as? [String: Any], name)
        XCTAssertNil(storedObject["rateLimitUntil"], name)

        let confirmation = try await performControlledCheck(
            fixture: fixture,
            outcome: updateOutcome(statusCode: 200, body: try validReleaseBody(tag: "v0.5")),
            expectedRequestCount: expectedConfirmationRequestCount
        )
        XCTAssertEqual(confirmation, .updateAvailable, name)
    }

    @MainActor
    private func makeControlledFixture() -> ControlledUpdateCheckerFixture {
        let (userDefaults, cleanup) = makeIsolatedUserDefaults()
        let clock = UpdateCheckerTestClock(startDate)
        let commitGate = UpdateCheckerCommitGate()
        let fetcher = ControlledUpdateReleaseFetcher(respondsToCancellation: false)
        let checker = UpdateChecker(
            currentVersion: "0.3",
            now: { commitGate.now(using: clock) },
            userDefaults: userDefaults,
            releaseFetcher: fetcher
        )
        return ControlledUpdateCheckerFixture(
            checker: checker,
            fetcher: fetcher,
            clock: clock,
            commitGate: commitGate,
            userDefaults: userDefaults,
            cleanup: cleanup
        )
    }

    @MainActor
    private func performControlledCheck(
        fixture: ControlledUpdateCheckerFixture,
        outcome: UpdateReleaseFetchOutcome,
        expectedRequestCount: Int
    ) async throws -> UpdateCheckResult {
        let check = Task { await fixture.checker.performCheck(trigger: .manual) }
        try await waitForUpdateCheckerTestCondition { fixture.fetcher.requestCount == expectedRequestCount }
        fixture.fetcher.finishAll(outcome)
        return try await awaitUpdateCheckerTaskResult(check)
    }

    @MainActor
    private func cancelBeforeCommit(
        fixture: ControlledUpdateCheckerFixture,
        outcome: UpdateReleaseFetchOutcome,
        expectedRequestCount: Int
    ) async throws {
        let check = Task { await fixture.checker.performCheck(trigger: .manual) }
        try await waitForUpdateCheckerTestCondition { fixture.fetcher.requestCount == expectedRequestCount }
        let sharedCheck = try XCTUnwrap(fixture.checker.inFlightSharedCheck)
        check.cancel()
        let cancelled = try await awaitUpdateCheckerTaskResult(check)
        XCTAssertEqual(cancelled, .failure(.cancelled))
        XCTAssertEqual(fixture.checker.lastCheckResult, .failure(.cancelled))
        XCTAssertNil(fixture.checker.inFlightSharedCheck)

        fixture.fetcher.finishAll(outcome)
        try await waitForUpdateCheckerTestCondition { sharedCheck.isFinished }
    }

    @MainActor
    private func commitBeforeCancellation(
        fixture: ControlledUpdateCheckerFixture,
        outcome: UpdateReleaseFetchOutcome,
        expectedRequestCount: Int
    ) async throws -> UpdateCheckResult {
        let check = Task { await fixture.checker.performCheck(trigger: .manual) }
        try await waitForUpdateCheckerTestCondition { fixture.fetcher.requestCount == expectedRequestCount }
        fixture.commitGate.arm()
        fixture.fetcher.finishAll(outcome)
        let commitGate = fixture.commitGate
        let canceller = Task.detached {
            guard commitGate.waitForEntry() else { return }
            check.cancel()
            commitGate.releaseCommit()
        }
        let result = try await awaitUpdateCheckerTaskResult(check)
        try await awaitUpdateCheckerTaskResult(canceller)
        return result
    }

    private func invalidReleasePageShapeExamples(tag: String) -> [(String, String)] {
        [
            ("fullwidth g in host", "https://ｇithub.com/xwaynedx/Eligo/releases/tag/\(tag)"),
            ("Chinese full stop in host", "https://github。com/xwaynedx/Eligo/releases/tag/\(tag)"),
            ("different owner", "https://github.com/other/Eligo/releases/tag/\(tag)"),
            ("different repository", "https://github.com/xwaynedx/Other/releases/tag/\(tag)"),
            ("empty port", "https://github.com:/xwaynedx/Eligo/releases/tag/\(tag)"),
            ("numeric port", "https://github.com:443/xwaynedx/Eligo/releases/tag/\(tag)"),
            ("out-of-range port", "https://github.com:99999/xwaynedx/Eligo/releases/tag/\(tag)"),
            ("user information", "https://user@github.com/xwaynedx/Eligo/releases/tag/\(tag)"),
            ("encoded host", "https://%67ithub.com/xwaynedx/Eligo/releases/tag/\(tag)"),
            ("uppercase scheme", "HTTPS://github.com/xwaynedx/Eligo/releases/tag/\(tag)"),
            ("uppercase host", "https://GITHUB.com/xwaynedx/Eligo/releases/tag/\(tag)"),
            ("uppercase releases/tag", "https://github.com/xwaynedx/Eligo/RELEASES/TAG/\(tag)"),
            ("encoded slash in releases/tag", "https://github.com/xwaynedx/Eligo/releases%2Ftag/\(tag)"),
            ("extra path segment", "https://github.com/xwaynedx/Eligo/releases/tag/\(tag)/extra"),
            ("double slash", "https://github.com/xwaynedx/Eligo//releases/tag/\(tag)"),
            ("trailing slash", "https://github.com/xwaynedx/Eligo/releases/tag/\(tag)/"),
            ("query", "https://github.com/xwaynedx/Eligo/releases/tag/\(tag)?x=1"),
            ("fragment", "https://github.com/xwaynedx/Eligo/releases/tag/\(tag)#x"),
            ("encoded owner", "https://github.com/xwayned%78/Eligo/releases/tag/\(tag)"),
            ("encoded repository", "https://github.com/xwaynedx/Elig%6F/releases/tag/\(tag)"),
            ("encoded tag", "https://github.com/xwaynedx/Eligo/releases/tag/v0.%34"),
            ("different tag", "https://github.com/xwaynedx/Eligo/releases/tag/\(tag)-other"),
            ("not https", "http://github.com/xwaynedx/Eligo/releases/tag/\(tag)"),
            ("not github.com", "https://example.com/xwaynedx/Eligo/releases/tag/\(tag)")
        ]
    }

    @MainActor
    private func makeFixture(currentVersion: String = "0.3") -> UpdateCheckerFixture {
        let (userDefaults, cleanup) = makeIsolatedUserDefaults()
        let clock = UpdateCheckerTestClock(startDate)
        let fetcher = StubUpdateReleaseFetcher()
        let checker = UpdateChecker(
            currentVersion: currentVersion,
            now: { clock.now() },
            userDefaults: userDefaults,
            releaseFetcher: fetcher
        )
        return UpdateCheckerFixture(
            checker: checker,
            fetcher: fetcher,
            clock: clock,
            userDefaults: userDefaults,
            cleanup: cleanup
        )
    }

    @MainActor
    private func establishKnownUpdate(
        on checker: UpdateChecker,
        fetcher: StubUpdateReleaseFetcher,
        tag: String
    ) async throws -> UpdateCheckResult {
        fetcher.enqueue(updateOutcome(statusCode: 200, body: try validReleaseBody(tag: tag)))
        return try await performUpdateCheckerCheck(on: checker, trigger: .manual)
    }
}

private struct ControlledUpdateCheckerFixture {
    let checker: UpdateChecker
    let fetcher: ControlledUpdateReleaseFetcher
    let clock: UpdateCheckerTestClock
    let commitGate: UpdateCheckerCommitGate
    let userDefaults: UserDefaults
    let cleanup: () -> Void
}

private struct UpdateCheckerFixture {
    let checker: UpdateChecker
    let fetcher: StubUpdateReleaseFetcher
    let clock: UpdateCheckerTestClock
    let userDefaults: UserDefaults
    let cleanup: () -> Void
}
