import Combine
import Foundation

private extension ReleaseVersion {
    var reminderKey: String { "\(major).\(minor).\(patch)" }
}

struct KnownUpdate: Equatable, Codable, Sendable {
    let tag: String
    let releasePageURL: URL

    var displayVersion: String {
        ReleaseVersion.displayText(forTag: tag)
    }
}

enum UpdateCheckTrigger: Equatable, Sendable {
    case automatic
    case manual
}

enum UpdateCheckResult: Equatable, Sendable {
    case idle
    case checking
    case upToDate
    case updateAvailable
    case releaseUnavailable
    case rateLimited(retryAt: Date)
    case failure(UpdateCheckFailure)
}

enum UpdateCheckFailure: Equatable, Sendable {
    case networkUnavailable
    case timeout
    case cancelled
    case invalidResponse
    case serverError(statusCode: Int)
    case unexpectedHTTPStatus(statusCode: Int)
    case invalidCurrentVersion
}

struct UpdateReleaseResponse: Equatable, Sendable {
    let statusCode: Int
    let headers: [String: String]
    let body: Data

    func value(forHeader name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

enum UpdateReleaseFetchOutcome: Equatable, Sendable {
    case response(UpdateReleaseResponse)
    case transportFailure(UpdateCheckFailure)
}

protocol UpdateReleaseFetching: Sendable {
    func fetchLatestRelease(from url: URL) async -> UpdateReleaseFetchOutcome
}

final class GitHubReleaseFetcher: UpdateReleaseFetching, @unchecked Sendable {
    static let defaultTimeout: TimeInterval = 10

    private let session: URLSession

    init(timeoutInterval: TimeInterval = GitHubReleaseFetcher.defaultTimeout) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = timeoutInterval
        configuration.timeoutIntervalForResource = timeoutInterval
        session = URLSession(
            configuration: configuration,
            delegate: GitHubReleaseSessionDelegate(),
            delegateQueue: nil
        )
    }

    deinit {
        session.invalidateAndCancel()
    }

    var configuredRequestTimeout: TimeInterval {
        session.configuration.timeoutIntervalForRequest
    }

    var configuredResourceTimeout: TimeInterval {
        session.configuration.timeoutIntervalForResource
    }

    func fetchLatestRelease(from url: URL) async -> UpdateReleaseFetchOutcome {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.httpShouldHandleCookies = false
        request.timeoutInterval = configuredRequestTimeout
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Eligo", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")

        do {
            let (data, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                return .transportFailure(.invalidResponse)
            }
            var headers: [String: String] = [:]
            for (name, value) in httpResponse.allHeaderFields {
                if let name = name as? String, let value = value as? String {
                    headers[name] = value
                }
            }
            return .response(UpdateReleaseResponse(
                statusCode: httpResponse.statusCode,
                headers: headers,
                body: data
            ))
        } catch {
            if Task.isCancelled {
                return .transportFailure(.cancelled)
            }
            return .transportFailure(Self.failure(for: error))
        }
    }

    private static func failure(for error: Error) -> UpdateCheckFailure {
        if error is CancellationError { return .cancelled }
        guard let urlError = error as? URLError else { return .invalidResponse }
        switch urlError.code {
        case .timedOut:
            return .timeout
        case .cancelled:
            return .invalidResponse
        case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return .networkUnavailable
        default:
            return .invalidResponse
        }
    }
}

private final class GitHubReleaseSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}

final class SharedUpdateCheck: @unchecked Sendable {
    private struct WaiterState {
        let trigger: UpdateCheckTrigger
        var continuation: CheckedContinuation<UpdateCheckResult, Never>?
        var isCancelled = false
    }

    private let lock = NSLock()
    private var operation: Task<UpdateCheckResult, Never>?
    private var waiters: [UUID: WaiterState] = [:]
    private var cancelledWaiterIDs: Set<UUID> = []
    private var result: UpdateCheckResult?
    private var cancelledBy: UpdateCheckTrigger?
    private var cancellationRequested: Bool { cancelledBy != nil }
    private var commitStarted = false

