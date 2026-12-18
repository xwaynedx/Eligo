import Foundation
import XCTest
@testable import Eligo

final class UpdateCheckerTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ current: Date) {
        self.current = current
    }

    func now() -> Date {
        lock.withLock { current }
    }

    func advance(by interval: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(interval) }
    }
}

final class UpdateCheckerCommitGate: @unchecked Sendable {
    private static let waitTimeout: TimeInterval = 2

    private let lock = NSLock()
    private let entrySemaphore = DispatchSemaphore(value: 0)
    private let releaseSemaphore = DispatchSemaphore(value: 0)
    private var armed = false
    private var entered = false

    func arm() {
        lock.withLock { armed = true }
    }

    func now(
        using clock: UpdateCheckerTestClock,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> Date {
        let shouldWait = lock.withLock { () -> Bool in
            guard armed, !entered else { return false }
            entered = true
            return true
        }
        if shouldWait {
            entrySemaphore.signal()
            if releaseSemaphore.wait(timeout: .now() + Self.waitTimeout) == .timedOut {
                XCTFail("timed out waiting for update checker commit gate release", file: file, line: line)
            }
        }
        return clock.now()
    }

    @discardableResult
    func waitForEntry(
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> Bool {
        guard entrySemaphore.wait(timeout: .now() + Self.waitTimeout) != .timedOut else {
            XCTFail("timed out waiting for update checker commit gate entry", file: file, line: line)
            return false
        }
        return true
    }

    func releaseCommit() {
        releaseSemaphore.signal()
    }
}

final class StubUpdateReleaseFetcher: UpdateReleaseFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var outcomes: [UpdateReleaseFetchOutcome]
    private var requestedURLs: [URL] = []

    init(outcomes: [UpdateReleaseFetchOutcome] = []) {
        self.outcomes = outcomes
    }

    var requestCount: Int {
        lock.withLock { requestedURLs.count }
    }

    var urls: [URL] {
        lock.withLock { requestedURLs }
    }

    func enqueue(_ outcome: UpdateReleaseFetchOutcome) {
        lock.withLock { outcomes.append(outcome) }
    }

    func fetchLatestRelease(from url: URL) async -> UpdateReleaseFetchOutcome {
        lock.withLock {
            requestedURLs.append(url)
            if outcomes.isEmpty { return .transportFailure(.invalidResponse) }
            return outcomes.removeFirst()
        }
    }
}

final class ControlledUpdateReleaseFetcher: UpdateReleaseFetching, @unchecked Sendable {
    private enum RequestState {
        case unregistered
        case registered(CheckedContinuation<UpdateReleaseFetchOutcome, Never>)
        case completedBeforeRegistration(UpdateReleaseFetchOutcome)
        case cancelledBeforeRegistration
    }

    private let lock = NSLock()
    private let respondsToCancellation: Bool
    private var states: [UUID: RequestState] = [:]
    private var requestOrder: [UUID] = []
    private var storedRequestCount = 0

    init(respondsToCancellation: Bool = true) {
        self.respondsToCancellation = respondsToCancellation
    }

    var requestCount: Int {
        lock.withLock { storedRequestCount }
    }

    func fetchLatestRelease(from url: URL) async -> UpdateReleaseFetchOutcome {
        let id = UUID()
        lock.withLock {
            states[id] = .unregistered
            requestOrder.append(id)
        }
        if respondsToCancellation {
            return await withTaskCancellationHandler {
                await waitForOutcome(id: id)
            } onCancel: {
                cancel(id)
            }
        }
        return await waitForOutcome(id: id)
    }

    private func waitForOutcome(id: UUID) async -> UpdateReleaseFetchOutcome {
        await withCheckedContinuation { continuation in
            let immediateOutcome = lock.withLock { () -> UpdateReleaseFetchOutcome? in
                storedRequestCount += 1
                switch states[id] {
                case .unregistered:
                    states[id] = .registered(continuation)
                    return nil
                case .cancelledBeforeRegistration:
                    states.removeValue(forKey: id)
                    return .transportFailure(.cancelled)
                case .completedBeforeRegistration(let outcome):
                    states.removeValue(forKey: id)
                    return outcome
                case .registered, .none:
                    states.removeValue(forKey: id)
                    return .transportFailure(.invalidResponse)
                }
            }
            if let immediateOutcome {
                continuation.resume(returning: immediateOutcome)
            }
        }
    }

