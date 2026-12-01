import AppKit
import XCTest
@testable import Eligo

@MainActor
final class ApplicationActivatorTests: XCTestCase {
    func testActivationYieldsToTheTargetBeforeRequestingFocusFromEligo() {
        let f = Fixture()
        f.system.application = ControlledActivationApplication()
        f.system.application?.onActivation = { [weak system = f.system] in XCTAssertEqual(system?.yieldedProcessIdentifiers, [42]) }
        f.start()
        XCTAssertEqual(f.system.application?.activationSourceIdentifiers, [NSRunningApplication.current.processIdentifier])
        XCTAssertEqual(f.system.application?.activationCount, 1)
        f.clock.advance(to: 2)
        XCTAssertEqual(f.system.yieldedProcessIdentifiers, [42])
        XCTAssertEqual(f.system.application?.activationCount, 1)
    }

    func testDelayedDeadlineRecognizesCompletedHandoffWithoutAnotherNotification() {
        for alreadyDiscovered in [false, true] {
            let f = Fixture()
            let application = ControlledActivationApplication()
            if alreadyDiscovered { f.system.application = application }
            f.start()
            f.system.application = application
            application.isActive = true
            f.clock.advanceAfterMainThreadBlock(to: 3)
            XCTAssertEqual(f.results, [.activated])
            XCTAssertEqual(application.activationCount, alreadyDiscovered ? 1 : 0)
            XCTAssertTrue(f.system.observers.isEmpty)
            XCTAssertTrue(f.clock.scheduled.isEmpty)
        }
    }

    func testManualReleaseKeepsItsResultWhenTheTargetIsAlreadyActive() {
        let f = Fixture()
        f.system.application = ControlledActivationApplication()
        let token = f.start()
        f.system.application?.isActive = true
        f.activator.releaseManually(token: token)
        f.activator.releaseManually(token: token)
        f.clock.advance(to: 10)
        XCTAssertEqual(f.results, [.manuallyReleased])
        XCTAssertEqual(f.system.application?.activationCount, 1)
        XCTAssertTrue(f.system.observers.isEmpty)
    }

    func testBlockedMainQueueCannotRetryAfterEitherDeadline() {
        for discovered in [true, false] {
            let f = Fixture()
            let application = ControlledActivationApplication()
            if discovered { f.system.application = application }
            f.start()
            f.system.application = application
            f.clock.advanceAfterMainThreadBlock(to: 3)
            f.system.emit(.activated(bundleIdentifier: "test.browser", processIdentifier: 42))
            XCTAssertEqual(f.results, [.settleTimedOut])
            XCTAssertEqual(application.activationCount, discovered ? 1 : 0)
            XCTAssertTrue(f.system.observers.isEmpty)
        }
    }

    func testReleaseBeforeDiscoveryIgnoresSubsequentProcessExits() {
        let f = Fixture()
        let token = f.start()
        f.activator.releaseManually(token: token)
        f.system.emit(.terminated(bundleIdentifier: "test.browser", processIdentifier: 99))
        f.system.application = ControlledActivationApplication()
        f.system.emit(.terminated(bundleIdentifier: "test.browser", processIdentifier: 42))
        f.clock.advance(to: 10)
        XCTAssertEqual(f.results, [.manuallyReleased])
        XCTAssertEqual(f.system.application?.activationCount, 0)
        XCTAssertTrue(f.system.observers.isEmpty)
    }

    func testKnownPIDRejectsSameBundleEventsBeforeAndAfterSettlement() {
        for wrong in [ApplicationActivationEvent.terminated(bundleIdentifier: "test.browser", processIdentifier: 99),
                      .activated(bundleIdentifier: "test.browser", processIdentifier: 99)] {
            let f = Fixture()
            let token = f.start(pid: 42)
            let staleTicks = f.clock.scheduled.map(\.action)
            let staleObservers = Array(f.system.observers.values)
            f.system.emit(wrong)
            f.clock.advance(to: 2)
            f.system.application = ControlledActivationApplication()
            f.system.emit(wrong)
            XCTAssertTrue(f.results.isEmpty)
            XCTAssertEqual(f.system.observers.count, 1)
            f.system.emit(.activated(bundleIdentifier: "test.browser", processIdentifier: 42))
            f.activator.releaseManually(token: token)
            staleTicks.forEach { $0() }
            staleObservers.forEach { $0(wrong) }
            XCTAssertEqual(f.results, [.activated])
            XCTAssertTrue(f.system.observers.isEmpty)
            XCTAssertEqual(f.system.application?.activationCount, 0)
        }
    }