    var waiterCount: Int {
        lock.withLock { waiters.count }
    }

    var isFinished: Bool {
        lock.withLock { result != nil }
    }

    var isAbandoned: Bool {
        lock.withLock { cancellationRequested }
    }

    func setOperation(_ operation: Task<UpdateCheckResult, Never>) {
        let shouldCancel = lock.withLock {
            self.operation = operation
            return cancellationRequested
        }
        if shouldCancel { operation.cancel() }
    }

    func beginCommit() -> Bool {
        lock.withLock {
            guard result == nil, !cancellationRequested, !commitStarted else { return false }
            commitStarted = true
            return true
        }
    }

    var hasAutomaticWaiter: Bool {
        lock.withLock { waiters.values.contains { !$0.isCancelled && $0.trigger == .automatic } }
    }

    var hasManualRequest: Bool {
        lock.withLock {
            // The final caller can leave before the cancelled operation returns.
            cancelledBy == .manual || waiters.values.contains { !$0.isCancelled && $0.trigger == .manual }
        }
    }

    func addWaiter(trigger: UpdateCheckTrigger) -> UUID? {
        lock.withLock {
            guard result == nil, !cancellationRequested else { return nil }
            let id = UUID()
            waiters[id] = WaiterState(trigger: trigger)
            return id
        }
    }

    func wait(for id: UUID) async -> UpdateCheckResult {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let immediateResult = lock.withLock { () -> UpdateCheckResult? in
                    if cancelledWaiterIDs.remove(id) != nil {
                        return .failure(.cancelled)
                    }
                    if let result {
                        waiters.removeValue(forKey: id)
                        return result
                    }
                    guard var waiter = waiters[id] else { return .failure(.cancelled) }
                    if waiter.isCancelled {
                        waiters.removeValue(forKey: id)
                        return .failure(.cancelled)
                    }
                    waiter.continuation = continuation
                    waiters[id] = waiter
                    return nil
                }
                if let immediateResult {
                    continuation.resume(returning: immediateResult)
                }
            }
        } onCancel: {
            cancelWaiter(id)
        }
    }

    func finish(_ result: UpdateCheckResult) {
        let continuations = lock.withLock { () -> [(CheckedContinuation<UpdateCheckResult, Never>, UpdateCheckResult)] in
            self.result = result
            var continuations: [(CheckedContinuation<UpdateCheckResult, Never>, UpdateCheckResult)] = []
            for (id, waiter) in waiters {
                if waiter.isCancelled {
                    if let continuation = waiter.continuation {
                        continuations.append((continuation, .failure(.cancelled)))
                    } else {
                        cancelledWaiterIDs.insert(id)
                    }
                } else if let continuation = waiter.continuation {
                    continuations.append((continuation, result))
                }
            }
            waiters.removeAll()
            return continuations
        }
        for (continuation, waiterResult) in continuations {
            continuation.resume(returning: waiterResult)
        }
    }

    func cancelWaiter(_ id: UUID) {
        let (continuation, operationToCancel): (CheckedContinuation<UpdateCheckResult, Never>?, Task<UpdateCheckResult, Never>?) = lock.withLock {
            guard result == nil, !commitStarted,
                  var waiter = waiters[id],
                  !waiter.isCancelled else {
                return (nil, nil)
            }
            waiter.isCancelled = true
            let continuation = waiter.continuation
            if continuation == nil {
                waiters[id] = waiter
            } else {
                waiters.removeValue(forKey: id)
            }

            let hasActiveWaiters = waiters.values.contains { !$0.isCancelled }
            if hasActiveWaiters {
                return (continuation, nil)
            }
            cancelledBy = waiter.trigger
            return (continuation, operation)
        }
        continuation?.resume(returning: .failure(.cancelled))
        operationToCancel?.cancel()
    }
}