    func finishAll(_ outcome: UpdateReleaseFetchOutcome) {
        let continuations = lock.withLock { () -> [CheckedContinuation<UpdateReleaseFetchOutcome, Never>] in
            var continuations: [CheckedContinuation<UpdateReleaseFetchOutcome, Never>] = []
            for (id, state) in Array(states) {
                switch state {
                case .registered(let continuation):
                    states.removeValue(forKey: id)
                    continuations.append(continuation)
                case .unregistered:
                    states[id] = .completedBeforeRegistration(outcome)
                case .completedBeforeRegistration, .cancelledBeforeRegistration:
                    break
                }
            }
            requestOrder.removeAll()
            return continuations
        }
        for continuation in continuations {
            continuation.resume(returning: outcome)
        }
    }

    func finishNext(_ outcome: UpdateReleaseFetchOutcome) {
        finish(outcome, oldest: true)
    }

    func finishLast(_ outcome: UpdateReleaseFetchOutcome) {
        finish(outcome, oldest: false)
    }

    private func finish(_ outcome: UpdateReleaseFetchOutcome, oldest: Bool) {
        let continuation = lock.withLock { () -> CheckedContinuation<UpdateReleaseFetchOutcome, Never>? in
            while !requestOrder.isEmpty {
                let index = oldest ? 0 : requestOrder.count - 1
                let id = requestOrder.remove(at: index)
                switch states[id] {
                case .registered(let continuation):
                    states.removeValue(forKey: id)
                    return continuation
                case .unregistered:
                    states[id] = .completedBeforeRegistration(outcome)
                    return nil
                case .completedBeforeRegistration, .cancelledBeforeRegistration:
                    states.removeValue(forKey: id)
                case .none:
                    break
                }
            }
            return nil
        }
        continuation?.resume(returning: outcome)
    }

    private func cancel(_ id: UUID) {
        let continuation = lock.withLock { () -> CheckedContinuation<UpdateReleaseFetchOutcome, Never>? in
            defer { requestOrder.removeAll { $0 == id } }
            switch states[id] {
            case .unregistered:
                states[id] = .cancelledBeforeRegistration
                return nil
            case .registered(let continuation):
                states.removeValue(forKey: id)
                return continuation
            case .completedBeforeRegistration, .cancelledBeforeRegistration, .none:
                return nil
            }
        }
        continuation?.resume(returning: .transportFailure(.cancelled))
    }
}

func updateOutcome(
    statusCode: Int,
    headers: [String: String] = [:],
    body: Data = Data()
) -> UpdateReleaseFetchOutcome {
    .response(UpdateReleaseResponse(statusCode: statusCode, headers: headers, body: body))
}

func validReleaseBody(
    tag: String,
    htmlURL: String? = nil,
    assets: [[String: Any]]? = nil
) throws -> Data {
    let object: [String: Any] = [
        "tag_name": tag,
        "html_url": htmlURL ?? "https://github.com/xwaynedx/Eligo/releases/tag/\(tag)",
        "assets": assets ?? customReleaseAssets(tag: tag)
    ]
    return try JSONSerialization.data(withJSONObject: object)
}

func customReleaseAssets(
    tag: String,
    archiveSize: Int = 100,
    checksumSize: Int = 64,
    archiveName: String? = nil,
    checksumName: String? = nil,
    includeArchive: Bool = true,
    includeChecksum: Bool = true
) -> [[String: Any]] {
    let versionText = ReleaseVersion.displayText(forTag: tag)
    let resolvedArchiveName = archiveName ?? "Eligo-\(versionText)-macos-universal.zip"
    let resolvedChecksumName = checksumName ?? resolvedArchiveName + ".sha256"
    var assets: [[String: Any]] = []
    if includeArchive { assets.append(["name": resolvedArchiveName, "size": archiveSize]) }
    if includeChecksum { assets.append(["name": resolvedChecksumName, "size": checksumSize]) }
    return assets
}

@MainActor
func waitForUpdateCheckerTestCondition(
    _ predicate: @escaping () -> Bool,
    timeout: TimeInterval = 2,
    file: StaticString = #filePath,
    line: UInt = #line
) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !predicate(), Date() < deadline {
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
    if !predicate() {
        XCTFail("timed out waiting for update checker condition", file: file, line: line)
        throw UpdateCheckerTestTimeoutError.timedOut
    }
}

enum UpdateCheckerTestTimeoutError: Error {
    case timedOut
}

private final class UpdateCheckerTestTimeoutRace<T: Sendable>: @unchecked Sendable {
    enum Outcome {
        case value(T)
        case timedOut
    }