    func testUnboundTargetIgnoresSameBundleActivationAndExitUntilDiscovery() {
        let f = Fixture()
        f.start(cold: true)
        for pid: pid_t in [99, 100] {
            f.system.emit(.activated(bundleIdentifier: "test.browser", processIdentifier: pid))
            f.system.emit(.terminated(bundleIdentifier: "test.browser", processIdentifier: pid))
        }
        XCTAssertTrue(f.results.isEmpty)
        f.system.application = ControlledActivationApplication()
        f.system.emit(.changed)
        XCTAssertEqual(f.system.yieldedProcessIdentifiers, [42])
        f.system.emit(.terminated(bundleIdentifier: "test.browser", processIdentifier: 99))
        XCTAssertTrue(f.results.isEmpty)
        f.system.emit(.activated(bundleIdentifier: "test.browser", processIdentifier: 42))
        XCTAssertEqual(f.results, [.activated])
    }

    func testTargetActivationWhileEligoIsActiveWaitsForResignationOrCeiling() {
        for resigns in [false, true] {
            let f = Fixture()
            f.system.isSourceActive = true
            f.system.application = ControlledActivationApplication()
            f.start()
            f.system.application?.isActive = true
            f.system.emit(.activated(bundleIdentifier: "test.browser", processIdentifier: 42))
            f.clock.advance(to: 2.49)
            XCTAssertTrue(f.results.isEmpty)
            if resigns {
                f.system.isSourceActive = false
                f.system.emit(.changed)
                XCTAssertEqual(f.results, [.activated])
            }
            f.clock.advance(to: 2.5)
            XCTAssertEqual(f.results, [resigns ? .activated : .settleTimedOut])
            XCTAssertEqual(f.system.yieldedProcessIdentifiers, [42])
        }
    }

    func testReentrantSettlementCannotConsumeANewerToken() {
        let f = Fixture()
        let first = ActivationToken()
        let target = LaunchTargetInfo(pid: 42, bundleIdentifier: "test.browser", isColdLaunch: false)
        f.activator.activate(target, token: first) { result in
            f.results.append(result)
            f.start(pid: 43)
        }
        let stale = Array(f.system.observers.values)
        f.activator.releaseManually(token: first)
        stale.forEach { $0(.activated(bundleIdentifier: "test.browser", processIdentifier: 42)) }
        f.activator.releaseManually(token: first)
        XCTAssertEqual(f.results, [.manuallyReleased])
        XCTAssertEqual(f.system.observers.count, 1)
        f.system.emit(.activated(bundleIdentifier: nil, processIdentifier: 43))
        XCTAssertEqual(f.results, [.manuallyReleased, .activated])
    }

    func testAcceptedRequestReleasesAtTheHardCeilingWithoutFocus() {
        let f = Fixture()
        f.system.application = ControlledActivationApplication()
        f.start()
        f.clock.advance(to: 2)
        XCTAssertTrue(f.results.isEmpty)
        XCTAssertEqual(f.system.observers.count, 1)
        f.clock.advance(to: 2.49)
        XCTAssertTrue(f.results.isEmpty)
        f.clock.advance(to: 2.5)
        XCTAssertEqual(f.results, [.settleTimedOut])
        f.clock.advance(to: 20)
        f.system.emit(.activated(bundleIdentifier: "test.browser", processIdentifier: 42))
        XCTAssertEqual(f.results, [.settleTimedOut])
        XCTAssertEqual(f.system.application?.activationCount, 1)
        XCTAssertTrue(f.system.observers.isEmpty)
    }

    func testManualReleaseOfAcceptedRequestRemovesObserversAndNeverRetries() {
        let f = Fixture()
        f.system.application = ControlledActivationApplication()
        let token = f.start()
        let stale = Array(f.system.observers.values)
        f.activator.releaseManually(token: token)
        f.activator.releaseManually(token: token)
        stale.forEach { $0(.terminated(bundleIdentifier: "test.browser", processIdentifier: 42)) }
        f.clock.advance(to: 20)
        XCTAssertEqual(f.results, [.manuallyReleased])
        XCTAssertEqual(f.system.application?.activationCount, 1)
        XCTAssertTrue(f.system.observers.isEmpty)
    }

