import Foundation

@MainActor
protocol BrowserChoosing: AnyObject {
    var isInFront: Bool { get }
    func bringToFront()

    func present(
        link: IncomingLink,
        destinations: [OpenDestination],
        recentBrowserID: Browser.ID?,
        routingHint: ChooserRoutingHint?,
        showsMayHaveBeenOpenedWarning: Bool,
        onRescan: (() -> Void)?,
        onCreateRule: ((String, OpenDestination) -> Void)?,
        completion: @escaping (OpenDestination?) -> Void
    )

    func presentRecovery(
        link: IncomingLink, message: String, actions: [ChooserRecoveryAction], copyAndOpenSettings: ChooserRecoveryAction,
        preservingFocusOf browser: Browser?,
        onCancel: @escaping @MainActor @Sendable () -> Void
    )
}

@MainActor
protocol DestinationLaunching: AnyObject {
    func open(_ url: URL, in destination: OpenDestination, token: LaunchToken,
              completion: @escaping @MainActor @Sendable (LaunchOutcome) -> Void)
}

extension ChooserWindowController: BrowserChoosing {}

@MainActor
final class LinkRoutingCoordinator {
    private let browserRepository: BrowserRepository
    private let destinationLauncher: any DestinationLaunching
    private let activator: any ApplicationActivating
    private let editorContext: () -> UserInteractionContext
    private let chooser: any BrowserChoosing
    private let routingPolicy: RoutingPolicy
    private let routingPreferencesStore: RoutingPreferencesStore
    private let appLanguageStore: AppLanguageStore
    private let destinationCatalog: @Sendable ([Browser]) -> DestinationCatalog
    private let onOpenSettings: @MainActor @Sendable () -> Void
    private let onCreateRule: ((String, OpenDestination, @escaping (OpenDestinationID?) -> Void) -> Void)?
    private let now: @MainActor () -> TimeInterval
    private let schedule: RoutingSchedule

    init(
        browserRepository: BrowserRepository,
        destinationLauncher: any DestinationLaunching,
        chooser: any BrowserChoosing,
        activator: any ApplicationActivating = NSRunningApplicationActivator(),
        routingPolicy: RoutingPolicy = RoutingPolicy(),
        routingPreferencesStore: RoutingPreferencesStore,
        appLanguageStore: AppLanguageStore,
        destinationCatalog: @escaping @Sendable ([Browser]) -> DestinationCatalog = { DestinationCatalog(enabledBrowsers: $0) },
        now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        schedule: @escaping RoutingSchedule = scheduleRoutingDeadline,
        editorContext: (() -> UserInteractionContext)? = nil,
        onOpenSettings: @escaping @MainActor @Sendable () -> Void,
        onCreateRule: ((String, OpenDestination, @escaping (OpenDestinationID?) -> Void) -> Void)? = nil
    ) {
        self.browserRepository = browserRepository
        self.destinationLauncher = destinationLauncher
        self.chooser = chooser
        self.activator = activator
        self.editorContext = editorContext ?? { UserInteractionContext(.ruleEditor, isInFront: { false }, bringToFront: onOpenSettings) }
        self.routingPolicy = routingPolicy
        self.routingPreferencesStore = routingPreferencesStore
        self.appLanguageStore = appLanguageStore
        self.destinationCatalog = destinationCatalog
        self.now = now
        self.schedule = schedule
        self.onOpenSettings = onOpenSettings
        self.onCreateRule = onCreateRule
    }

    @discardableResult
    func route(_ request: RoutingRequest) -> Task<Void, Never> {
        let link = request.link
        return Task { [weak self] in
            await withTaskCancellationHandler {
                guard let self, !Task.isCancelled else { request.finish(); return }
                let settings = self.routingPreferencesStore.settings
                let plan = self.routingPolicy.basePlan(for: link.url, settings: settings)
                guard self.refresh(for: request) else { return }
                let target: OpenDestinationID?
                switch plan {
                case .choose: target = nil
                case let .open(id, _): target = settings.alwaysShowChooser || request.explicitDecisionRequired ? nil : id
                }
                if self.needsDiscovery(for: target), let scan = self.browserRepository.discoveryTask {
                    guard await self.waitForDiscovery(scan, request: request, recoveryPlan: plan) else { return }
                } else if self.browserRepository.enabledBrowsers.isEmpty, !self.browserRepository.discoveryResult.wasAccepted {
                    self.presentBrowserOperationFailure(self.browserRepository.discoveryResult, for: request)
                    return
                }
                guard !Task.isCancelled, !request.finished else { request.finish(); return }
                self.presentRoutedLink(request, plan: plan)
            } onCancel: {
                Task { @MainActor in request.finish() }
            }
        }
    }

    private var catalog: DestinationCatalog { destinationCatalog(browserRepository.enabledBrowsers) }

