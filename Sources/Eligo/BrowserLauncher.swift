import AppKit

typealias WorkspaceCompletion = @MainActor (Result<NSRunningApplication?, NSError>) -> Void

@MainActor
protocol WorkspaceOpening: AnyObject {
    func openURLs(_ urls: [URL], withApplicationAt applicationURL: URL, completion: @escaping WorkspaceCompletion)
    func openApplication(at applicationURL: URL, arguments: [String], createsNewApplicationInstance: Bool,
                         completion: @escaping WorkspaceCompletion)
}

@MainActor
protocol GeckoPrivateLaunching: AnyObject {
    func openPrivateWindow(at applicationURL: URL, bundleIdentifier: String, arguments: [String],
                           timeout: TimeInterval, completion: @escaping @MainActor (LaunchOutcome) -> Void)
}

enum ProcessExecutionResult: Equatable {
    case started(pid: pid_t, observation: ColdLaunchProcessObservation)
    case terminated(ProcessTerminationRecord)
    case spawnFailed(errorCode: Int)
    case timedOut
}

@MainActor
protocol ProcessExecuting: AnyObject {
    func run(
        executableURL: URL, arguments: [String], waitForTermination: Bool, terminationTimeout: TimeInterval?,
        shouldTerminateOnTimeout: @escaping @MainActor (pid_t) -> Bool,
        completion: @escaping @MainActor (ProcessExecutionResult) -> Void
    )
}

@MainActor
final class NSWorkspaceOpener: WorkspaceOpening {
    typealias OpenURLRequest = @MainActor (
        [URL], URL, NSWorkspace.OpenConfiguration, @escaping WorkspaceCompletion
    ) -> Void
    private let openURLRequest: OpenURLRequest

    init(openURLRequest: @escaping OpenURLRequest = { urls, applicationURL, configuration, completion in
        NSWorkspace.shared.open(urls, withApplicationAt: applicationURL, configuration: configuration,
                                completionHandler: workspaceReply(completion))
    }) {
        self.openURLRequest = openURLRequest
    }

    private static func workspaceReply(_ completion: @escaping WorkspaceCompletion)
        -> @Sendable (NSRunningApplication?, Error?) -> Void {
        { application, error in
            let result: Result<NSRunningApplication?, NSError> = error.map { .failure($0 as NSError) } ?? .success(application)
            Task { @MainActor in completion(result) }
        }
    }

    func openURLs(_ urls: [URL], withApplicationAt applicationURL: URL, completion: @escaping WorkspaceCompletion) {
        let configuration = NSWorkspace.OpenConfiguration()
        // Firefox needs foreground URL delivery to select the new tab.
        configuration.activates = true
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        openURLRequest(urls, applicationURL, configuration, completion)
    }

    func openApplication(at applicationURL: URL, arguments: [String], createsNewApplicationInstance: Bool,
                         completion: @escaping WorkspaceCompletion) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        configuration.arguments = arguments
        // LaunchServices discards CLI arguments when it reuses a Chromium instance.
        configuration.createsNewApplicationInstance = createsNewApplicationInstance
        NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration,
                                           completionHandler: Self.workspaceReply(completion))
    }
}

@MainActor
final class ProcessExecutor: ProcessExecuting {
    private final class PendingProcess {
        let completion: @MainActor (ProcessExecutionResult) -> Void
        var cancelTimer: (() -> Void)?

        init(completion: @escaping @MainActor (ProcessExecutionResult) -> Void) {
            self.completion = completion
        }
    }

    private var pendingProcesses: [UUID: PendingProcess] = [:]

    func run(
        executableURL: URL, arguments: [String], waitForTermination: Bool, terminationTimeout: TimeInterval?,
        shouldTerminateOnTimeout: @escaping @MainActor (pid_t) -> Bool,
        completion: @escaping @MainActor (ProcessExecutionResult) -> Void
    ) {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        let id = UUID()
        let observation = waitForTermination ? nil : ColdLaunchProcessObservation()
        // Install both forms of exit observation before spawn, including for a short-lived cold child.
        process.terminationHandler = { [weak self] child in
            let record = ProcessTerminationRecord(reason: child.terminationReason, status: child.terminationStatus)
            Task { @MainActor in
                if let observation { observation.record(record) }
                else { self?.completePendingProcess(id: id, result: .terminated(record)) }
            }
        }
        // Process.run() can block while spawning. Keep the main actor available for
        // routing deadlines and only inspect the child after run() has returned.
        let spawn = Task.detached(priority: .userInitiated) { try process.run() }
        if waitForTermination {
            let pending = PendingProcess(completion: completion)
            pendingProcesses[id] = pending
            if let terminationTimeout {
                pending.cancelTimer = scheduleRoutingDeadline(after: terminationTimeout) { [weak self] in
                    guard self?.completePendingProcess(id: id, result: .timedOut) == true else { return }
                    Task {
                        try await spawn.value
                        if process.isRunning, shouldTerminateOnTimeout(process.processIdentifier) {
                            process.terminate()
                        }
                    }
                }
            }
        }
        Task {
            do {
                try await spawn.value
                if let observation { completion(.started(pid: process.processIdentifier, observation: observation)) }
            } catch {
                let result = ProcessExecutionResult.spawnFailed(errorCode: (error as NSError).code)
                if waitForTermination { completePendingProcess(id: id, result: result) }
                else { completion(result) }
            }
        }
    }