    func testNeverDiscoveredTargetReleasesAtItsColdOrWarmCeiling() {
        for cold in [false, true] {
            let f = Fixture()
            f.start(cold: cold)
            f.clock.advance(to: 2)
            XCTAssertTrue(f.results.isEmpty)
            let ceiling = cold ? 5.0 : 2.5
            f.clock.advance(to: ceiling - 0.01)
            XCTAssertTrue(f.results.isEmpty)
            f.clock.advance(to: ceiling)
            XCTAssertEqual(f.results, [.settleTimedOut])
            f.system.emit(.activated(bundleIdentifier: "test.browser", processIdentifier: 42))
            XCTAssertEqual(f.results, [.settleTimedOut])
        }
    }

    func testWarmActiveBrowserCompletesWithoutRequestOrRetryWindow() {
        let f = Fixture()
        f.system.application = ControlledActivationApplication()
        f.system.application?.isActive = true
        f.start()
        XCTAssertEqual(f.results, [.activated])
        XCTAssertEqual(f.clock.now, 0)
        f.clock.advance(to: 10)
        XCTAssertEqual(f.system.application?.activationCount, 0)
        XCTAssertTrue(f.system.observers.isEmpty)
    }

    func testRefusedActivationCanRetryButAcceptedRequestCannot() {
        let f = Fixture()
        f.system.application = ControlledActivationApplication()
        f.system.application?.activationResults = [false, true]
        f.start()
        f.clock.advance(to: 1.9)
        XCTAssertEqual(f.system.application?.activationCount, 2)
        f.system.emit(.activated(bundleIdentifier: "test.browser", processIdentifier: 42))
        f.clock.advance(to: 10)
        XCTAssertEqual(f.results, [.activated])
        XCTAssertEqual(f.system.application?.activationCount, 2)
    }

    func testManualReleaseBeforeDiscoveryInvalidatesAlreadyScheduledTicks() {
        let f = Fixture()
        let token = f.start()
        let stale = f.clock.scheduled.map(\.action)
        f.activator.releaseManually(token: token)
        f.system.application = ControlledActivationApplication()
        stale.forEach { $0() }
        XCTAssertEqual(f.system.application?.activationCount, 0)
        XCTAssertEqual(f.results, [.manuallyReleased])
    }

    func testColdStartWaitsForObservedFocusTransferAndFinishesEarly() {
        let f = Fixture()
        let token = f.start(cold: true)
        f.clock.advance(to: 0.1)
        f.system.application = ControlledActivationApplication()
        f.clock.advance(to: 0.35)
        XCTAssertEqual(f.system.application?.activationCount, 1)
        XCTAssertTrue(f.results.isEmpty)
        f.system.emit(.activated(bundleIdentifier: "test.browser", processIdentifier: 42))
        f.activator.releaseManually(token: token)
        f.clock.advance(to: 10)
        XCTAssertEqual(f.results, [.activated])
        XCTAssertEqual(f.system.application?.activationCount, 1)
    }

    func testColdChildExitBeforeAndAfterSubscriptionSettlesOrRebindsExactlyOnce() {
        for before in [true, false] {
            for status in [ProcessTerminationRecord(reason: .exit, status: 0), .init(reason: .exit, status: 7), .init(reason: .uncaughtSignal, status: 9)] {
                for survivorActive in [nil, false, true] as [Bool?] {
                    let f = Fixture()
                    let observation = ColdLaunchProcessObservation()
                    if let survivorActive {
                        f.system.application = ControlledActivationApplication(processIdentifier: 88)
                        f.system.application?.isActive = survivorActive
                    }
                    if before { observation.record(status) }
                    f.start(pid: 42, cold: true, observation: observation)
                    if !before {
                        f.system.emit(.terminated(bundleIdentifier: "test.browser", processIdentifier: 42))
                        XCTAssertTrue(f.results.isEmpty, "Wait for the child's exit status when Workspace reports termination first")
                        observation.record(status)
                    }
                    let rebound = status.reason == .exit && status.status == 0 && survivorActive != nil
                    if rebound, survivorActive == false {
                        XCTAssertTrue(f.results.isEmpty)
                        XCTAssertEqual(f.system.application?.activationCount, 1)
                        f.system.emit(.activated(bundleIdentifier: "test.browser", processIdentifier: 42))
                        XCTAssertTrue(f.results.isEmpty)
                        f.system.emit(.activated(bundleIdentifier: "test.browser", processIdentifier: 88))
                    }
                    observation.record(.init(reason: .exit, status: 42))
                    XCTAssertEqual(observation.terminationRecord, status)
                    f.clock.advance(to: 20)
                    XCTAssertEqual(f.results, [rebound ? .activated : .targetExitedEarly])
                    XCTAssertTrue(f.system.observers.isEmpty)
                }
            }
        }
    }

