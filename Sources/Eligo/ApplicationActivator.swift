import AppKit

enum ActivationSettlement: Sendable, Equatable {
    case activated
    case targetExitedEarly
    case settleTimedOut
    case manuallyReleased
    case notRequired
}

@MainActor
protocol ApplicationActivating: AnyObject {
    func activate(_ target: LaunchTargetInfo, token: ActivationToken, completion: @escaping (ActivationSettlement) -> Void)
    func releaseManually(token: ActivationToken)
}

@MainActor
protocol ActivationApplication: AnyObject {
    var processIdentifier: pid_t { get }
    var isActive: Bool { get }
    var isTerminated: Bool { get }
    func activate(from application: NSRunningApplication, options: NSApplication.ActivationOptions) -> Bool
}

extension NSRunningApplication: ActivationApplication {}

enum ApplicationActivationEvent: Sendable {
    case activated(bundleIdentifier: String?, processIdentifier: pid_t)
    case terminated(bundleIdentifier: String?, processIdentifier: pid_t)
    case changed
}

@MainActor
protocol ApplicationActivationSystem: AnyObject {
    var isSourceActive: Bool { get }
    func findApplication(for target: LaunchTargetInfo, excludingPID: pid_t?) -> (any ActivationApplication)?
    func yieldActivation(to application: any ActivationApplication)
    func observe(_ action: @escaping @MainActor @Sendable (ApplicationActivationEvent) -> Void) -> () -> Void
}

@MainActor
final class WorkspaceActivationSystem: ApplicationActivationSystem {
    var isSourceActive: Bool { NSApp?.isActive == true }
    private let runningApplications: (String) -> [NSRunningApplication]

    init(runningApplications: @escaping (String) -> [NSRunningApplication] = NSRunningApplication.runningApplications(withBundleIdentifier:)) {
        self.runningApplications = runningApplications
    }

    func findApplication(for target: LaunchTargetInfo, excludingPID: pid_t?) -> (any ActivationApplication)? {
        if excludingPID == nil {
            if let application = target.application { return application }
            if let pid = target.pid { return NSRunningApplication(processIdentifier: pid) }
        }
        let live = runningApplications(target.bundleIdentifier)
            .filter { !$0.isTerminated && $0.processIdentifier != excludingPID }
        if excludingPID != nil { return live.first(where: \.isActive) ?? live.first }
        let candidates = live.filter {
            !target.excludedDiscoveryPIDs.contains($0.processIdentifier)
                && (target.discoveryURL == nil || $0.bundleURL?.resolvingSymlinksInPath() == target.discoveryURL)
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    func yieldActivation(to application: any ActivationApplication) {
        guard let runningApplication = application as? NSRunningApplication else {
            let applicationType = String(reflecting: type(of: application))
            let targetPID = application.processIdentifier
            AppLog.routing.error("Browser focus yield skipped: unexpected application type \(applicationType, privacy: .public), targetPID \(targetPID, privacy: .public)")
            return
        }
        NSApp?.yieldActivation(to: runningApplication)
    }

    func observe(_ action: @escaping @MainActor @Sendable (ApplicationActivationEvent) -> Void) -> () -> Void {
        let workspace = NSWorkspace.shared.notificationCenter
        let activated = workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let event = ApplicationActivationEvent.activated(bundleIdentifier: app?.bundleIdentifier, processIdentifier: app?.processIdentifier ?? -1)
            MainActor.assumeIsolated { action(event) }
        }
        let terminated = workspace.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let event = ApplicationActivationEvent.terminated(bundleIdentifier: app?.bundleIdentifier, processIdentifier: app?.processIdentifier ?? -1)
            MainActor.assumeIsolated { action(event) }
        }
        let launched = workspace.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { action(.changed) }
        }
        let resigned = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: NSApp, queue: .main) { _ in
            MainActor.assumeIsolated { action(.changed) }
        }
        return {
            [activated, terminated, launched].forEach { workspace.removeObserver($0) }
            NotificationCenter.default.removeObserver(resigned)
        }
    }
}

@MainActor
final class NSRunningApplicationActivator: ApplicationActivating {
    static let defaultWarmCeiling: TimeInterval = 2.5

    private let system: any ApplicationActivationSystem
    private let now: @MainActor () -> TimeInterval
    private let schedule: RoutingSchedule
    private let retryWindow: TimeInterval
    private let warmCeiling: TimeInterval
    private let coldCeiling: TimeInterval
    private var pending: [ActivationToken: Request] = [:]

    init(system: any ApplicationActivationSystem = WorkspaceActivationSystem(),
         now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         schedule: @escaping RoutingSchedule = scheduleRoutingDeadline,
         retryWindow: TimeInterval = 2, warmCeiling: TimeInterval = NSRunningApplicationActivator.defaultWarmCeiling,
         coldCeiling: TimeInterval = 5) {
        self.system = system
        self.now = now
        self.schedule = schedule
        self.retryWindow = retryWindow
        self.warmCeiling = warmCeiling
        self.coldCeiling = coldCeiling
    }