@MainActor
final class UpdateChecker: ObservableObject {
    nonisolated private static let repositoryOwner = "xwaynedx"
    nonisolated private static let repositoryName = "Eligo"
    static let productionReleaseURL = URL(string: "https://api.github.com/repos/\(repositoryOwner)/\(repositoryName)/releases/latest")!
    static let storageKey = "UpdateChecker.v1"
    static let automaticCheckInterval: TimeInterval = 24 * 60 * 60
    static let fallbackRateLimitInterval: TimeInterval = 60 * 60
    static let maximumRateLimitInterval: TimeInterval = 24 * 60 * 60

    private struct PersistedKnownUpdate: Codable, Equatable {
        let tag: String
        let releasePageURLString: String

        enum CodingKeys: String, CodingKey {
            case tag
            case releasePageURL
        }

        init(tag: String, releasePageURLString: String) {
            self.tag = tag
            self.releasePageURLString = releasePageURLString
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            tag = try container.decode(String.self, forKey: .tag)
            releasePageURLString = try container.decode(String.self, forKey: .releasePageURL)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(tag, forKey: .tag)
            try container.encode(releasePageURLString, forKey: .releasePageURL)
        }

        func validatedKnownUpdate() -> KnownUpdate? {
            guard UpdateChecker.isReleasePageURL(releasePageURLString, forTag: tag),
                  let releasePageURL = URL(string: releasePageURLString) else {
                return nil
            }
            return KnownUpdate(tag: tag, releasePageURL: releasePageURL)
        }
    }

    private struct PersistedState: Codable, Equatable {
        var automaticChecksEnabled = false
        var hasUserMadeAutomaticCheckChoice = false
        var lastAutomaticCheckAttemptAt: Date?
        var rateLimitUntil: Date?
        var knownUpdate: KnownUpdate?
        var remindedVersions: Set<String> = []
        var knownUpdateWasCorrupted = false

        enum CodingKeys: String, CodingKey {
            case automaticChecksEnabled
            case hasUserMadeAutomaticCheckChoice
            case lastAutomaticCheckAttemptAt
            case rateLimitUntil
            case knownUpdate
            case remindedVersions
        }

        init() {}

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            automaticChecksEnabled = try container.decode(Bool.self, forKey: .automaticChecksEnabled)
            hasUserMadeAutomaticCheckChoice = try container.decode(Bool.self, forKey: .hasUserMadeAutomaticCheckChoice)
            lastAutomaticCheckAttemptAt = try container.decodeIfPresent(Date.self, forKey: .lastAutomaticCheckAttemptAt)
            rateLimitUntil = try container.decodeIfPresent(Date.self, forKey: .rateLimitUntil)
            remindedVersions = (try? container.decode(Set<String>.self, forKey: .remindedVersions)) ?? []
            do {
                if let storedKnownUpdate = try container.decodeIfPresent(PersistedKnownUpdate.self, forKey: .knownUpdate) {
                    if let validKnownUpdate = storedKnownUpdate.validatedKnownUpdate() {
                        knownUpdate = validKnownUpdate
                    } else {
                        knownUpdate = nil
                        knownUpdateWasCorrupted = true
                    }
                } else {
                    knownUpdate = nil
                }
            } catch {
                knownUpdate = nil
                knownUpdateWasCorrupted = true
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(automaticChecksEnabled, forKey: .automaticChecksEnabled)
            try container.encode(hasUserMadeAutomaticCheckChoice, forKey: .hasUserMadeAutomaticCheckChoice)
            try container.encodeIfPresent(lastAutomaticCheckAttemptAt, forKey: .lastAutomaticCheckAttemptAt)
            try container.encodeIfPresent(rateLimitUntil, forKey: .rateLimitUntil)
            if !remindedVersions.isEmpty {
                try container.encode(remindedVersions.sorted(), forKey: .remindedVersions)
            }
            if let knownUpdate {
                let storedKnownUpdate = PersistedKnownUpdate(
                    tag: knownUpdate.tag,
                    releasePageURLString: knownUpdate.releasePageURL.absoluteString
                )
                try container.encode(storedKnownUpdate, forKey: .knownUpdate)
            }
        }
    }