    private func needsDiscovery(for target: OpenDestinationID?) -> Bool {
        if let target { return catalog.destination(for: target) == nil }
        return browserRepository.enabledBrowsers.isEmpty
    }

    private func refresh(for request: RoutingRequest) -> Bool {
        guard !request.finished else { return false }
        let result = browserRepository.refreshInstallations()
        guard result.wasAccepted else {
            presentBrowserOperationFailure(result, for: request)
            return false
        }
        return true
    }

    private func presentRoutedLink(_ request: RoutingRequest, plan: RoutingPlan) {
        guard refresh(for: request) else { return }
        switch browserRepository.availability {
        case .ready:
            // Keep the original target ID while honoring a newer chooser override.
            if routingPreferencesStore.settings.alwaysShowChooser {
                presentBrowserChooser(for: request)
                return
            }
            switch plan {
            case .choose: presentBrowserChooser(for: request)
            case let .open(id, _):
                if request.explicitDecisionRequired { presentBrowserChooser(for: request) }
                else { open(request, destinationID: id, recordsManualSelection: false) }
            }
        case let .allDisabled(suggestedBrowser):
            presentRecovery(
                message: appLanguageStore.format("No browsers are enabled. Enable %@ to continue.", suggestedBrowser.name),
                primaryTitle: appLanguageStore.format("Enable %@", suggestedBrowser.name),
                for: request
            ) { [weak self] in
                guard let self else { request.finish(); return }
                let result = browserRepository.setEnabled(true, for: suggestedBrowser.id)
                if result.wasAccepted { presentRoutedLink(request, plan: plan) }
                else { presentBrowserOperationFailure(result, for: request) }
            }
        case .configurationUnreadable:
            presentBrowserOperationFailure(.storageFailure(.unreadableConfiguration), for: request)
        case .noneDetected:
            presentDiscoveryRecovery(for: request, plan: plan)
        }
    }

    private func presentDiscoveryRecovery(for request: RoutingRequest, plan: RoutingPlan) {
        presentRecovery(
            message: appLanguageStore.text("No browser apps were found. Rescan or add one in Settings."),
            primaryTitle: appLanguageStore.text("Rescan"), for: request
        ) { [weak self] in
            guard let self else { request.finish(); return }
            rescan(for: request, plan: plan)
        }
    }

    private func rescan(for request: RoutingRequest, plan: RoutingPlan) {
        request.enter(.preparingScan)
        request.discoveryDeadline = nil
        let scan = browserRepository.rescan()
        Task { [weak self] in
            guard let self else { request.finish(); return }
            if await waitForDiscovery(scan, request: request, recoveryPlan: plan) {
                presentRoutedLink(request, plan: plan)
            }
        }
    }

    private func presentBrowserOperationFailure(_ result: BrowserMutationResult, for request: RoutingRequest) {
        presentRecovery(message: result.message(using: appLanguageStore), for: request)
    }

    private func presentBrowserChooser(for request: RoutingRequest, afterScanTimeout plan: RoutingPlan? = nil) {
        guard refresh(for: request) else { return }
        let destinations = catalog.destinations.filter { $0.mode.supports(request.link.url) }
        if destinations.isEmpty, plan == nil {
            let fallbackPlan = RoutingPlan.choose(reason: .noMatchingRule)
            if let scan = browserRepository.discoveryTask {
                request.enter(.preparingScan)
                Task { [weak self] in
                    guard let self else { request.finish(); return }
                    if await waitForDiscovery(scan, request: request, recoveryPlan: fallbackPlan) {
                        presentRoutedLink(request, plan: fallbackPlan)
                    }
                }
            } else {
                presentRoutedLink(request, plan: fallbackPlan)
            }
            return
        }
        let context = panelContext(.chooser)
        request.enter(.awaitingUser(context))
        let createRule: ((String, OpenDestination) -> Void)? = onCreateRule.map { requestRuleCreation in
            { [weak self] host, destination in
                guard request.isAwaiting(context) else { return }
                guard let self else { request.finish(); return }
                let editor = editorContext()
                request.enter(.awaitingUser(editor))
                requestRuleCreation(host, destination) { [weak self] savedDestinationID in
                    guard request.isAwaiting(editor) else { return }
                    guard let self else { request.finish(); return }
                    request.enter(.preparingScan)
                    request.discoveryDeadline = nil
                    if let savedDestinationID {
                        open(request, destinationID: savedDestinationID, recordsManualSelection: true)
                    } else {
                        presentBrowserChooser(for: request)
                    }
                }
            }
        }
        let rescanAction: (() -> Void)? = plan.map { plan in
            { [weak self] in
                guard request.isAwaiting(context) else { return }
                guard let self else { request.finish(); return }
                rescan(for: request, plan: plan)
            }
        }
        chooser.present(
            link: request.link, destinations: destinations,
            recentBrowserID: browserRepository.recentBrowserIdentifier,
            routingHint: routingPolicy.chooserHint(for: request.link.url, settings: routingPreferencesStore.settings),
            showsMayHaveBeenOpenedWarning: request.explicitDecisionRequired,
            onRescan: destinations.isEmpty ? rescanAction : nil, onCreateRule: createRule
        ) { [weak self] destination in
            guard request.isAwaiting(context) else { return }
            guard let self, let destination else { request.finish(); return }
            request.enter(.preparingScan)
            request.discoveryDeadline = nil
            open(request, destinationID: destination.id, recordsManualSelection: true)
        }
    }