    @discardableResult
    private func completePendingProcess(id: UUID, result: ProcessExecutionResult) -> Bool {
        guard let pending = pendingProcesses.removeValue(forKey: id) else { return false }
        pending.cancelTimer?()
        pending.completion(result)
        return true
    }
}

@MainActor
final class GeckoPrivateProcessLauncher: GeckoPrivateLaunching {
    private let processExecutor: ProcessExecuting
    private let runningApplications: (String) -> [NSRunningApplication]
    private let executableResolver: (URL) -> URL?

    init(processExecutor: ProcessExecuting = ProcessExecutor(),
         runningApplications: @escaping (String) -> [NSRunningApplication] = NSRunningApplication.runningApplications(withBundleIdentifier:),
         executableResolver: @escaping (URL) -> URL? = { Bundle(url: $0)?.executableURL }) {
        self.processExecutor = processExecutor
        self.runningApplications = runningApplications
        self.executableResolver = executableResolver
    }

    func openPrivateWindow(at applicationURL: URL, bundleIdentifier: String, arguments: [String],
                           timeout: TimeInterval, completion: @escaping @MainActor (LaunchOutcome) -> Void) {
        guard let executableURL = executableResolver(applicationURL) else {
            completion(.failedBeforeDelivery(.preDeliveryCheckFailed(detail: "Browser executable could not be resolved.")))
            return
        }
        let running = runningApplications(bundleIdentifier).filter { !$0.isTerminated }
        let recipient = running.first(where: \.isActive) ?? running.first
        let originalPIDs = Set(running.map(\.processIdentifier))
        processExecutor.run(
            executableURL: executableURL, arguments: arguments, waitForTermination: recipient != nil,
            terminationTimeout: recipient == nil ? nil : timeout,
            shouldTerminateOnTimeout: { [runningApplications] pid in
                // Only terminate a stray forwarder while an original browser still exists.
                let current = Set(runningApplications(bundleIdentifier).filter { !$0.isTerminated }.map(\.processIdentifier))
                return !current.contains(pid) && !originalPIDs.isDisjoint(with: current)
            }
        ) { result in
            switch result {
            case let .started(pid, observation):
                completion(.accepted(LaunchTargetInfo(pid: pid, bundleIdentifier: bundleIdentifier,
                                                      isColdLaunch: true, coldLaunchObservation: observation)))
            case let .terminated(record) where record.reason == .uncaughtSignal:
                completion(.deliveryUnknown(.processTerminatedBySignal(signal: record.status)))
            case let .terminated(record) where record.status != 0:
                completion(.deliveryUnknown(.processExitedUnconfirmed(exitCode: record.status)))
            case .terminated:
                completion(.accepted(LaunchTargetInfo(application: recipient, bundleIdentifier: bundleIdentifier, isColdLaunch: false)))
            case let .spawnFailed(code): completion(.failedBeforeDelivery(.processSpawnFailed(errorCode: code)))
            case .timedOut: completion(.deliveryUnknown(.forwardProcessTimedOut))
            }
        }
    }
}

@MainActor
final class BrowserLauncher: DestinationLaunching {
    private let workspace: WorkspaceOpening
    private let geckoPrivateLauncher: GeckoPrivateLaunching
    private let launchTimeout: TimeInterval
    private let schedule: RoutingSchedule
    private let runningApplications: (Browser) -> [NSRunningApplication]
    private struct PendingLaunch {
        let cancelTimer: () -> Void
        let completion: @MainActor (LaunchOutcome) -> Void
    }
    private var pendingLaunches: [LaunchToken: PendingLaunch] = [:]