    @Published private(set) var knownUpdate: KnownUpdate?
    @Published private(set) var lastCheckResult: UpdateCheckResult
    // Shared by both windows, including windows opened during a check.
    @Published private(set) var windowResult: UpdateCheckResult
    @Published private(set) var automaticChecksEnabled: Bool
    @Published private(set) var hasUserMadeAutomaticCheckChoice: Bool
    @Published private(set) var pendingAutomaticReminder: KnownUpdate?

    private let currentVersion: String
    private let now: @Sendable () -> Date
    private let userDefaults: UserDefaults
    private let releaseURL: URL
    private let releaseFetcher: any UpdateReleaseFetching
    private var persistedState: PersistedState
    private var inFlightCheck: SharedUpdateCheck?
    private var automaticReminderCandidate: KnownUpdate?
    private var manualChecksInProgress = 0

    init(
        currentVersion: String = AppMetadata.version,
        now: @escaping @Sendable () -> Date = Date.init,
        userDefaults: UserDefaults = .standard,
        releaseURL: URL = UpdateChecker.productionReleaseURL,
        releaseFetcher: any UpdateReleaseFetching = GitHubReleaseFetcher()
    ) {
        self.currentVersion = currentVersion
        self.now = now
        self.userDefaults = userDefaults
        self.releaseURL = releaseURL
        self.releaseFetcher = releaseFetcher

        var loadedState = Self.loadPersistedState(from: userDefaults)
        var stateNeedsPersisting = loadedState.knownUpdateWasCorrupted

        let initialNow = now()
        if let storedRateLimitUntil = loadedState.rateLimitUntil {
            let cappedRateLimitUntil = Self.cappedRateLimitDate(storedRateLimitUntil, now: initialNow)
            if cappedRateLimitUntil != storedRateLimitUntil {
                loadedState.rateLimitUntil = cappedRateLimitUntil
                stateNeedsPersisting = true
            }
        }
        if let storedLastAutomaticAttempt = loadedState.lastAutomaticCheckAttemptAt,
           storedLastAutomaticAttempt > initialNow {
            loadedState.lastAutomaticCheckAttemptAt = initialNow
            stateNeedsPersisting = true
        }

        var restoredKnownUpdate: KnownUpdate?
        if let storedKnownUpdate = loadedState.knownUpdate {
            if let validated = Self.validatedKnownUpdate(storedKnownUpdate) {
                if let current = ReleaseVersion(tag: currentVersion) {
                    if current >= validated.version {
                        loadedState.knownUpdate = nil
                        stateNeedsPersisting = true
                    } else {
                        restoredKnownUpdate = validated.update
                    }
                }
            } else {
                loadedState.knownUpdate = nil
                stateNeedsPersisting = true
            }
        }

        persistedState = loadedState
        knownUpdate = restoredKnownUpdate
        lastCheckResult = .idle
        windowResult = restoredKnownUpdate == nil ? .idle : .updateAvailable
        automaticChecksEnabled = loadedState.automaticChecksEnabled
        hasUserMadeAutomaticCheckChoice = loadedState.hasUserMadeAutomaticCheckChoice

        if stateNeedsPersisting {
            persistState()
        }
    }

    var shouldAutomaticallyCheckNow: Bool {
        guard automaticChecksEnabled else { return false }
        let currentDate = now()
        var earliestCheckDate: Date?
        if let lastAttempt = normalizedLastAutomaticCheckAttemptAt(at: currentDate) {
            earliestCheckDate = lastAttempt.addingTimeInterval(Self.automaticCheckInterval)
        }
        if let rateLimitUntil = normalizedRateLimitUntil(at: currentDate) {
            earliestCheckDate = max(earliestCheckDate ?? rateLimitUntil, rateLimitUntil)
        }
        guard let earliestCheckDate else { return true }
        return currentDate > earliestCheckDate
    }

    var inFlightCheckWaiterCount: Int? {
        inFlightCheck?.waiterCount
    }

    var inFlightSharedCheck: SharedUpdateCheck? {
        inFlightCheck
    }

    func setAutomaticChecksEnabled(_ enabled: Bool) {
        guard automaticChecksEnabled != enabled else { return }
        automaticChecksEnabled = enabled
        persistedState.automaticChecksEnabled = enabled
        if !enabled {
            automaticReminderCandidate = nil
            refreshReminder()
        }
        persistState()
    }

