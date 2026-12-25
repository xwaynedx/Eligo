import AppKit
import XCTest
@testable import Eligo

@MainActor
final class ApplicationPresentationControllerTests: XCTestCase {
    func testBackgroundModeUsesAccessoryPolicy() {
        let application = RecordingApplication(activationPolicy: .regular)
        let controller = ApplicationPresentationController(application: application)

        controller.enterBackgroundMode()

        XCTAssertEqual(application.requestedPolicies, [.accessory])
        XCTAssertEqual(application.activationPolicy(), .accessory)
        XCTAssertTrue(application.activationRequests.isEmpty)
    }

    func testShowingSettingsUsesRegularPolicyAndActivatesApplication() {
        let application = RecordingApplication(activationPolicy: .accessory)
        let controller = ApplicationPresentationController(application: application)

        controller.settingsWillShow()

        XCTAssertEqual(application.requestedPolicies, [.regular])
        XCTAssertEqual(application.activationPolicy(), .regular)
        XCTAssertEqual(application.activationRequests, [true])

        controller.settingsWillShow()
        XCTAssertEqual(application.requestedPolicies, [.regular])
        XCTAssertEqual(application.activationRequests, [true, true])
    }

    func testClosingSettingsRestoresAccessoryPolicy() {
        let application = RecordingApplication(activationPolicy: .regular)
        let controller = ApplicationPresentationController(application: application)

        controller.settingsDidClose()

        XCTAssertEqual(application.requestedPolicies, [.accessory])
        XCTAssertEqual(application.activationPolicy(), .accessory)
    }

    func testTransitionDoesNotResetAnAlreadyMatchingPolicy() {
        let application = RecordingApplication(activationPolicy: .accessory)
        let controller = ApplicationPresentationController(application: application)

        controller.enterBackgroundMode()

        XCTAssertTrue(application.requestedPolicies.isEmpty)
    }

    func testRaisedWindowsReturnBehindExternalWindowsInTheirOriginalOrderOnce() {
        let stack = SimulatedWindowStack()
        stack.eligibleWindows = [1, 2, 3]
        stack.appWindows = [1, 2, 3, 4] // A local sheet must never be an anchor.
        stack.frontToBack = [10, 4, 1, 2, 20, 3]
        let order = stack.order
        order.capture()
        XCTAssertTrue(stack.moves.isEmpty, "Activation alone must leave the windows in front")

        // Only the back window of the first pair was raised. Restore its sibling
        // above it, followed by no further changes on subsequent deliveries.
        stack.frontToBack = [2, 3, 10, 4, 1, 20]
        XCTAssertEqual(order.restore(), .restored)
        XCTAssertEqual(stack.moves, [[3, 20], [2, 10], [1, 10]])
        XCTAssertNil(order.restore(), "The activation must be consumed exactly once")
        XCTAssertEqual(stack.moves.count, 3)
    }

    func testRestorationSkipsMissingAnchorsOtherSpacesAndWindowsThatDidNotRise() {
        let stack = SimulatedWindowStack()
        stack.eligibleWindows = [1, 2, 3, 4]
        stack.appWindows = stack.eligibleWindows
        stack.frontToBack = [10, 1, 20, 2, 30, 3, 40, 4]
        let order = stack.order
        order.capture()
        stack.frontToBack = [1, 2, 3, 20, 30, 40, 4]
        stack.eligibleWindows.remove(2)
        stack.appWindows.insert(30)
        XCTAssertEqual(order.restore(), .anchorDisappeared)
        XCTAssertTrue(stack.moves.isEmpty)
    }

    func testHigherLevelWindowsAheadOfAllOrdinaryWindowsNeverBecomeMoveTargets() {
        let stack = SimulatedWindowStack()
        stack.appWindows = [1, 2]
        stack.eligibleWindows = stack.appWindows
        stack.frontToBack = [25, 24, 1, 10, 2]
        let order = stack.order
        order.capture()
        stack.frontToBack = [25, 24, 2, 1, 10]
        XCTAssertEqual(order.restore(), .restored)
        XCTAssertEqual(stack.moves, [[2, 10]])
    }