    private func panelContext(_ surface: UserInteractionSurface) -> UserInteractionContext {
        UserInteractionContext(surface, isInFront: { [weak chooser] in chooser?.isInFront == true },
                               bringToFront: { [weak chooser] in chooser?.bringToFront() })
    }

    private func presentUnavailableDestinationRecovery(_ id: OpenDestinationID, for request: RoutingRequest) {
        presentRecovery(
            message: appLanguageStore.format("Saved destination %@ is unavailable.", id.browserID),
            primaryTitle: appLanguageStore.text("Choose Another Browser"), for: request
        ) { [weak self] in
            guard let self else { request.finish(); return }
            // Rebuild the chooser when the user acts, not from a captured catalog.
            request.discoveryDeadline = nil
            presentBrowserChooser(for: request)
        }
    }

    private func open(
        _ request: RoutingRequest,
        destinationID: OpenDestinationID,
        recordsManualSelection: Bool,
        mayWait: Bool = true
    ) {
        guard refresh(for: request) else { return }
        guard let destination = catalog.destination(for: destinationID) else {
            if mayWait, let scan = browserRepository.discoveryTask {
                Task { [weak self] in
                    guard let self else { request.finish(); return }
                    if await waitForDiscovery(scan, request: request) {
                        open(request, destinationID: destinationID, recordsManualSelection: recordsManualSelection, mayWait: false)
                    }
                }
            } else {
                presentUnavailableDestinationRecovery(destinationID, for: request)
            }
            return
        }
        let token = LaunchToken()
        request.enter(.launching(token))
        destinationLauncher.open(request.link.url, in: destination, token: token) { [weak self] outcome in
            guard case .launching(token) = request.phase else { return }
            guard let self else { request.finish(); return }
            switch outcome {
            case let .accepted(target):
                let activation = ActivationToken()
                request.enter(.settlingActivation(activation))
                activator.activate(target, token: activation) { [weak self] settlement in
                    guard case .settlingActivation(activation) = request.phase else { return }
                    guard let self else { request.finish(); return }
                    switch settlement {
                    case .targetExitedEarly:
                        presentLaunchRecovery(for: request, destination: destination, recordsManualSelection: recordsManualSelection,
                                              unknown: .targetExitedBeforeActivation, termination: target.coldLaunchObservation?.terminationRecord)
                    case .activated, .manuallyReleased, .settleTimedOut, .notRequired:
                        if recordsManualSelection { browserRepository.recordSelection(destination.browser) }
                        request.finish(afterFocusHandoff: settlement == .activated)
                    }
                }
            case let .failedBeforeDelivery(reason):
                AppLog.routing.error("Browser rejected launch before delivery: \(String(describing: reason), privacy: .public)")
                presentLaunchRecovery(for: request, destination: destination, recordsManualSelection: recordsManualSelection)
            case let .deliveryUnknown(reason):
                presentLaunchRecovery(for: request, destination: destination, recordsManualSelection: recordsManualSelection, unknown: reason)
            }
        }
    }

    private func presentLaunchRecovery(for request: RoutingRequest, destination: OpenDestination,
                                       recordsManualSelection: Bool, unknown: UnknownDeliveryReason? = nil,
                                       termination: ProcessTerminationRecord? = nil) {
        if unknown != nil {
            request.markMayHaveBeenOpened()
        }
        var message: String
        if let unknown {
            message = appLanguageStore.format(destination.mode == .privateBrowsing
                ? "Could not confirm whether %@ opened the link in Private mode."
                : "Could not confirm whether %@ opened the link in Normal mode.", destination.browser.name)
            var diagnostic = unknown
            if let termination, termination.reason == .uncaughtSignal { diagnostic = .processTerminatedBySignal(signal: termination.status) }
            else if let termination, termination.status != 0 { diagnostic = .processExitedUnconfirmed(exitCode: termination.status) }
            switch diagnostic {
            case let .processExitedUnconfirmed(code): message += " " + appLanguageStore.format("Exit code %d.", code)
            case let .processTerminatedBySignal(signal): message += " " + appLanguageStore.format("Terminated by signal %d.", signal)
            case let .workspaceError(domain, code): message += " " + appLanguageStore.format("System error %@ (%ld).", domain, code)
            default: break
            }
        } else {
            message = appLanguageStore.format(destination.mode == .privateBrowsing
                ? "%@ could not be opened in Private mode." : "%@ could not be opened.", destination.browser.name)
        }
        let timedOut = unknown == .workspaceCallbackTimedOut || unknown == .forwardProcessTimedOut
        presentRecovery(message: message, primaryTitle: appLanguageStore.text(unknown == nil ? "Try Again" : "Open Again"),
                        for: request, primaryIsDefault: unknown == nil, offersChooser: true,
                        preservingFocusOf: timedOut ? destination.browser : nil) { [weak self] in
            guard let self else { request.finish(); return }
            open(request, destinationID: destination.id, recordsManualSelection: recordsManualSelection)
        }
    }