    func markUserMadeAutomaticCheckChoice() {
        guard !hasUserMadeAutomaticCheckChoice else { return }
        hasUserMadeAutomaticCheckChoice = true
        persistedState.hasUserMadeAutomaticCheckChoice = true
        persistState()
    }

    /// This preset only affects the guide. Until the user finishes it,
    /// activation continues to use the saved setting.
    var welcomeGuideChoice: Bool {
        hasUserMadeAutomaticCheckChoice ? automaticChecksEnabled : true
    }

    func saveAutomaticCheckChoice(enabled: Bool) {
        setAutomaticChecksEnabled(enabled)
        markUserMadeAutomaticCheckChoice()
        guard enabled else { return }
        Task { await performCheck(trigger: .automatic) }
    }

    func checkManually(presentResult: (UpdateCheckResult) -> Bool) async {
        // A shared request can finish before any of its UI callers resume.
        // Give every manual caller a chance to present the result first.
        manualChecksInProgress += 1
        refreshReminder()
        let result = await performCheck(trigger: .manual)
        if presentResult(result), result == .updateAvailable, let knownUpdate {
            acknowledgeUpdate(knownUpdate)
        }
        manualChecksInProgress -= 1
        refreshReminder()
    }

    func acknowledgeUpdate(_ update: KnownUpdate) {
        guard let version = ReleaseVersion(tag: update.tag) else { return }
        if let candidate = automaticReminderCandidate, ReleaseVersion(tag: candidate.tag) == version {
            automaticReminderCandidate = nil
            refreshReminder()
        }
        if persistedState.remindedVersions.insert(version.reminderKey).inserted {
            persistState()
        }
    }

    private func refreshReminder() {
        let next = manualChecksInProgress == 0 ? automaticReminderCandidate : nil
        if pendingAutomaticReminder != next { pendingAutomaticReminder = next }
    }

    @discardableResult
    func performCheck(trigger: UpdateCheckTrigger) async -> UpdateCheckResult {
        if let inFlightCheck,
           let waiterID = inFlightCheck.addWaiter(trigger: trigger) {
            return await waitForInFlight(inFlightCheck, waiterID: waiterID)
        }

        switch trigger {
        case .automatic:
            guard shouldAutomaticallyCheckNow else { return lastCheckResult }
            persistedState.lastAutomaticCheckAttemptAt = now()
            persistState()
        case .manual:
            if let retryAt = activeRateLimit(at: now()) {
                let result = UpdateCheckResult.rateLimited(retryAt: retryAt)
                recordResult(result, manual: true)
                return result
            }
        }

        guard let currentVersion = ReleaseVersion(tag: currentVersion) else {
            let result = UpdateCheckResult.failure(.invalidCurrentVersion)
            recordResult(result, manual: trigger == .manual)
            return result
        }

        lastCheckResult = .checking
        let sharedCheck = SharedUpdateCheck()
        let task = Task<UpdateCheckResult, Never> { [weak self, sharedCheck] in
            guard let self else {
                let result = UpdateCheckResult.failure(.cancelled)
                sharedCheck.finish(result)
                return result
            }
            let outcome = await self.releaseFetcher.fetchLatestRelease(from: self.releaseURL)
            let result = sharedCheck.beginCommit()
                ? self.result(for: outcome, currentVersion: currentVersion)
                : .failure(.cancelled)
            self.finishInFlight(result: result, for: sharedCheck)
            sharedCheck.finish(result)
            return result
        }
        sharedCheck.setOperation(task)
        inFlightCheck = sharedCheck
        guard let waiterID = sharedCheck.addWaiter(trigger: trigger) else { return .failure(.cancelled) }
        return await waitForInFlight(sharedCheck, waiterID: waiterID)
    }