    func testClosingAnAnchorRestoresTheGroupBehindItsNearestSurvivingPredecessor() {
        let stack = SimulatedWindowStack()
        stack.appWindows = [1, 2]
        stack.eligibleWindows = stack.appWindows
        stack.frontToBack = [10, 1, 20, 2, 30]
        let order = stack.order
        order.capture()
        stack.frontToBack = [2, 10, 1, 30]
        XCTAssertEqual(order.restore(), .restored)
        XCTAssertEqual(stack.moves, [[2, 10], [1, 10]])
    }

    func testLinkDeliveredWhileOnlyTheSheetHasRisenRestoresTheOwner() {
        let stack = SimulatedWindowStack()
        stack.appWindows = [1, 3]
        stack.frontToBack = [10, 20, 3, 1]
        let order = stack.order
        order.capture()
        stack.frontToBack = [3, 10, 20, 1]
        stack.keySheet = (3, 1)
        XCTAssertEqual(order.restore(), .restored)
        XCTAssertEqual(stack.moves, [[1, 20]])
    }

    func testDismissingPanelRestoresSheetAndOwnerEvenWhenTheOwnerHasNotRisenYet() {
        let stack = SimulatedWindowStack()
        // 4 is the panel, 3 is the sheet attached to 1, and 10 is the sender.
        stack.appWindows = [1, 3, 4]
        stack.frontToBack = [4, 10, 3, 1]
        let before = stack.snapshot
        stack.keySheet = (3, 1)
        for after in [[3, 10, 1], [3, 1, 10]] {
            stack.frontToBack = after
            var moves: [[Int]] = []
            let result = LinkWindowOrder.restore(from: before, to: stack.snapshot) {
                moves.append([$0, $1])
            }
            XCTAssertEqual(result, .restored)
            XCTAssertEqual(moves, [[1, 10]], "Move the owner together with its sheet, never the sheet alone")
        }
    }

    func testDismissingPanelKeepsSiblingOrderAndSkipsSheetsOnOtherSpaces() {
        let stack = SimulatedWindowStack()
        stack.appWindows = [1, 2, 3, 4]
        stack.eligibleWindows = [1, 2]
        stack.frontToBack = [4, 25, 10, 2, 3, 1]
        let before = stack.snapshot
        stack.frontToBack = [25, 3, 10, 2, 1]
        stack.keySheet = (3, 1)
        var moves: [[Int]] = []
        let result = LinkWindowOrder.restore(from: before, to: stack.snapshot) {
            moves.append([$0, $1])
        }
        XCTAssertEqual(result, .restored)
        XCTAssertEqual(moves, [[1, 10], [2, 10]])

        stack.eligibleWindows.remove(1)
        XCTAssertEqual(LinkWindowOrder.restore(from: before, to: stack.snapshot) {
            _, _ in XCTFail("The sheet owner left the current Space")
        }, .unchanged)
    }

    func testDismissingPanelDoesNotPushAnAlreadyForegroundEditorBehindTheSender() {
        let stack = SimulatedWindowStack()
        stack.appWindows = [1, 3, 4]
        stack.frontToBack = [4, 25, 3, 1, 10]
        let before = stack.snapshot
        stack.frontToBack = [25, 3, 1, 10]
        stack.keySheet = (3, 1)
        XCTAssertEqual(LinkWindowOrder.restore(from: before, to: stack.snapshot) {
            _, _ in XCTFail("The editor was already in front")
        }, .unchanged)
    }

    func testBackgroundLinkAfterManualActivationCannotReorderBlockInputOrReturnToOldApp() {
        let stack = SimulatedWindowStack()
        let focus = stack.makeFocus()
        let source = ControlledActivationApplication()
        focus.applicationActivated(source)
        focus.applicationWillBecomeActive()
        stack.frontToBack = [1, 10]
        stack.now = 0.25
        focus.prepareForIncomingLink()
        let request = makeRequest()
        focus.beginRequest(request)
        XCTAssertTrue(stack.moves.isEmpty)
        XCTAssertFalse(focus.isHandingOff)
        focus.panelWillClose(.cancel, hasQueuedLink: false)
        request.finish()
        XCTAssertEqual(source.activationCount, 0)

        focus.applicationActivated(source)
        stack.frontToBack = [10, 1]
        focus.applicationWillBecomeActive()
        stack.frontToBack = [1, 10]
        stack.now += 0.056
        focus.prepareForIncomingLink()
        XCTAssertEqual(stack.moves, [[1, 10]])
    }