    private func presentRecovery(
        message: String, primaryTitle: String? = nil, for request: RoutingRequest,
        primaryIsDefault: Bool = true, offersChooser: Bool = false, preservingFocusOf browser: Browser? = nil,
        action: (@MainActor () -> Void)? = nil
    ) {
        guard !request.finished else { return }
        let context = panelContext(.recovery)
        request.enter(.awaitingUser(context))
        func recoveryAction(_ title: String, isDefault: Bool = false, _ body: @escaping @MainActor () -> Void) -> ChooserRecoveryAction {
            ChooserRecoveryAction(title: title, isDefault: isDefault) {
                guard request.isAwaiting(context) else { return }
                request.enter(.preparingScan)
                request.discoveryDeadline = nil
                body()
            }
        }
        var actions: [ChooserRecoveryAction] = []
        if let primaryTitle, let action { actions.append(recoveryAction(primaryTitle, isDefault: primaryIsDefault, action)) }
        if offersChooser {
            actions.append(recoveryAction(appLanguageStore.text("Choose Another Browser"), isDefault: !primaryIsDefault) { [weak self] in
                guard let self else { request.finish(); return }
                presentBrowserChooser(for: request)
            })
        }
        let settings = ChooserRecoveryAction(title: appLanguageStore.text("Copy Link and Open Settings"), isDefault: actions.isEmpty) { [weak self] in
            guard request.isAwaiting(context) else { return }
            self?.onOpenSettings()
            request.finish()
        }
        chooser.presentRecovery(link: request.link, message: message, actions: actions, copyAndOpenSettings: settings,
                                preservingFocusOf: browser) {
            if request.isAwaiting(context) { request.finish() }
        }
    }

    private func waitForDiscovery(
        _ scan: Task<BrowserMutationResult, Never>, request: RoutingRequest,
        recoveryPlan: RoutingPlan = .choose(reason: .noMatchingRule)
    ) async -> Bool {
        guard !request.finished else { return false }
        request.enter(.preparingScan)
        let deadline = request.discoveryDeadline ?? (now() + 2)
        request.discoveryDeadline = deadline
        let waiter = ScanWait()
        request.cancelWait = { waiter.finish(.cancelled) }
        let observedOutcome = await waiter.value(for: scan, delay: max(0, deadline - now()), schedule: schedule)
        request.cancelWait = nil
        guard !request.finished, !Task.isCancelled else { request.finish(); return false }
        let outcome: ScanWait.Outcome
        if case let .completed(result) = observedOutcome, result.wasAccepted, now() >= deadline {
            outcome = .timedOut
        } else {
            outcome = observedOutcome
        }
        switch outcome {
        case let .completed(result):
            guard result.wasAccepted else { presentBrowserOperationFailure(result, for: request); return false }
            return true
        case .timedOut:
            presentBrowserChooser(for: request, afterScanTimeout: recoveryPlan)
            return false
        case .cancelled:
            request.finish()
            return false
        }
    }

    /// Race an uncancellable scanner without making a task group await its loser.
    @MainActor
    private final class ScanWait {
        enum Outcome {
            case completed(BrowserMutationResult)
            case timedOut
            case cancelled
        }
        private var continuation: CheckedContinuation<Outcome, Never>?
        private var cancelTimer: (() -> Void)?

        func value(
            for scan: Task<BrowserMutationResult, Never>, delay: TimeInterval,
            schedule: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void
        ) async -> Outcome {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                cancelTimer = schedule(delay) { [weak self] in self?.finish(.timedOut) }
                Task { [weak self] in
                    let result = await scan.value
                    self?.finish(.completed(result))
                }
            }
        }

        func finish(_ outcome: Outcome) {
            guard let continuation else { return }
            self.continuation = nil
            cancelTimer?()
            cancelTimer = nil
            continuation.resume(returning: outcome)
        }
    }
}