    nonisolated static func isReleasePageURL(_ releasePageURLString: String, forTag tag: String) -> Bool {
        let hostPrefix = "https://github.com/"
        guard !tag.isEmpty, releasePageURLString.hasPrefix(hostPrefix) else { return false }

        let pathParts = releasePageURLString.dropFirst(hostPrefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard pathParts.count == 5,
              pathParts[0].lowercased() == repositoryOwner.lowercased(),
              pathParts[1].lowercased() == repositoryName.lowercased(),
              pathParts[2] == "releases",
              pathParts[3] == "tag" else {
            return false
        }
        return String(pathParts[4]) == tag
    }

    private func waitForInFlight(_ check: SharedUpdateCheck, waiterID: UUID) async -> UpdateCheckResult {
        let result = await check.wait(for: waiterID)
        if result == .failure(.cancelled), check.isAbandoned {
            finishInFlight(result: result, for: check)
        }
        return result
    }

    private func recordResult(_ result: UpdateCheckResult, manual: Bool) {
        lastCheckResult = result
        // A background failure says nothing about the previously displayed release.
        switch result {
        case .failure, .rateLimited:
            guard manual else { return }
        default:
            break
        }
        windowResult = result
    }

    private func finishInFlight(result: UpdateCheckResult, for check: SharedUpdateCheck) {
        guard inFlightCheck === check else { return }
        inFlightCheck = nil
        recordResult(result, manual: check.hasManualRequest)
        if result == .updateAvailable, let knownUpdate, let version = ReleaseVersion(tag: knownUpdate.tag) {
            let previous = automaticReminderCandidate.flatMap { ReleaseVersion(tag: $0.tag) }
            if automaticChecksEnabled, check.hasAutomaticWaiter || previous == version,
               !persistedState.remindedVersions.contains(version.reminderKey) {
                automaticReminderCandidate = knownUpdate
            } else {
                automaticReminderCandidate = nil
            }
            refreshReminder()
        }
    }

    private func activeRateLimit(at date: Date) -> Date? {
        guard let rateLimitUntil = normalizedRateLimitUntil(at: date),
              date < rateLimitUntil else {
            return nil
        }
        return rateLimitUntil
    }

    private func normalizedRateLimitUntil(at date: Date) -> Date? {
        guard let storedRateLimitUntil = persistedState.rateLimitUntil else { return nil }
        let cappedRateLimitUntil = Self.cappedRateLimitDate(storedRateLimitUntil, now: date)
        if cappedRateLimitUntil != storedRateLimitUntil {
            persistedState.rateLimitUntil = cappedRateLimitUntil
            persistState()
        }
        return cappedRateLimitUntil
    }

    private func normalizedLastAutomaticCheckAttemptAt(at date: Date) -> Date? {
        guard let storedLastAttempt = persistedState.lastAutomaticCheckAttemptAt else { return nil }
        guard storedLastAttempt > date else { return storedLastAttempt }
        persistedState.lastAutomaticCheckAttemptAt = date
        persistState()
        return date
    }

    private func result(for outcome: UpdateReleaseFetchOutcome, currentVersion: ReleaseVersion) -> UpdateCheckResult {
        switch outcome {
        case .transportFailure(let failure):
            return .failure(failure)
        case .response(let response):
            if let retryAt = rateLimitRetryDate(for: response, now: now()) {
                persistedState.rateLimitUntil = retryAt
                persistState()
                return .rateLimited(retryAt: retryAt)
            }
            if persistedState.rateLimitUntil != nil {
                persistedState.rateLimitUntil = nil
                persistState()
            }

            switch response.statusCode {
            case 200:
                return resultForLatestReleasePayload(response.body, currentVersion: currentVersion)
            case 404:
                clearKnownUpdate()
                return .releaseUnavailable
            case 500...599:
                return .failure(.serverError(statusCode: response.statusCode))
            default:
                return .failure(.unexpectedHTTPStatus(statusCode: response.statusCode))
            }
        }
    }

    private func resultForLatestReleasePayload(_ body: Data, currentVersion: ReleaseVersion) -> UpdateCheckResult {
        guard let object = try? JSONSerialization.jsonObject(with: body),
              let payload = object as? [String: Any],
              let tagName = payload["tag_name"] as? String,
              let latestVersion = ReleaseVersion(tag: tagName) else {
            return .failure(.invalidResponse)
        }

        guard latestVersion > currentVersion else {
            clearKnownUpdate()
            return .upToDate
        }

        let assets = (payload["assets"] as? [Any])?.compactMap { rawAsset -> (name: String, size: Int)? in
            guard let asset = rawAsset as? [String: Any],
                  let name = asset["name"] as? String,
                  let size = Self.strictJSONInteger(asset["size"]) else {
                return nil
            }
            return (name, size)
        }

        let versionText = ReleaseVersion.displayText(forTag: tagName)
        let archiveName = "Eligo-\(versionText)-macos-universal.zip"
        let checksumName = archiveName + ".sha256"
        let hasArchive = assets?.contains { $0.name == archiveName && $0.size > 0 } == true
        let hasChecksum = assets?.contains { $0.name == checksumName && $0.size > 0 } == true
        guard let releasePageURLString = payload["html_url"] as? String,
              Self.isReleasePageURL(releasePageURLString, forTag: tagName),
              let releasePageURL = URL(string: releasePageURLString),
              hasArchive,
              hasChecksum else {
            clearKnownUpdate()
            return .releaseUnavailable
        }

        let update = KnownUpdate(tag: tagName, releasePageURL: releasePageURL)
        knownUpdate = update
        persistedState.knownUpdate = update
        persistState()
        return .updateAvailable
    }

    private static func strictJSONInteger(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return nil
        }
        switch CFNumberGetType(number) {
        case .float32Type, .float64Type, .floatType, .doubleType, .cgFloatType:
            return nil
        default:
            break
        }
        let doubleValue = number.doubleValue
        guard doubleValue.isFinite, doubleValue.rounded(.towardZero) == doubleValue else { return nil }
        return Int(number.stringValue)
    }

