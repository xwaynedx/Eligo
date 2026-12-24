import Foundation

enum UserInteractionSurface { case chooser, recovery, ruleEditor }

@MainActor
final class UserInteractionContext {
    let surface: UserInteractionSurface
    let isInFront: () -> Bool
    let bringToFront: () -> Void

    init(_ surface: UserInteractionSurface, isInFront: @escaping () -> Bool, bringToFront: @escaping () -> Void) {
        self.surface = surface
        self.isInFront = isInFront
        self.bringToFront = bringToFront
    }
}

enum RequestPhase {
    case preparingScan
    case awaitingUser(UserInteractionContext)
    case launching(LaunchToken)
    case settlingActivation(ActivationToken)
    case finished
}

@MainActor
final class RoutingRequest {
    let id: RequestID
    private(set) var link: IncomingLink
    let explicitDecisionRequired: Bool
    let isQueueContinuation: Bool
    private(set) var phase: RequestPhase = .preparingScan
    private var completion: (@MainActor () -> Void)?
    private let phaseChanged: @MainActor () -> Void
    var discoveryDeadline: TimeInterval?
    var cancelWait: (() -> Void)?
    var finished: Bool { completion == nil }

    init(id: RequestID = RequestID(), link: IncomingLink, explicitDecisionRequired: Bool = false,
         isQueueContinuation: Bool = false,
         phaseChanged: @escaping @MainActor () -> Void = {},
         completion: @escaping @MainActor () -> Void) {
        self.id = id
        self.link = link
        self.explicitDecisionRequired = explicitDecisionRequired
        self.isQueueContinuation = isQueueContinuation
        self.phaseChanged = phaseChanged
        self.completion = completion
    }

    func markMayHaveBeenOpened() {
        link = link.markingMayHaveBeenOpened()
    }

    func enter(_ phase: RequestPhase) {
        guard !finished else { return }
        self.phase = phase
        phaseChanged()
    }

    func isAwaiting(_ context: UserInteractionContext) -> Bool {
        guard case let .awaitingUser(current) = phase else { return false }
        return current === context
    }

    func finish() { finish(afterFocusHandoff: false) }

    func finish(afterFocusHandoff: Bool) {
        guard let completion else { return }
        self.completion = nil
        phase = .finished
        cancelWait?()
        cancelWait = nil
        if afterFocusHandoff {
            // Keep the router's active slot until AppKit has returned from the focus notification.
            phaseChanged()
            DispatchQueue.main.async(execute: completion)
        } else {
            completion()
        }
    }
}

@MainActor
final class URLRouter {
    typealias URLHandler = (RoutingRequest) -> Void

    let deferredLinkStore: DeferredLinkStore
    private var pendingLinks: [IncomingLink] = []
    private var active: RoutingRequest?
    var activeRequestID: RequestID? { active?.id }
    var phase: RequestPhase? { active?.phase }
    var pendingCount: Int { pendingLinks.count }
    var stateChanged: (() -> Void)?
    private var handler: URLHandler?

    init(deferredLinkStore: DeferredLinkStore = DeferredLinkStore()) {
        self.deferredLinkStore = deferredLinkStore
    }

    func setHandler(_ handler: URLHandler?) {
        self.handler = handler
        processNextIfNeeded()
    }

    @discardableResult
    func deferLink(_ link: IncomingLink) -> DeferredLink {
        let deferred = deferredLinkStore.add(link)
        stateChanged?()
        return deferred
    }

    func clearDeferredLinks(_ ids: Set<DeferredID>) {
        deferredLinkStore.remove(ids)
        stateChanged?()
    }

    @discardableResult
    func recallDeferredLink(id: DeferredID) -> Bool {
        guard active == nil, handler != nil, let deferred = deferredLinkStore.consume(id) else { return false }
        start(deferred.link, explicitDecisionRequired: true)
        stateChanged?()
        return true
    }

    func route(_ link: IncomingLink) {
        guard Self.isSupported(link.url) else {
            AppLog.routing.warning("Ignored unsupported URL: \(link.url.absoluteString, privacy: .private)")
            return
        }

        AppLog.routing.info("Received URL: \(link.url.absoluteString, privacy: .private) from \(link.source?.logDescription ?? "local file", privacy: .public)")
        AppLog.routing.info("URL enqueued: \(link.url.absoluteString, privacy: .private)")
        pendingLinks.append(link)
        processNextIfNeeded()
        stateChanged?()
    }

    private func processNextIfNeeded(continuingQueue: Bool = false) {
        guard active == nil, !pendingLinks.isEmpty, handler != nil else { return }
        start(pendingLinks.removeFirst(), isQueueContinuation: continuingQueue)
    }

    private func start(_ link: IncomingLink, explicitDecisionRequired: Bool = false, isQueueContinuation: Bool = false) {
        guard let handler else { return }
        let id = RequestID()
        let request = RoutingRequest(id: id, link: link, explicitDecisionRequired: explicitDecisionRequired,
                                     isQueueContinuation: isQueueContinuation, phaseChanged: { [weak self] in
            self?.stateChanged?()
        }) { [weak self] in self?.finishRequestIfNeeded(requestID: id) }
        active = request
        handler(request)
    }

    private func finishRequestIfNeeded(requestID: RequestID) {
        guard activeRequestID == requestID else { return }
        active = nil
        // A successor may have arrived while the previous browser was activating.
        processNextIfNeeded(continuingQueue: true)
        stateChanged?()
    }

    static func isSupported(_ url: URL) -> Bool {
        url.isSupportedLink
    }
}