    func testExpiredWindowOrderDoesNotReleaseAnEarlierBrowserHandoff() {
        let stack = SimulatedWindowStack()
        let focus = stack.makeFocus()
        let request = makeRequest()
        focus.applicationActivated(ControlledActivationApplication())
        focus.beginRequest(request)
        focus.applicationWillBecomeActive()
        stack.frontToBack = [1, 10]
        focus.panelWillClose(.action, hasQueuedLink: false)
        stack.now = 1
        focus.prepareForIncomingLink()
        XCTAssertTrue(stack.moves.isEmpty)
        XCTAssertTrue(focus.isHandingOff)
        request.finish()
        XCTAssertFalse(focus.isHandingOff)
    }

    func testWindowInputExplicitShowResignationAndRecallInvalidateActivationOrder() {
        _ = NSApplication.shared
        let stack = SimulatedWindowStack()
        let focus = stack.makeFocus()
        let presentation = ApplicationPresentationController(application: RecordingApplication(activationPolicy: .regular),
                                                             panelFocus: focus)
        let window = EligoWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
        let sheet = SimulatedEditorSheet()
        sheet.owner = window
        func check(_ interveningAction: () -> Void) {
            focus.applicationActivated(ControlledActivationApplication())
            stack.frontToBack = [10, 1]
            focus.applicationWillBecomeActive()
            stack.frontToBack = [1, 10]
            interveningAction()
            focus.prepareForIncomingLink()
            XCTAssertTrue(stack.moves.isEmpty)
            XCTAssertFalse(focus.isHandingOff)
        }

        check { XCTAssertTrue(focus.allowsInput(.keyDown, in: sheet)) }
        check { XCTAssertTrue(focus.allowsInput(.leftMouseDown, in: window)) }
        check { presentation.settingsWillShow() }
        check { focus.clearRequestFocus() }
        check { focus.applicationActivated(ControlledActivationApplication(processIdentifier: 43)) }
        check { focus.beginRequest(makeRequest(recalled: true)) }
    }

    func testPanelActivationDoesNotCaptureWindowOrderForALaterLink() {
        for surface in [UserInteractionSurface.chooser, .recovery] {
            let stack = SimulatedWindowStack()
            let focus = stack.makeFocus()
            let request = makeRequest()
            focus.applicationActivated(ControlledActivationApplication())
            focus.beginRequest(request)
            request.enter(.awaitingUser(UserInteractionContext(surface, isInFront: { true }, bringToFront: {})))
            focus.applicationWillBecomeActive()
            stack.frontToBack = [1, 10]
            focus.prepareForIncomingLink()
            XCTAssertTrue(stack.moves.isEmpty)
            XCTAssertFalse(focus.isHandingOff)
            request.finish()
        }
    }

    func testLinkArrivingAfterPanelLosesFocusRestoresWindowsBeforeTheQueueAdvances() {
        for surface in [UserInteractionSurface.chooser, .recovery] {
            let stack = SimulatedWindowStack()
            let focus = stack.makeFocus()
            let request = makeRequest()
            focus.beginRequest(request)
            request.enter(.awaitingUser(UserInteractionContext(surface, isInFront: { false }, bringToFront: {})))
            focus.applicationActivated(ControlledActivationApplication())
            focus.applicationWillBecomeActive()
            stack.frontToBack = [1, 10]
            focus.prepareForIncomingLink()
            XCTAssertEqual(stack.moves, [[1, 10]])
            XCTAssertTrue(focus.isHandingOff)
            XCTAssertFalse(request.finished)
            focus.panelWillClose(.cancel, hasQueuedLink: true)
            request.finish()
            XCTAssertFalse(focus.isHandingOff)
        }
    }

    func testLinkQueuedDuringRuleEditingReturnsToRecentSenderOnlyForAFreshActivation() {
        for expired in [false, true] {
            let stack = SimulatedWindowStack()
            let focus = stack.makeFocus()
            let source = ControlledActivationApplication()
            let request = makeRequest()
            focus.beginRequest(request)
            request.enter(.awaitingUser(UserInteractionContext(.ruleEditor, isInFront: { true }, bringToFront: {})))
            focus.applicationActivated(source)
            focus.applicationWillBecomeActive()
            stack.now = expired ? 0.25 : 0.03
            stack.frontToBack = [1, 10]
            focus.prepareForIncomingLink()
            focus.prepareForIncomingLink()
            XCTAssertEqual(stack.moves, expired ? [] : [[1, 10]])
            XCTAssertEqual(source.activationCount, expired ? 0 : 1)
            XCTAssertEqual(focus.isHandingOff, !expired)
            XCTAssertFalse(request.finished)
            focus.userChoseWindow()
            XCTAssertFalse(focus.isHandingOff)
            request.finish()
        }
    }