    private func clearKnownUpdate() {
        guard knownUpdate != nil || persistedState.knownUpdate != nil else { return }
        automaticReminderCandidate = nil
        refreshReminder()
        knownUpdate = nil
        persistedState.knownUpdate = nil
        persistState()
    }

    private func rateLimitRetryDate(for response: UpdateReleaseResponse, now: Date) -> Date? {
        guard response.statusCode == 403 || response.statusCode == 429 else { return nil }

        if let retryAfter = response.value(forHeader: "Retry-After") {
            if let seconds = TimeInterval(retryAfter), seconds.isFinite, seconds >= 0 {
                return Self.cappedRateLimitDate(now.addingTimeInterval(seconds), now: now)
            }
            if let retryDate = Self.httpDateFormatter().date(from: retryAfter) {
                return Self.cappedRateLimitDate(retryDate, now: now)
            }
        }

        if response.value(forHeader: "X-RateLimit-Remaining") == "0",
           let reset = response.value(forHeader: "X-RateLimit-Reset"),
           let resetSeconds = TimeInterval(reset), resetSeconds.isFinite {
            return Self.cappedRateLimitDate(Date(timeIntervalSince1970: resetSeconds), now: now)
        }

        if response.statusCode == 429 {
            return Self.cappedRateLimitDate(now.addingTimeInterval(Self.fallbackRateLimitInterval), now: now)
        }
        return nil
    }

    private static func cappedRateLimitDate(_ date: Date, now: Date) -> Date {
        min(date, now.addingTimeInterval(maximumRateLimitInterval))
    }

    private static func httpDateFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter
    }

    private static func loadPersistedState(from userDefaults: UserDefaults) -> PersistedState {
        guard let data = userDefaults.data(forKey: storageKey),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data) else {
            return PersistedState()
        }
        return state
    }

    private static func validatedKnownUpdate(_ stored: KnownUpdate) -> (update: KnownUpdate, version: ReleaseVersion)? {
        guard let storedVersion = ReleaseVersion(tag: stored.tag) else { return nil }
        return (stored, storedVersion)
    }

    private func persistState() {
        guard let data = try? JSONEncoder().encode(persistedState) else { return }
        userDefaults.set(data, forKey: Self.storageKey)
    }
}
