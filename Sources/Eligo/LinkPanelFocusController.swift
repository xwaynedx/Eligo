import AppKit

/// AppKit looks for a replacement key and main window when it orders out a panel.
/// Leave those roles vacant while handing the keyboard to another application.
final class EligoWindow: NSWindow {
    weak var panelFocus: LinkPanelFocusController?
    private static var suppressingPromotion = false

    // AppKit can select Settings synchronously even after another app is frontmost.
    // Limit the exclusion to ordering out the panel so a click on Settings still works.
    static func orderOutWithoutPromotion(_ panel: NSPanel) {
        let previous = suppressingPromotion
        suppressingPromotion = true
        defer { suppressingPromotion = previous }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    private var acceptsFocus: Bool { !Self.suppressingPromotion && panelFocus?.isHandingOff != true }
    override var canBecomeKey: Bool { acceptsFocus && super.canBecomeKey }
    override var canBecomeMain: Bool { acceptsFocus && super.canBecomeMain }
}

@MainActor
final class LinkPanelFocusController: NSObject {
    private enum Handoff {
        case incomingLink
        case routing
        case returningToApplication(any ActivationApplication)
    }

    private let system: any ApplicationActivationSystem
    private let schedule: RoutingSchedule
    private let windowOrder: LinkWindowOrder
    private let frontmost: () -> (any ActivationApplication)?
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private var previousApplication: (any ActivationApplication)?
    private var returnTarget: (any ActivationApplication)?
    private weak var request: RoutingRequest?
    private var cancelReturnDeadline: (() -> Void)?
    private var handoff: Handoff? {
        willSet {
            cancelReturnDeadline?()
            cancelReturnDeadline = nil
        }
    }
    private var inputMonitor: Any?

    init(system: any ApplicationActivationSystem = WorkspaceActivationSystem(),
         schedule: @escaping RoutingSchedule = scheduleRoutingDeadline,
         windowOrder: LinkWindowOrder = LinkWindowOrder(),
         frontmost: @escaping () -> (any ActivationApplication)? = { NSWorkspace.shared.frontmostApplication }) {
        self.system = system
        self.schedule = schedule
        self.windowOrder = windowOrder
        self.frontmost = frontmost
    }

    func startObserving() {
        // LaunchServices can put Eligo in front before it delivers the URL or file.
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(activated(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(activeSpaceChanged(_:)),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        if let app = frontmost() { applicationActivated(app) }
        let input: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        inputMonitor = NSEvent.addLocalMonitorForEvents(matching: input) { [weak self] event in
            let allowed = MainActor.assumeIsolated {
                let window = event.window ?? (event.type == .keyDown ? NSApp.keyWindow : nil)
                guard let self, let window else { return true }
                return self.allowsInput(event.type, in: window)
            }
            return allowed ? event : nil
        }
    }

    func stopObserving() {
        clearRequestFocus()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        inputMonitor = nil
    }

    @objc private func activated(_ notification: Notification) {
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            applicationActivated(app)
        }
    }

    func applicationActivated(_ app: any ActivationApplication) {
        guard app.processIdentifier != ownPID else { return }
        previousApplication = app
        clearRequestFocus()
    }

    @objc private func activeSpaceChanged(_ notification: Notification) {
        windowOrder.discard()
    }

    func applicationWillBecomeActive() {
        guard previousApplication != nil else { return }
        // A pending panel may have lost focus to the sender of another link.
        if case let .awaitingUser(context) = request?.phase, context.surface != .ruleEditor, context.isInFront() { return }
        // A full-screen sender can activate Eligo while the editor is on another Space.
        windowOrder.capture(includingEmpty: awaitingRuleEditor)
    }

    private var awaitingRuleEditor: Bool {
        guard case let .awaitingUser(context) = request?.phase else { return false }
        return context.surface == .ruleEditor
    }

    func prepareForIncomingLink() {
        guard let restoration = windowOrder.restore() else { return }
        if restoration == .expired {
            // Drop the stale return destination for the new link, without
            // interrupting a handoff already in progress for an earlier one.
            previousApplication = nil
            return
        }
        if awaitingRuleEditor {
            // The new link will wait behind the draft. No chooser will take the
            // keyboard, so return it to the application that was just displaced.
            if frontmost()?.processIdentifier == ownPID { returnFocus(to: previousApplication) }
        } else if restoration == .restored || restoration == .anchorDisappeared {
            // A raised editor can still receive input if its anchor closed.
            // Protect it immediately, including while an earlier request settles.
            handoff = request?.finished == false ? .routing : .incomingLink
        }
    }

    func beginRequest(_ request: RoutingRequest) {
        self.request = request
        if request.explicitDecisionRequired { windowOrder.discard() }
        switch handoff {
        case .incomingLink where !request.explicitDecisionRequired: handoff = .routing
        case .routing where request.isQueueContinuation: break
        default: handoff = nil
        }
        if let app = frontmost(), app.processIdentifier != ownPID { previousApplication = app }
        // A deferred link recalled from the menu no longer belongs to the original activation.
        returnTarget = request.explicitDecisionRequired ? nil : previousApplication
    }

    var isHandingOff: Bool {
        guard let handoff, frontmost()?.processIdentifier == ownPID else { return false }
        switch handoff {
        case .incomingLink: return true
        case .routing: return request?.finished == false
        case let .returningToApplication(target): return !target.isTerminated
        }
    }

    func panelWillClose(_ reason: LinkPanelDismissal, hasQueuedLink: Bool) {
        handoff = nil
        guard reason != .outsideClick, frontmost()?.processIdentifier == ownPID else { return }
        guard reason == .cancel, !hasQueuedLink else {
            handoff = .routing
            return
        }
        returnFocus(to: returnTarget)
    }

    private func returnFocus(to target: (any ActivationApplication)?) {
        guard let target, !target.isTerminated else { return }
        returnTarget = nil
        previousApplication = nil
        // Request the transfer before orderOut can synchronously choose a new key window.
        handoff = .returningToApplication(target)
        // Permission to activate is not a guarantee that either app will change state.
        cancelReturnDeadline = schedule(NSRunningApplicationActivator.defaultWarmCeiling) { [weak self] in
            self?.handoff = nil
        }
        system.yieldActivation(to: target)
        if !target.activate(from: .current, options: []) { handoff = nil }
    }

    func clearRequestFocus() {
        windowOrder.discard()
        handoff = nil
        returnTarget = nil
    }

    func userChoseWindow() {
        previousApplication = nil
        clearRequestFocus()
    }

    // SwiftUI owns the sheet windows, including nested editors. Keep keystrokes
    // out of their field editors until deactivation or an intentional click.
    func allowsInput(_ type: NSEvent.EventType, in window: NSWindow) -> Bool {
        var root = window
        while let parent = root.sheetParent { root = parent }
        guard root is EligoWindow else { return true }
        if type == .keyDown && isHandingOff { return false }
        userChoseWindow()
        return true
    }
}
