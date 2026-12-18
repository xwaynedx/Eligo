import Foundation
import XCTest
@testable import Eligo

@MainActor
final class UpdateCheckerRequestTests: XCTestCase {
    func testRealNetworkingSendsExpectedMethodPathAndHeaders() async throws {
        let server = LoopbackHTTPTestServer { _, _ in
            LoopbackHTTPResponse(body: validLoopbackReleaseBody())
        }
        try server.start()
        defer { server.stop() }
        let fixture = try makeRealUpdateChecker(server: server)
        defer { fixture.cleanup() }

        let result = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

        XCTAssertEqual(result, .updateAvailable)
        XCTAssertEqual(server.requestCount, 1)
        let request = try XCTUnwrap(server.requests.first)
        print("--- UPDATE CHECK REQUEST HEAD ---")
        print(request.rawHead)
        print("--- END UPDATE CHECK REQUEST HEAD ---")

        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.target, "/repos/xwaynedx/Eligo/releases/latest")
        XCTAssertEqual(request.value(forHeader: "Accept"), "application/vnd.github+json")
        XCTAssertEqual(request.value(forHeader: "User-Agent"), "Eligo")
        XCTAssertEqual(request.value(forHeader: "Accept-Language"), "en")
        XCTAssertNil(request.value(forHeader: "Cookie"))
        XCTAssertNil(request.value(forHeader: "Authorization"))
        XCTAssertNil(request.value(forHeader: "Proxy-Authorization"))
    }

    func testRealNetworkingDoesNotSendCookiesBackToLaterRequests() async throws {
        let server = LoopbackHTTPTestServer { _, _ in
            LoopbackHTTPResponse(
                headers: [LoopbackHTTPHeader(name: "Set-Cookie", value: "session=secret; Path=/; HttpOnly")],
                body: validLoopbackReleaseBody()
            )
        }
        try server.start()
        defer { server.stop() }
        let fixture = try makeRealUpdateChecker(server: server)
        defer { fixture.cleanup() }

        _ = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        _ = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

        XCTAssertEqual(server.requestCount, 2)
        for request in server.requests {
            XCTAssertNil(request.value(forHeader: "Cookie"))
        }
    }

    func testRealNetworkingDoesNotRetryWithCredentials() async throws {
        let server = LoopbackHTTPTestServer { _, _ in
            LoopbackHTTPResponse(
                statusCode: 401,
                reason: "Unauthorized",
                headers: [LoopbackHTTPHeader(name: "WWW-Authenticate", value: "Basic realm=\"eligo-test\"")]
            )
        }
        try server.start()
        defer { server.stop() }
        let fixture = try makeRealUpdateChecker(server: server)
        defer { fixture.cleanup() }

        let result = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

        guard case .failure = result else {
            XCTFail("authentication-required response must be a failure, got \(result)")
            return
        }
        XCTAssertEqual(server.requestCount, 1)
        let request = try XCTUnwrap(server.requests.first)
        XCTAssertNil(request.value(forHeader: "Authorization"))
        XCTAssertNil(request.value(forHeader: "Proxy-Authorization"))
    }

    func testRealNetworkingDoesNotUseCacheOrConditionalRequests() async throws {
        let server = LoopbackHTTPTestServer { _, _ in
            LoopbackHTTPResponse(
                headers: [
                    LoopbackHTTPHeader(name: "Cache-Control", value: "public, max-age=3600"),
                    LoopbackHTTPHeader(name: "ETag", value: "\"cached-release\""),
                    LoopbackHTTPHeader(name: "Last-Modified", value: "Sun, 06 Dec 2026 00:00:00 GMT")
                ],
                body: validLoopbackReleaseBody()
            )
        }
        try server.start()
        defer { server.stop() }
        let fixture = try makeRealUpdateChecker(server: server)
        defer { fixture.cleanup() }

        _ = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        _ = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

        XCTAssertEqual(server.requestCount, 2)
        let second = try XCTUnwrap(server.requests.dropFirst().first)
        XCTAssertNil(second.value(forHeader: "If-None-Match"))
        XCTAssertNil(second.value(forHeader: "If-Modified-Since"))
    }

    func testRealNetworkingDoesNotFollowRedirects() async throws {
        let target = LoopbackHTTPTestServer { _, _ in
            LoopbackHTTPResponse(body: validLoopbackReleaseBody())
        }
        try target.start()
        defer { target.stop() }
        let targetURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(target.port)/redirect-target"))
        let source = LoopbackHTTPTestServer { _, _ in
            LoopbackHTTPResponse(
                statusCode: 302,
                reason: "Found",
                headers: [LoopbackHTTPHeader(name: "Location", value: targetURL.absoluteString)]
            )
        }
        try source.start()
        defer { source.stop() }
        let fixture = try makeRealUpdateChecker(server: source)
        defer { fixture.cleanup() }

        let result = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

        guard case .failure = result else {
            XCTFail("redirect response must be a failure, got \(result)")
            return
        }
        XCTAssertEqual(source.requestCount, 1)
        XCTAssertEqual(target.requestCount, 0)
    }

    func testRealNetworkingSendsExactlyOneRequestForOneCheck() async throws {
        let server = LoopbackHTTPTestServer { _, _ in
            LoopbackHTTPResponse(body: validLoopbackReleaseBody())
        }
        try server.start()
        defer { server.stop() }
        let fixture = try makeRealUpdateChecker(server: server)
        defer { fixture.cleanup() }

        let result = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)

        XCTAssertEqual(result, .updateAvailable)
        XCTAssertEqual(server.requestCount, 1)
    }

    func testRealNetworkingConcurrentTriggersSendExactlyOneRequest() async throws {
        let responseGate = LoopbackHTTPResponseGate()
        defer { responseGate.open() }
        let server = LoopbackHTTPTestServer { _, _ in
            LoopbackHTTPResponse(body: validLoopbackReleaseBody(), gate: responseGate)
        }
        try server.start()
        defer { server.stop() }
        let fixture = try makeRealUpdateChecker(server: server)
        defer { fixture.cleanup() }

        let first = Task { await fixture.checker.performCheck(trigger: .manual) }
        try await waitForUpdateCheckerTestCondition { server.requestCount == 1 }
        let second = Task { await fixture.checker.performCheck(trigger: .manual) }
        let third = Task { await fixture.checker.performCheck(trigger: .manual) }
        try await waitForUpdateCheckerTestCondition { fixture.checker.inFlightCheckWaiterCount == 3 }
        XCTAssertEqual(server.requestCount, 1)
        responseGate.open()

        let firstResult = try await awaitUpdateCheckerTaskResult(first)
        let secondResult = try await awaitUpdateCheckerTaskResult(second)
        let thirdResult = try await awaitUpdateCheckerTaskResult(third)

        XCTAssertEqual([firstResult, secondResult, thirdResult], [.updateAvailable, .updateAvailable, .updateAvailable])
        XCTAssertEqual(server.requestCount, 1)
    }

    func testRealNetworkingCancellingJoinedAutomaticCheckDoesNotCancelSharedRequest() async throws {
        let responseGate = LoopbackHTTPResponseGate()
        defer { responseGate.open() }
        let server = LoopbackHTTPTestServer { _, _ in
            LoopbackHTTPResponse(body: validLoopbackReleaseBody(), gate: responseGate)
        }
        try server.start()
        defer { server.stop() }
        let fixture = try makeRealUpdateChecker(server: server)
        defer { fixture.cleanup() }
        fixture.checker.setAutomaticChecksEnabled(true)

        let manual = Task { await fixture.checker.performCheck(trigger: .manual) }
        try await waitForUpdateCheckerTestCondition { server.requestCount == 1 }
        let automatic = Task { await fixture.checker.performCheck(trigger: .automatic) }
        try await waitForUpdateCheckerTestCondition { fixture.checker.inFlightCheckWaiterCount == 2 }

        automatic.cancel()
        let automaticResult = try await awaitUpdateCheckerTaskResult(automatic)
        XCTAssertEqual(automaticResult, .failure(.cancelled))
        XCTAssertEqual(fixture.checker.lastCheckResult, .checking)
        responseGate.open()

        let manualResult = try await awaitUpdateCheckerTaskResult(manual)
        XCTAssertEqual(manualResult, .updateAvailable)
        XCTAssertEqual(server.requestCount, 1)
        XCTAssertEqual(fixture.checker.lastCheckResult, .updateAvailable)
        XCTAssertEqual(fixture.checker.knownUpdate?.tag, "v0.4")
    }

    func testRealNetworkingCancellingFirstCheckDoesNotCancelJoinedWaiter() async throws {
        let responseGate = LoopbackHTTPResponseGate()
        defer { responseGate.open() }
        let server = LoopbackHTTPTestServer { _, _ in
            LoopbackHTTPResponse(body: validLoopbackReleaseBody(), gate: responseGate)
        }
        try server.start()
        defer { server.stop() }
        let fixture = try makeRealUpdateChecker(server: server)
        defer { fixture.cleanup() }
        fixture.checker.setAutomaticChecksEnabled(true)

        let manual = Task { await fixture.checker.performCheck(trigger: .manual) }
        try await waitForUpdateCheckerTestCondition { server.requestCount == 1 }
        let automatic = Task { await fixture.checker.performCheck(trigger: .automatic) }
        try await waitForUpdateCheckerTestCondition { fixture.checker.inFlightCheckWaiterCount == 2 }

        manual.cancel()
        let manualResult = try await awaitUpdateCheckerTaskResult(manual)
        XCTAssertEqual(manualResult, .failure(.cancelled))
        XCTAssertEqual(fixture.checker.lastCheckResult, .checking)
        responseGate.open()

        let automaticResult = try await awaitUpdateCheckerTaskResult(automatic)
        XCTAssertEqual(automaticResult, .updateAvailable)
        XCTAssertEqual(server.requestCount, 1)
        XCTAssertEqual(fixture.checker.lastCheckResult, .updateAvailable)
        XCTAssertEqual(fixture.checker.knownUpdate?.tag, "v0.4")
    }

    func testRealNetworkingCancellingAllWaitersCancelsSharedCheckAndAllowsNewRequest() async throws {
        let responseGate = LoopbackHTTPResponseGate()
        defer { responseGate.open() }
        let server = LoopbackHTTPTestServer { _, ordinal in
            LoopbackHTTPResponse(
                body: validLoopbackReleaseBody(),
                gate: ordinal == 1 ? responseGate : nil
            )
        }
        try server.start()
        defer { server.stop() }
        let fixture = try makeRealUpdateChecker(server: server)
        defer { fixture.cleanup() }
        fixture.checker.setAutomaticChecksEnabled(true)

        let manual = Task { await fixture.checker.performCheck(trigger: .manual) }
        try await waitForUpdateCheckerTestCondition { server.requestCount == 1 }
        let automatic = Task { await fixture.checker.performCheck(trigger: .automatic) }
        try await waitForUpdateCheckerTestCondition { fixture.checker.inFlightCheckWaiterCount == 2 }

        manual.cancel()
        automatic.cancel()
        let manualResult = try await awaitUpdateCheckerTaskResult(manual)
        let automaticResult = try await awaitUpdateCheckerTaskResult(automatic)
        XCTAssertEqual(manualResult, .failure(.cancelled))
        XCTAssertEqual(automaticResult, .failure(.cancelled))

        XCTAssertEqual(fixture.checker.lastCheckResult, .failure(.cancelled))
        XCTAssertNil(fixture.checker.inFlightSharedCheck)

        let retry = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        XCTAssertEqual(retry, .updateAvailable)
        XCTAssertEqual(server.requestCount, 2)
    }

    func testRealNetworkingConnectionCloseWithoutResponseFinishesCheck() async throws {
        let server = LoopbackHTTPTestServer { _, ordinal in
            if ordinal == 1 {
                return LoopbackHTTPResponse(closesWithoutResponse: true)
            }
            return LoopbackHTTPResponse(body: validLoopbackReleaseBody())
        }
        try server.start()
        defer { server.stop() }
        let fixture = try makeRealUpdateChecker(server: server, timeoutInterval: 1)
        defer { fixture.cleanup() }

        let check = Task { await fixture.checker.performCheck(trigger: .manual) }
        let result = try await awaitUpdateCheckerTaskResult(check, timeout: 3)

        print("--- UPDATE CHECK DISCONNECT REQUEST COUNT ---")
        print(server.requestCount)
        print("--- END UPDATE CHECK DISCONNECT REQUEST COUNT ---")
        print("disconnect check result: \(result)")
        XCTAssertNotEqual(fixture.checker.lastCheckResult, .checking)
        switch server.requestCount {
        case 2:
            XCTAssertEqual(result, .updateAvailable)
        case 1:
            guard case .failure = result else {
                XCTFail("single-request disconnect must be a failure, got \(result)")
                return
            }
        default:
            XCTFail("disconnect must produce one or two requests, got \(server.requestCount)")
        }
    }

    func testRealNetworkingTimeoutConfigurationIsTenSeconds() {
        let fetcher = GitHubReleaseFetcher()

        XCTAssertEqual(fetcher.configuredRequestTimeout, 10)
        XCTAssertEqual(fetcher.configuredResourceTimeout, 10)
    }

    func testRealNetworkingCancellationLeavesCheckingAndAllowsANewRequest() async throws {
        let responseGate = LoopbackHTTPResponseGate()
        defer { responseGate.open() }
        let server = LoopbackHTTPTestServer { _, ordinal in
            LoopbackHTTPResponse(
                body: validLoopbackReleaseBody(),
                gate: ordinal == 1 ? responseGate : nil
            )
        }
        try server.start()
        defer { server.stop() }
        let fixture = try makeRealUpdateChecker(server: server)
        defer { fixture.cleanup() }

        let first = Task { await fixture.checker.performCheck(trigger: .manual) }
        try await waitForUpdateCheckerTestCondition { server.requestCount == 1 }
        XCTAssertEqual(fixture.checker.lastCheckResult, .checking)

        first.cancel()
        let cancelled = try await awaitUpdateCheckerTaskResult(first)
        XCTAssertEqual(cancelled, .failure(.cancelled))
        XCTAssertEqual(fixture.checker.lastCheckResult, .failure(.cancelled))
        XCTAssertNil(fixture.checker.inFlightSharedCheck)

        let retry = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        XCTAssertEqual(retry, .updateAvailable)
        XCTAssertEqual(server.requestCount, 2)
    }

    func testRealNetworkingTimeoutLeavesCheckingAndAllowsANewRequest() async throws {
        let responseGate = LoopbackHTTPResponseGate()
        defer { responseGate.open() }
        let server = LoopbackHTTPTestServer { _, _ in
            LoopbackHTTPResponse(body: validLoopbackReleaseBody(), gate: responseGate)
        }
        try server.start()
        defer { server.stop() }
        let fixture = try makeRealUpdateChecker(server: server, timeoutInterval: 0.2)
        defer { fixture.cleanup() }

        let timedOut = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        XCTAssertEqual(timedOut, .failure(.timeout))
        XCTAssertEqual(fixture.checker.lastCheckResult, .failure(.timeout))

        let retry = try await performUpdateCheckerCheck(on: fixture.checker, trigger: .manual)
        XCTAssertEqual(retry, .failure(.timeout))
        XCTAssertEqual(server.requestCount, 2)
    }

    @MainActor
    private func makeRealUpdateChecker(
        server: LoopbackHTTPTestServer,
        timeoutInterval: TimeInterval = 10
    ) throws -> RealUpdateCheckerFixture {
        let (userDefaults, cleanup) = makeIsolatedUserDefaults()
        let releaseURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)/repos/xwaynedx/Eligo/releases/latest"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let checker = UpdateChecker(
            currentVersion: "0.3",
            now: { now },
            userDefaults: userDefaults,
            releaseURL: releaseURL,
            releaseFetcher: GitHubReleaseFetcher(timeoutInterval: timeoutInterval)
        )
        return RealUpdateCheckerFixture(checker: checker, userDefaults: userDefaults, cleanup: cleanup)
    }
}

private struct RealUpdateCheckerFixture {
    let checker: UpdateChecker
    let userDefaults: UserDefaults
    let cleanup: () -> Void
}

private func validLoopbackReleaseBody(tag: String = "v0.4") -> Data {
    try! validReleaseBody(tag: tag)
}