    func testQueuedRuleLinkNeverActivatesAnOldSenderOverAnotherApplication() {
        let stack = SimulatedWindowStack()
        let source = ControlledActivationApplication()
        let other = ControlledActivationApplication(processIdentifier: 43)
        let focus = LinkPanelFocusController(windowOrder: stack.order, frontmost: { other })
        let request = makeRequest()
        focus.beginRequest(request)
        request.enter(.awaitingUser(UserInteractionContext(.ruleEditor, isInFront: { false }, bringToFront: {})))
        focus.applicationActivated(source)
        focus.applicationWillBecomeActive()
        focus.prepareForIncomingLink()
        XCTAssertEqual(source.activationCount, 0)
        XCTAssertFalse(focus.isHandingOff)
        request.finish()
    }

    func testCancelReturnsToTheApplicationInFrontBeforeLinkActivation() {
        let system = ControlledActivationSystem()
        let source = ControlledActivationApplication()
        var frontmost: any ActivationApplication = source
        let focus = LinkPanelFocusController(system: system, frontmost: { frontmost })
        let request = makeRequest()
        focus.beginRequest(request)
        frontmost = ControlledActivationApplication.eligo
        focus.applicationActivated(frontmost)
        source.onActivation = { [pid = source.processIdentifier] in
            XCTAssertEqual(system.yieldedProcessIdentifiers, [pid])
            XCTAssertTrue(focus.isHandingOff)
        }

        focus.panelWillClose(.cancel, hasQueuedLink: false)
        request.finish()
        XCTAssertEqual(source.activationSourceIdentifiers, [NSRunningApplication.current.processIdentifier])
        XCTAssertTrue(focus.isHandingOff, "Finishing the request can precede application deactivation")
        focus.clearRequestFocus()
        XCTAssertFalse(focus.isHandingOff)
        source.onActivation = nil
    }

    func testCancelDoesNotOverrideAFrontmostApplicationOrReuseAnOldTarget() {
        let system = ControlledActivationSystem()
        system.isSourceActive = true
        let source = ControlledActivationApplication()
        let other = ControlledActivationApplication(processIdentifier: 43)
        var frontmost: any ActivationApplication = ControlledActivationApplication.eligo
        let focus = LinkPanelFocusController(system: system, frontmost: { frontmost })
        focus.applicationActivated(source)
        focus.beginRequest(makeRequest())
        frontmost = other
        focus.panelWillClose(.cancel, hasQueuedLink: false)
        XCTAssertFalse(focus.isHandingOff)

        focus.applicationActivated(other)
        frontmost = ControlledActivationApplication.eligo
        focus.panelWillClose(.cancel, hasQueuedLink: false)
        focus.beginRequest(makeRequest(recalled: true))
        focus.panelWillClose(.cancel, hasQueuedLink: false)
        other.isTerminated = true
        focus.beginRequest(makeRequest())
        focus.panelWillClose(.cancel, hasQueuedLink: false)
        XCTAssertTrue(system.yieldedProcessIdentifiers.isEmpty)
        XCTAssertEqual(source.activationCount + other.activationCount, 0)
        XCTAssertFalse(focus.isHandingOff)
    }

    func testUnsuccessfulReturnAndFinishedLaunchDoNotLeaveWindowsDisabled() {
        let system = ControlledActivationSystem()
        let source = ControlledActivationApplication()
        source.activationResults = [false]
        let focus = LinkPanelFocusController(system: system, frontmost: { ControlledActivationApplication.eligo })
        focus.applicationActivated(source)
        focus.beginRequest(makeRequest())
        focus.panelWillClose(.cancel, hasQueuedLink: false)
        XCTAssertEqual(source.activationCount, 1)
        XCTAssertFalse(focus.isHandingOff)

        let request = makeRequest()
        focus.beginRequest(request)
        focus.panelWillClose(.action, hasQueuedLink: false)
        XCTAssertTrue(focus.isHandingOff)
        request.finish()
        XCTAssertFalse(focus.isHandingOff)
    }

