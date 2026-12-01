import AppKit

struct RequestID: Hashable, Sendable { let value = UUID() }
struct LaunchToken: Hashable, Sendable { let value = UUID() }
struct ActivationToken: Hashable, Sendable { let value = UUID() }

typealias RoutingSchedule = @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void

@MainActor
func scheduleRoutingDeadline(after delay: TimeInterval, action: @escaping @MainActor () -> Void) -> () -> Void {
    let item = DispatchWorkItem { MainActor.assumeIsolated { action() } }
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    return { item.cancel() }
}

struct ProcessTerminationRecord: Sendable, Equatable {
    let reason: Process.TerminationReason
    let status: Int32
}

/// The child can exit before the activator subscribes, or long after the URL was accepted.
@MainActor
final class ColdLaunchProcessObservation: Equatable {
    private(set) var terminationRecord: ProcessTerminationRecord?
    private var subscriber: ((ProcessTerminationRecord) -> Void)?

    func subscribe(_ action: @escaping (ProcessTerminationRecord) -> Void) { subscriber = action }
    func unsubscribe() { subscriber = nil }

    func record(_ termination: ProcessTerminationRecord) {
        guard terminationRecord == nil else { return }
        terminationRecord = termination
        subscriber?(termination)
    }

    nonisolated static func == (lhs: ColdLaunchProcessObservation, rhs: ColdLaunchProcessObservation) -> Bool {
        lhs === rhs
    }
}

struct LaunchTargetInfo: Equatable {
    let application: NSRunningApplication?
    let pid: pid_t?
    let bundleIdentifier: String
    let discoveryURL: URL?
    let excludedDiscoveryPIDs: Set<pid_t>
    let isColdLaunch: Bool
    let coldLaunchObservation: ColdLaunchProcessObservation?
    let forwardingRecipients: [NSRunningApplication]

    init(application: NSRunningApplication? = nil, pid: pid_t? = nil, bundleIdentifier: String,
         isColdLaunch: Bool, coldLaunchObservation: ColdLaunchProcessObservation? = nil,
         forwardingRecipients: [NSRunningApplication] = [], discoveryURL: URL? = nil,
         excludedDiscoveryPIDs: Set<pid_t> = []) {
        self.application = application
        self.pid = pid ?? application?.processIdentifier
        self.bundleIdentifier = bundleIdentifier
        self.discoveryURL = discoveryURL?.resolvingSymlinksInPath()
        self.excludedDiscoveryPIDs = excludedDiscoveryPIDs
        self.isColdLaunch = isColdLaunch
        self.coldLaunchObservation = coldLaunchObservation
        self.forwardingRecipients = forwardingRecipients
    }
}

enum LaunchOutcome: Equatable {
    case accepted(LaunchTargetInfo)
    case failedBeforeDelivery(LaunchFailureReason)
    case deliveryUnknown(UnknownDeliveryReason)
}

enum LaunchFailureReason: Sendable, Equatable {
    case destinationUnavailable
    case invalidURLFormat
    case preDeliveryCheckFailed(detail: String)
    case launchServicesRejected(domain: String, code: Int)
    case processSpawnFailed(errorCode: Int)
}

enum UnknownDeliveryReason: Sendable, Equatable {
    case workspaceCallbackTimedOut
    case workspaceError(domain: String, code: Int)
    case forwardProcessTimedOut
    case processExitedUnconfirmed(exitCode: Int32)
    case processTerminatedBySignal(signal: Int32)
    case targetExitedBeforeActivation
}