    init(workspace: WorkspaceOpening = NSWorkspaceOpener(),
         geckoPrivateLauncher: GeckoPrivateLaunching = GeckoPrivateProcessLauncher(),
         launchTimeout: TimeInterval = 4,
         schedule: @escaping RoutingSchedule = scheduleRoutingDeadline,
         runningApplications: @escaping (Browser) -> [NSRunningApplication] = { browser in
             let url = browser.appURL.resolvingSymlinksInPath()
             return NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleIdentifier)
                 .filter { $0.bundleURL?.resolvingSymlinksInPath() == url }
         }) {
        self.workspace = workspace
        self.geckoPrivateLauncher = geckoPrivateLauncher
        self.launchTimeout = launchTimeout
        self.schedule = schedule
        self.runningApplications = runningApplications
    }

    func open(_ url: URL, in destination: OpenDestination, token: LaunchToken = LaunchToken(),
              completion: @escaping @MainActor @Sendable (LaunchOutcome) -> Void) {
        let browser = destination.browser
        let adapter = BrowserDefinition.definition(for: browser.bundleIdentifier)?.privateLaunchAdapter
        if destination.mode == .privateBrowsing {
            guard adapter != nil else { completion(.failedBeforeDelivery(.destinationUnavailable)); return }
            guard destination.mode.supports(url) else { completion(.failedBeforeDelivery(.invalidURLFormat)); return }
        }

        let isGecko = destination.mode == .privateBrowsing && adapter?.family == .firefox
        let timeout: UnknownDeliveryReason = isGecko ? .forwardProcessTimedOut : .workspaceCallbackTimedOut
        let finish: @MainActor (LaunchOutcome) -> Void = { [self] outcome in
            guard let pending = pendingLaunches.removeValue(forKey: token) else {
                AppLog.routing.debug("Ignored late browser launch callback for \(token.value, privacy: .public)")
                return
            }
            pending.cancelTimer()
            pending.completion(outcome)
        }
        let cancel = schedule(launchTimeout) { finish(.deliveryUnknown(timeout)) }
        pendingLaunches[token] = PendingLaunch(cancelTimer: cancel, completion: completion)

        if destination.mode == .privateBrowsing, let adapter, isGecko {
            geckoPrivateLauncher.openPrivateWindow(at: browser.appURL, bundleIdentifier: browser.bundleIdentifier,
                arguments: [adapter.privateWindowArgument, url.absoluteString], timeout: launchTimeout, completion: finish)
            return
        }
        let running = runningApplications(browser).filter { !$0.isTerminated }
        let reply: WorkspaceCompletion = { result in
            switch result {
            case let .success(application):
                // A nil forced-instance reply cannot identify a pre-launch process
                // as the recipient while the new instance is still registering.
                let recipient = application
                // A forced Chromium instance may host the new window itself or
                // forward the arguments and exit. Only pre-launch instances can take over.
                let canForward = destination.mode == .privateBrowsing && !running.contains {
                    $0.processIdentifier == application?.processIdentifier
                }
                let excludedPIDs = destination.mode == .privateBrowsing && application == nil
                    ? Set(running.map(\.processIdentifier)) : []
                finish(.accepted(LaunchTargetInfo(application: recipient, bundleIdentifier: browser.bundleIdentifier,
                                                  isColdLaunch: running.isEmpty, forwardingRecipients: canForward ? running : [],
                                                  discoveryURL: recipient == nil ? browser.appURL : nil,
                                                  excludedDiscoveryPIDs: excludedPIDs)))
            case let .failure(error):
                finish(Self.workspaceFailure(error))
            }
        }
        if destination.mode == .privateBrowsing, let adapter {
            workspace.openApplication(at: browser.appURL, arguments: [adapter.privateWindowArgument, "--", url.absoluteString],
                                      createsNewApplicationInstance: true, completion: reply)
        } else {
            workspace.openURLs([url], withApplicationAt: browser.appURL, completion: reply)
        }
    }

    private static func workspaceFailure(_ error: NSError) -> LaunchOutcome {
        // Lookup, executable and permission rejections precede delivery. An Apple event
        // timeout or an unfamiliar system error may arrive after the URL was consumed.
        let rejected: Bool
        switch error.domain {
        case NSOSStatusErrorDomain:
            rejected = [Int(kLSApplicationNotFoundErr), Int(kLSNoExecutableErr), Int(kLSNotAnApplicationErr),
                        Int(kLSIncompatibleApplicationVersionErr), fnfErr, permErr].contains(error.code)
        case NSCocoaErrorDomain:
            rejected = [NSFileNoSuchFileError, NSFileReadNoSuchFileError, NSFileReadNoPermissionError,
                        NSExecutableNotLoadableError, NSExecutableArchitectureMismatchError].contains(error.code)
        case NSPOSIXErrorDomain:
            rejected = [Int(ENOENT), Int(ENOEXEC), Int(EACCES)].contains(error.code)
        default: rejected = false
        }
        return rejected ? .failedBeforeDelivery(.launchServicesRejected(domain: error.domain, code: error.code))
                        : .deliveryUnknown(.workspaceError(domain: error.domain, code: error.code))
    }
}