    private let lock = NSLock()
    private var storedOutcome: Outcome?
    private var continuation: CheckedContinuation<Outcome, Never>?

    func finish(_ outcome: Outcome) {
        let continuation = lock.withLock { () -> CheckedContinuation<Outcome, Never>? in
            guard storedOutcome == nil else { return nil }
            storedOutcome = outcome
            let continuation = self.continuation
            self.continuation = nil
            return continuation
        }
        continuation?.resume(returning: outcome)
    }

    func wait() async -> Outcome {
        await withCheckedContinuation { continuation in
            let immediateOutcome = lock.withLock { () -> Outcome? in
                if let storedOutcome { return storedOutcome }
                self.continuation = continuation
                return nil
            }
            if let immediateOutcome {
                continuation.resume(returning: immediateOutcome)
            }
        }
    }
}

@MainActor
func withUpdateCheckerTestTimeout<T: Sendable>(
    _ timeout: TimeInterval = 2,
    failsOnTimeout: Bool = true,
    file: StaticString = #filePath,
    line: UInt = #line,
    operation: @escaping @Sendable () async -> T
) async throws -> T {
    let race = UpdateCheckerTestTimeoutRace<T>()
    let operationTask = Task {
        let value = await operation()
        race.finish(.value(value))
    }
    let timeoutTask = Task {
        try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
        race.finish(.timedOut)
    }
    let outcome = await race.wait()
    operationTask.cancel()
    timeoutTask.cancel()

    switch outcome {
    case .value(let value):
        return value
    case .timedOut:
        if failsOnTimeout {
            XCTFail("timed out waiting for update checker task", file: file, line: line)
        }
        throw UpdateCheckerTestTimeoutError.timedOut
    }
}

@MainActor
func awaitUpdateCheckerTaskResult<T: Sendable>(
    _ task: Task<T, Never>,
    timeout: TimeInterval = 2,
    failsOnTimeout: Bool = true,
    file: StaticString = #filePath,
    line: UInt = #line
) async throws -> T {
    do {
        return try await withUpdateCheckerTestTimeout(timeout, failsOnTimeout: failsOnTimeout, file: file, line: line) {
            await task.value
        }
    } catch {
        task.cancel()
        throw error
    }
}

@MainActor
func performUpdateCheckerCheck(
    on checker: UpdateChecker,
    trigger: UpdateCheckTrigger,
    timeout: TimeInterval = 3,
    file: StaticString = #filePath,
    line: UInt = #line
) async throws -> UpdateCheckResult {
    try await withUpdateCheckerTestTimeout(timeout, file: file, line: line) {
        await checker.performCheck(trigger: trigger)
    }
}

/// An inert update checker for tests that only need to satisfy the wiring of a
/// menu or settings fixture: a valid current version and a stub fetcher that
/// never touches the network. The caller owns the isolated `userDefaults` and
/// its cleanup.
@MainActor
func makeTestUpdateChecker(userDefaults: UserDefaults) -> UpdateChecker {
    UpdateChecker(
        currentVersion: "0.2.0",
        userDefaults: userDefaults,
        releaseFetcher: StubUpdateReleaseFetcher()
    )
}

/// An inert checker backed by a fixed throwaway suite reset on every creation,
/// for tests that only satisfy wiring and never perform a check. Same
/// fixed-suite-reset pattern as `makeIsolatedRoutingPreferencesStore`.
@MainActor
func makeThrowawayTestUpdateChecker() -> UpdateChecker {
    let suiteName = "EligoTests.updateCheckerInert"
    let userDefaults = UserDefaults(suiteName: suiteName)!
    userDefaults.removePersistentDomain(forName: suiteName)
    return makeTestUpdateChecker(userDefaults: userDefaults)
}