    func activate(_ target: LaunchTargetInfo, token: ActivationToken, completion: @escaping (ActivationSettlement) -> Void) {
        let request = Request(system: system, target: target, now: now, retryUntil: now() + retryWindow) { [weak self] result in
            self?.pending[token] = nil
            AppLog.routing.info("Browser activation settled: \(token.value, privacy: .public), result \(String(describing: result), privacy: .public)")
            completion(result)
        }
        pending[token] = request
        request.start(schedule: schedule, retryWindow: retryWindow, ceiling: target.isColdLaunch ? coldCeiling : warmCeiling)
    }

    func releaseManually(token: ActivationToken) { pending[token]?.finish(.manuallyReleased) }

    @MainActor
    private final class Request {
        let system: any ApplicationActivationSystem
        let target: LaunchTargetInfo
        let now: @MainActor () -> TimeInterval
        let retryUntil: TimeInterval
        var completion: ((ActivationSettlement) -> Void)?
        var stopObserving: (() -> Void)?
        var retryTimers: [() -> Void] = []
        var cancelCeiling: (() -> Void)?
        var application: (any ActivationApplication)?
        var coldObservation: ColdLaunchProcessObservation?
        var forwardingRecipients: [NSRunningApplication]
        var acceptedFocusRequest = false
        var observedTargetActivation = false

        init(system: any ApplicationActivationSystem, target: LaunchTargetInfo, now: @escaping @MainActor () -> TimeInterval,
             retryUntil: TimeInterval, completion: @escaping (ActivationSettlement) -> Void) {
            self.system = system
            self.target = target
            self.now = now
            self.retryUntil = retryUntil
            self.completion = completion
            self.coldObservation = target.coldLaunchObservation
            self.forwardingRecipients = target.forwardingRecipients
        }

        func start(schedule: RoutingSchedule, retryWindow: TimeInterval, ceiling: TimeInterval) {
            let ceilingDeadline = now() + ceiling
            stopObserving = system.observe { [weak self] event in self?.reconcile(event) }
            coldObservation?.subscribe { [weak self] record in
                self?.handleChildExit(record)
                self?.reconcile(requestFocus: true)
            }
            // Recheck in the same main-actor turn as subscription. This also covers children
            // which exited before LaunchServices ever registered an NSRunningApplication.
            if let record = coldObservation?.terminationRecord { handleChildExit(record) }
            reconcile(requestFocus: true)
            guard completion != nil else { return }

            cancelCeiling = schedule(max(0, ceilingDeadline - now())) { [weak self] in
                self?.reconcile()
                self?.finish(.settleTimedOut)
            }
            for offset in [0.1, 0.35, 0.85, 1.85] where offset < retryWindow {
                retryTimers.append(schedule(offset) { [weak self] in self?.reconcile(requestFocus: true) })
            }
            retryTimers.append(schedule(retryWindow) { [weak self] in
                self?.stopRetries()
                self?.reconcile()
            })
        }

        private func reconcile(_ event: ApplicationActivationEvent? = nil, requestFocus: Bool = false) {
            guard completion != nil else { return }
            let wasUnbound = application == nil
            if application == nil { application = system.findApplication(for: target, excludingPID: nil) }
            let expectedPID = application?.processIdentifier ?? target.pid
            var shouldRequestFocus = requestFocus || wasUnbound
            let targetExited: Bool
            if case let .terminated(_, pid) = event { targetExited = pid == expectedPID }
            else { targetExited = false }
            if targetExited || application?.isTerminated == true {
                // Process supplies the authoritative status for the cold-to-warm IPC race.
                guard coldObservation == nil else { return }
                handleWorkspaceExit()
                guard completion != nil else { return }
                shouldRequestFocus = true
            }
            if case let .activated(_, pid) = event {
                observedTargetActivation = pid == (application?.processIdentifier ?? target.pid)
            }
            if observedTargetActivation || application?.isActive == true {
                if !system.isSourceActive { finish(.activated) }
                return
            }
            guard shouldRequestFocus, now() < retryUntil, !acceptedFocusRequest, let application else { return }
            system.yieldActivation(to: application)
            acceptedFocusRequest = application.activate(from: .current, options: [.activateAllWindows])
        }

        private func handleWorkspaceExit() {
            let live = forwardingRecipients.filter { !$0.isTerminated }
            forwardingRecipients.removeAll()
            guard let recipient = live.first(where: \.isActive) ?? live.first else {
                finish(.targetExitedEarly)
                return
            }
            application = recipient
            acceptedFocusRequest = false
            observedTargetActivation = false
        }

        private func handleChildExit(_ record: ProcessTerminationRecord) {
            guard completion != nil, let observation = coldObservation else { return }
            observation.unsubscribe()
            coldObservation = nil
            guard record.reason == .exit, record.status == 0,
                  let survivor = system.findApplication(for: target, excludingPID: target.pid),
                  !survivor.isTerminated else {
                finish(.targetExitedEarly)
                return
            }
            application = survivor
            acceptedFocusRequest = false
            observedTargetActivation = false
        }

        private func stopRetries() {
            retryTimers.forEach { $0() }
            retryTimers.removeAll()
        }

        func finish(_ result: ActivationSettlement) {
            guard let completion else { return }
            self.completion = nil
            stopRetries()
            cancelCeiling?()
            cancelCeiling = nil
            stopObserving?()
            stopObserving = nil
            coldObservation?.unsubscribe()
            coldObservation = nil
            completion(result)
        }
    }
}