    func testAcceptedReturnReleasesInputOnTargetExitOrMissingActivation() {
        for targetExits in [true, false] {
            let clock = ActivationTestClock()
            let source = ControlledActivationApplication()
            let focus = LinkPanelFocusController(system: ControlledActivationSystem(), schedule: clock.schedule,
                                                 frontmost: { ControlledActivationApplication.eligo })
            let request = makeRequest()
            focus.applicationActivated(source)
            focus.beginRequest(request)
            focus.panelWillClose(.cancel, hasQueuedLink: false)
            request.finish()
            XCTAssertTrue(focus.isHandingOff)
            if targetExits {
                source.isTerminated = true
            } else {
                clock.advance(to: 2.49)
                XCTAssertTrue(focus.isHandingOff)
                clock.advance(to: 2.5)
            }
            XCTAssertFalse(focus.isHandingOff)
            XCTAssertEqual(source.activationCount, 1)
        }
    }

    func testEarlierReturnDeadlineCannotReleaseANewerHandoff() {
        let clock = ActivationTestClock()
        let focus = LinkPanelFocusController(system: ControlledActivationSystem(), schedule: clock.schedule,
                                             frontmost: { ControlledActivationApplication.eligo })
        let source = ControlledActivationApplication()
        focus.applicationActivated(source)
        focus.beginRequest(makeRequest())
        focus.panelWillClose(.cancel, hasQueuedLink: false)
        clock.advance(to: 1)
        focus.applicationActivated(source)
        XCTAssertFalse(focus.isHandingOff)

        let next = makeRequest()
        focus.beginRequest(next)
        focus.panelWillClose(.action, hasQueuedLink: false)
        clock.advance(to: 3)
        XCTAssertTrue(focus.isHandingOff)
        next.finish()
        XCTAssertFalse(focus.isHandingOff)
    }

    func testAutomaticWelcomePreservesTheReturnTargetUntilTheUserChoosesAWindow() {
        for userInitiated in [false, true] {
            let application = RecordingApplication(activationPolicy: .accessory)
            let source = ControlledActivationApplication()
            let focus = LinkPanelFocusController(system: ControlledActivationSystem(),
                                                 frontmost: { ControlledActivationApplication.eligo })
            let presentation = ApplicationPresentationController(application: application, panelFocus: focus)
            let request = makeRequest()
            focus.applicationActivated(source)
            focus.beginRequest(request)
            presentation.windowWillShow(userInitiated: userInitiated)
            XCTAssertEqual(application.activationRequests, [true])
            focus.panelWillClose(.cancel, hasQueuedLink: false)
            request.finish()
            XCTAssertEqual(source.activationCount, userInitiated ? 0 : 1)
        }
    }

    func testDeferralAndReplacementDoNotReturnFocusToThePreviousApplication() {
        let system = ControlledActivationSystem()
        let source = ControlledActivationApplication()
        let focus = LinkPanelFocusController(system: system, frontmost: { ControlledActivationApplication.eligo })
        let request = makeRequest()
        focus.applicationActivated(source)
        focus.beginRequest(request)
        focus.panelWillClose(.replacement, hasQueuedLink: false)
        XCTAssertTrue(focus.isHandingOff)
        focus.panelWillClose(.outsideClick, hasQueuedLink: false)
        XCTAssertFalse(focus.isHandingOff)
        XCTAssertEqual(source.activationCount, 0)
        XCTAssertTrue(system.yieldedProcessIdentifiers.isEmpty)
        request.finish()
    }