    @MainActor
    private final class Fixture {
        let system = ControlledActivationSystem()
        let clock = ActivationTestClock()
        lazy var activator = NSRunningApplicationActivator(system: system, now: { [clock] in clock.now }, schedule: clock.schedule)
        var results: [ActivationSettlement] = []
        @discardableResult
        func start(pid: pid_t? = nil, cold: Bool = false, observation: ColdLaunchProcessObservation? = nil) -> ActivationToken {
            let token = ActivationToken()
            activator.activate(LaunchTargetInfo(pid: pid, bundleIdentifier: "test.browser", isColdLaunch: cold,
                                                coldLaunchObservation: observation), token: token) { [weak self] in self?.results.append($0) }
            return token
        }
    }
}

@MainActor
final class ControlledActivationApplication: ActivationApplication {
    let processIdentifier: pid_t
    init(processIdentifier: pid_t = 42) { self.processIdentifier = processIdentifier }
    var isActive = false
    var isTerminated = false
    var activationResults = [true]
    var activationCount = 0
    var activationSourceIdentifiers: [pid_t] = []
    var onActivation: (() -> Void)?
    func activate(from application: NSRunningApplication, options: NSApplication.ActivationOptions) -> Bool {
        activationSourceIdentifiers.append(application.processIdentifier)
        onActivation?()
        activationCount += 1
        return activationResults.isEmpty ? false : activationResults.removeFirst()
    }
}

@MainActor
final class ControlledActivationSystem: ApplicationActivationSystem {
    var isSourceActive = false
    var application: ControlledActivationApplication?
    var preferredApplications: [pid_t: ControlledActivationApplication] = [:]
    var yieldedProcessIdentifiers: [pid_t] = []
    var observers: [UUID: @MainActor @Sendable (ApplicationActivationEvent) -> Void] = [:]
    func yieldActivation(to application: any ActivationApplication) {
        yieldedProcessIdentifiers.append(application.processIdentifier)
    }
    func findApplication(for target: LaunchTargetInfo, excludingPID: pid_t?) -> (any ActivationApplication)? {
        if let pid = target.pid, excludingPID == nil {
            return preferredApplications[pid] ?? (application?.processIdentifier == pid ? application : nil)
        }
        guard let application, !application.isTerminated, application.processIdentifier != excludingPID else { return nil }
        return application
    }
    func observe(_ action: @escaping @MainActor @Sendable (ApplicationActivationEvent) -> Void) -> () -> Void {
        let id = UUID()
        observers[id] = action
        return { [weak self] in self?.observers[id] = nil }
    }
    func emit(_ event: ApplicationActivationEvent) {
        Array(observers.values).forEach { $0(event) }
    }
}

@MainActor
final class ActivationTestClock {
    var now: TimeInterval = 0
    struct Scheduled {
        let id: UUID
        let deadline: TimeInterval
        let action: @MainActor () -> Void
    }
    var scheduled: [Scheduled] = []
    var cancelled: Set<UUID> = []
    func schedule(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> () -> Void {
        let id = UUID()
        scheduled.append(Scheduled(id: id, deadline: now + delay, action: action))
        return { [weak self] in self?.cancelled.insert(id) }
    }
    func advance(to end: TimeInterval) {
        while let next = scheduled.filter({ $0.deadline <= end }).min(by: { $0.deadline < $1.deadline }) {
            scheduled.removeAll { $0.id == next.id }
            now = next.deadline
            if !cancelled.contains(next.id) { next.action() }
        }
        now = end
    }
    func advanceAfterMainThreadBlock(to end: TimeInterval) {
        now = end
        while let next = scheduled.filter({ $0.deadline <= end }).min(by: { $0.deadline < $1.deadline }) {
            scheduled.removeAll { $0.id == next.id }
            if !cancelled.contains(next.id) { next.action() }
        }
    }
}