    func testOrdinaryWindowsAndNestedSheetsResumeInputOnClickOrExplicitShow() {
        _ = NSApplication.shared
        let system = ControlledActivationSystem()
        let focus = LinkPanelFocusController(system: system, frontmost: { ControlledActivationApplication.eligo })
        let application = RecordingApplication(activationPolicy: .accessory)
        let presentation = ApplicationPresentationController(application: application, panelFocus: focus)
        let window = EligoWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
        let initialMainEligibility = window.canBecomeMain
        window.panelFocus = focus
        let sheet = SimulatedEditorSheet()
        let nested = SimulatedEditorSheet()
        sheet.owner = window
        nested.owner = sheet
        let unrelated = NSPanel()
        let request = makeRequest()
        let source = ControlledActivationApplication()
        focus.applicationActivated(source)
        focus.beginRequest(request)

        focus.panelWillClose(.action, hasQueuedLink: false)
        XCTAssertFalse(window.canBecomeKey)
        XCTAssertFalse(window.canBecomeMain)
        XCTAssertFalse(focus.allowsInput(.keyDown, in: sheet))
        XCTAssertFalse(focus.allowsInput(.keyDown, in: nested))
        XCTAssertTrue(focus.allowsInput(.keyDown, in: unrelated))
        XCTAssertTrue(focus.isHandingOff)
        XCTAssertTrue(focus.allowsInput(.leftMouseDown, in: nested))
        XCTAssertTrue(focus.allowsInput(.keyDown, in: nested))
        XCTAssertFalse(focus.isHandingOff)
        XCTAssertTrue(window.canBecomeKey)
        // An unordered window is ineligible for main. The foreground Settings test checks a visible one.
        XCTAssertEqual(window.canBecomeMain, initialMainEligibility)

        focus.panelWillClose(.action, hasQueuedLink: false)
        presentation.settingsWillShow()
        XCTAssertTrue(window.canBecomeKey)
        XCTAssertTrue(focus.allowsInput(.keyDown, in: sheet))
        focus.panelWillClose(.action, hasQueuedLink: false)
        presentation.windowWillShow()
        XCTAssertTrue(window.canBecomeKey)
        XCTAssertEqual(application.activationRequests, [true, true])
        focus.panelWillClose(.cancel, hasQueuedLink: false)
        XCTAssertTrue(system.yieldedProcessIdentifiers.isEmpty)
        request.finish()
    }

    private func makeRequest(recalled: Bool = false) -> RoutingRequest {
        RoutingRequest(link: IncomingLink(url: URL(string: "https://example.com")!),
                       explicitDecisionRequired: recalled) {}
    }
}

extension ControlledActivationApplication {
    // An unregistered command-line test host can have NSRunningApplication.current.processIdentifier == -1.
    static let eligo = ControlledActivationApplication(processIdentifier: ProcessInfo.processInfo.processIdentifier)
}

final class SimulatedEditorSheet: NSPanel {
    weak var owner: NSWindow?
    override var sheetParent: NSWindow? { owner }
}

@MainActor
final class SimulatedWindowStack {
    var now: TimeInterval = 0
    var frontToBack = [10, 1]
    var appWindows: Set<Int> = [1]
    var eligibleWindows: Set<Int> = [1]
    var keySheet: (sheet: Int, owner: Int)?
    private(set) var moves: [[Int]] = []

    var snapshot: LinkWindowOrder.Snapshot {
        .init(frontToBack: frontToBack, appWindows: appWindows, eligibleWindows: eligibleWindows, keySheet: keySheet)
    }

    var order: LinkWindowOrder {
        LinkWindowOrder(now: { self.now }, snapshot: { self.snapshot }, orderBelow: { window, anchor in
            self.moves.append([window, anchor])
        })
    }

    func makeFocus() -> LinkPanelFocusController {
        LinkPanelFocusController(system: ControlledActivationSystem(), windowOrder: order,
                                 frontmost: { ControlledActivationApplication.eligo })
    }
}

@MainActor
private final class RecordingApplication: ApplicationActivationPolicyControlling {
    private var currentActivationPolicy: NSApplication.ActivationPolicy
    private(set) var requestedPolicies: [NSApplication.ActivationPolicy] = []
    private(set) var activationRequests: [Bool] = []

    init(activationPolicy: NSApplication.ActivationPolicy) {
        currentActivationPolicy = activationPolicy
    }

    func activationPolicy() -> NSApplication.ActivationPolicy {
        currentActivationPolicy
    }

    func setActivationPolicy(_ activationPolicy: NSApplication.ActivationPolicy) -> Bool {
        requestedPolicies.append(activationPolicy)
        currentActivationPolicy = activationPolicy
        return true
    }

    func activate(ignoringOtherApps flag: Bool) {
        activationRequests.append(flag)
    }
}
