import AppKit

@MainActor
struct ChooserRecoveryAction {
    let title: String
    let isDefault: Bool
    let perform: @MainActor @Sendable () -> Void

    init(title: String, isDefault: Bool = false, perform: @escaping @MainActor @Sendable () -> Void) {
        self.title = title
        self.isDefault = isDefault
        self.perform = perform
    }
}

enum LinkPanelDismissal {
    case cancel
    case action
    case replacement
    case outsideClick
}

@MainActor
final class ChooserWindowController: NSObject, NSWindowDelegate {
    private let appLanguageStore: AppLanguageStore
    private let displayPanel: @MainActor (NSPanel) -> Void
    private let displayPanelWithoutFocus: @MainActor (NSPanel) -> Void
    private let isPanelVisible: @MainActor (NSWindow) -> Bool
    private let screenGeometry: () -> (visibleFrame: NSRect, mouseLocation: NSPoint)
    private let mouseEvents: ChooserMouseEvents
    private let isStatusItemClick: @MainActor (NSEvent) -> Bool
    private let now: () -> TimeInterval
    private let pasteboard: any LinkCopyPasteboard
    private let onWillDismiss: @MainActor (LinkPanelDismissal) -> Void
    private let onDeferLink: @MainActor (IncomingLink) -> Void
    private var clickMonitor: ChooserClickMonitor?
    private var panel: ChooserPanel?
    private var isFadingOut = false
    private var pendingDisplay: (() -> Void)?
    private var currentChooserView: ChooserView?
    private weak var currentRecoveryView: ChooserRecoveryView?
    private var selectionCompletion: ((OpenDestination?) -> Void)?
    private var recoveryCancelHandler: (@MainActor @Sendable () -> Void)?
    private var currentLink: IncomingLink?
    private var isCompleting = false

    init(
        appLanguageStore: AppLanguageStore,
        displayPanel: @escaping @MainActor (NSPanel) -> Void = { $0.makeKeyAndOrderFront(nil) },
        displayPanelWithoutFocus: @escaping @MainActor (NSPanel) -> Void = { $0.orderFrontRegardless() },
        isPanelVisible: @escaping @MainActor (NSWindow) -> Bool = LinkPanel.isOnScreen,
        screenGeometry: @escaping () -> (visibleFrame: NSRect, mouseLocation: NSPoint) = {
            let mouseLocation = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { $0.frame.contains(mouseLocation) } ?? NSScreen.main
            return (
                screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 600),
                mouseLocation
            )
        },
        mouseEvents: ChooserMouseEvents = ChooserMouseEvents(),
        isStatusItemClick: @escaping @MainActor (NSEvent) -> Bool = { _ in false },
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        pasteboard: any LinkCopyPasteboard = NSPasteboard.general,
        onWillDismiss: @escaping @MainActor (LinkPanelDismissal) -> Void = { _ in },
        onDeferLink: @escaping @MainActor (IncomingLink) -> Void = { _ in }
    ) {
        self.appLanguageStore = appLanguageStore
        self.displayPanel = displayPanel
        self.displayPanelWithoutFocus = displayPanelWithoutFocus
        self.isPanelVisible = isPanelVisible
        self.screenGeometry = screenGeometry
        self.mouseEvents = mouseEvents
        self.isStatusItemClick = isStatusItemClick
        self.now = now
        self.pasteboard = pasteboard
        self.onWillDismiss = onWillDismiss
        self.onDeferLink = onDeferLink
        super.init()
    }

    var isInFront: Bool {
        guard let panel else { return false }
        if panel.isKeyWindow { return isPanelVisible(panel) }
        return panel.childWindows?.contains { $0.isKeyWindow && isPanelVisible($0) } == true
    }

    func bringToFront() {
        guard let panel, pendingDisplay == nil else { return }
        if !isPanelVisible(panel), let size = currentChooserView?.preferredSize ?? currentRecoveryView?.fittingSize {
            panel.dismissHelp()
            fitAndPosition(panel, preferredSize: size)
            panel.contentView?.layoutSubtreeIfNeeded()
        }
        displayPanel(panel)
    }

    func present(
        link: IncomingLink,
        destinations: [OpenDestination],
        recentBrowserID: Browser.ID?,
        routingHint: ChooserRoutingHint? = nil,
        showsMayHaveBeenOpenedWarning: Bool = false,
        onRescan: (() -> Void)? = nil,
        onCreateRule: ((String, OpenDestination) -> Void)? = nil,
        completion: @escaping (OpenDestination?) -> Void
    ) {
        cancelCurrentPresentation()
        selectionCompletion = completion
        recoveryCancelHandler = nil
        currentLink = link
        let chooserView = ChooserView(
            link: link,
            destinations: destinations,
            recentBrowserID: recentBrowserID,
            routingHint: routingHint,
            showsMayHaveBeenOpenedWarning: showsMayHaveBeenOpenedWarning,
            language: appLanguageStore.language,
            pasteboard: pasteboard
        )
        let size = chooserView.preferredSize
        let panel = ChooserPanel(contentRect: NSRect(origin: .zero, size: size), isPanelVisible: isPanelVisible)
        // ChooserView owns the Copy / Normal / Private order, including reverse Tab.
        panel.autorecalculatesKeyViewLoop = false
        panel.keyHandler = { [weak chooserView] event in
            chooserView?.handleKeyDown(event) ?? false
        }
        panel.flagsChangedHandler = { [weak chooserView] event in
            chooserView?.handleFlagsChanged(event) ?? false
        }

        chooserView.onSelect = { [weak self, weak panel] browser in
            guard let self, let panel, self.panel === panel else { return }
            self.finish(with: browser, cause: .action)
        }
        chooserView.onCancel = { [weak self, weak panel] in
            guard let self, let panel, self.panel === panel else { return }
            self.finish(with: nil, cause: .cancel)
        }
        if let onRescan {
            chooserView.onRescan = { [weak self, weak panel] in
                guard let self, let panel, self.panel === panel else { return }
                tearDownPanel(cause: .action)
                selectionCompletion = nil
                onRescan()
            }
        }
        if let onCreateRule {
            chooserView.onCreateRule = { [weak self, weak panel] host, destination in
                guard let self, let panel, self.panel === panel else { return }
                // The route still owns the link while Settings edits its rule.
                // Release the chooser without reporting cancellation to the queue.
                self.tearDownPanel(cause: .action)
                self.selectionCompletion = nil
                onCreateRule(host, destination)
            }
        }

        AppLog.chooser.info("Showing chooser for URL: \(chooserView.displayURL, privacy: .private)")
        show(panel, contentView: chooserView, size: size)
    }

    func presentRecovery(
        link: IncomingLink, message: String, actions: [ChooserRecoveryAction], copyAndOpenSettings: ChooserRecoveryAction,
        preservingFocusOf browser: Browser? = nil,
        onCancel: @escaping @MainActor @Sendable () -> Void
    ) {
        cancelCurrentPresentation()
        recoveryCancelHandler = onCancel
        currentLink = link
        let view = ChooserRecoveryView(link: link, message: message, language: appLanguageStore.language, pasteboard: pasteboard)
        let panel = ChooserPanel(contentRect: .zero, isPanelVisible: isPanelVisible)
        panel.autorecalculatesKeyViewLoop = false
        func perform(_ action: @escaping @MainActor @Sendable () -> Void, cause: LinkPanelDismissal = .action) -> () -> Void {
            { [weak self, weak panel] in
                guard let self, let panel, self.panel === panel else { return }
                self.finishRecovery(executing: action, cause: cause)
            }
        }
        for action in actions {
            view.addAction(action.title, isDefault: action.isDefault, perform: perform(action.perform))
        }
        let openSettings = perform(copyAndOpenSettings.perform)
        view.addAction(copyAndOpenSettings.title, isDefault: copyAndOpenSettings.isDefault) { [weak self, weak panel, weak view] in
            guard let self, let panel, self.panel === panel, let view else { return }
            if view.titleView.copyLink() { openSettings() }
        }
        let cancel = perform(onCancel, cause: .cancel)
        view.addAction(appLanguageStore.text("Cancel"), perform: cancel)
        view.configureKeyboardFocusLoop()
        panel.keyHandler = { [weak view] event in
            view?.handleKeyDown(event) ?? false
        }
        panel.flagsChangedHandler = { [weak view] event in
            view?.titleView.setOptionHeld(event.modifierFlags.contains(.option))
            return false
        }
        AppLog.chooser.info("Showing recovery action: \(message, privacy: .public)")
        show(panel, contentView: view, size: view.fittingSize, preservingFocusOf: browser)
    }

    func windowDidResignKey(_ notification: Notification) {
        guard !isCompleting, let window = notification.object as? NSWindow, window === panel else { return }
        panel?.dismissHelp()
        AppLog.chooser.info("Pending link retained after passive focus loss")
    }

    private func cancelCurrentPresentation(_ cause: LinkPanelDismissal = .replacement) {
        if selectionCompletion != nil {
            finish(with: nil, cause: cause)
        } else if let recoveryCancelHandler {
            finishRecovery(executing: recoveryCancelHandler, cause: cause)
        }
    }

    private func finish(with destination: OpenDestination?, cause: LinkPanelDismissal) {
        guard !isCompleting else { return }
        isCompleting = true
        let completion = selectionCompletion
        endPresentationState(cause: cause)

        if let destination {
            AppLog.chooser.info("Chooser selected destination: \(destination.browser.name, privacy: .public)")
        } else if cause == .outsideClick {
            AppLog.chooser.info("Chooser deferred")
        } else {
            AppLog.chooser.info("Chooser cancelled")
        }

        isCompleting = false
        completion?(destination)
    }

    private func finishRecovery(executing action: @MainActor @Sendable () -> Void, cause: LinkPanelDismissal) {
        guard !isCompleting else { return }
        isCompleting = true
        endPresentationState(cause: cause)

        isCompleting = false
        action()
    }

    private func endPresentationState(cause: LinkPanelDismissal) {
        let deferredLink = cause == .outsideClick ? currentLink : nil
        let closingPanel = tearDownPanel(cause: cause)

        selectionCompletion = nil
        recoveryCancelHandler = nil

        if let closingPanel, cause == .outsideClick {
            fadeOutAndOrderOut(closingPanel)
        }
        if let deferredLink {
            onDeferLink(deferredLink)
        }
    }

    @discardableResult
    private func tearDownPanel(cause: LinkPanelDismissal) -> ChooserPanel? {
        onWillDismiss(cause)
        clickMonitor = nil
        pendingDisplay = nil
        panel?.dismissHelp()
        // Closing a key preview can otherwise promote its disappearing parent.
        if cause == .outsideClick { panel?.ignoresMouseEvents = true }
        if let chooserView = currentChooserView {
            chooserView.closeURLPreview()
            chooserView.onSelect = nil
            chooserView.onCancel = nil
            chooserView.onCreateRule = nil
            chooserView.onRescan = nil
        }
        currentChooserView = nil
        currentRecoveryView?.titleView.dismissPreview()
        currentRecoveryView = nil
        panel?.keyHandler = nil
        panel?.flagsChangedHandler = nil
        let closingPanel = panel
        if cause != .outsideClick, let closingPanel {
            LinkWindowOrder.orderOutPreservingSheetOrder(closingPanel)
        }
        closingPanel?.delegate = nil
        panel = nil
        currentLink = nil
        return closingPanel
    }

    private func fadeOutAndOrderOut(_ panel: NSPanel) {
        guard panel.isVisible else { return }
        isFadingOut = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                EligoWindow.orderOutWithoutPromotion(panel)
                guard let self else { return }
                self.isFadingOut = false
                let display = self.pendingDisplay
                self.pendingDisplay = nil
                display?()
            }
        })
    }

    private func fitAndPosition(_ panel: ChooserPanel, preferredSize: NSSize) {
        let geometry = screenGeometry()
        let maximumSize = NSSize(
            width: max(1, geometry.visibleFrame.width - 16),
            height: max(1, geometry.visibleFrame.height - 16)
        )
        let fittedSize = NSSize(width: min(preferredSize.width, maximumSize.width),
                                height: min(preferredSize.height, maximumSize.height))
        panel.maxSize = maximumSize
        panel.setContentSize(fittedSize)
        panel.setFrameOrigin(Self.position(for: fittedSize, visibleFrame: geometry.visibleFrame, mouseLocation: geometry.mouseLocation))
    }

    private func show(_ panel: ChooserPanel, contentView: NSView, size: NSSize, preservingFocusOf browser: Browser? = nil) {
        fitAndPosition(panel, preferredSize: size)
        contentView.setFrameSize(panel.frame.size)
        panel.delegate = self
        panel.contentView = RoundedClipView(contentView: contentView, cornerRadius: 14)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.alphaValue = 0
        self.panel = panel
        currentChooserView = contentView as? ChooserView
        currentRecoveryView = contentView as? ChooserRecoveryView
        // Give the chooser initial focus so AppKit follows the configured Tab order when the panel first appears.
        panel.initialFirstResponder = contentView
        isCompleting = false

        // Routing advances synchronously. Displaying its successor during the
        // outside click lets the other app's activation take the new panel's keys.
        if isFadingOut {
            pendingDisplay = { [weak self] in
                self?.display(panel, contentView: contentView, preservingFocusOf: browser)
            }
        } else {
            display(panel, contentView: contentView, preservingFocusOf: browser)
        }
    }

    private func display(_ panel: ChooserPanel, contentView: NSView, preservingFocusOf browser: Browser?) {
        clickMonitor = ChooserClickMonitor(panel: panel, events: mouseEvents, startedAt: now(), isStatusItemClick: isStatusItemClick) { [weak self, weak panel] in
            guard let self, let panel, self.panel === panel else { return }
            self.cancelCurrentPresentation(.outsideClick)
        }
        // The recipient can be frontmost before its open callback times out.
        // Explicit menu recall still takes keyboard focus via bringToFront().
        if let browser, let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier == browser.bundleIdentifier,
           front.bundleURL?.resolvingSymlinksInPath() == browser.appURL.resolvingSymlinksInPath() {
            displayPanelWithoutFocus(panel)
        } else {
            displayPanel(panel)
        }
        panel.makeFirstResponder(contentView)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
    }

    private static func position(for size: NSSize, visibleFrame: NSRect, mouseLocation: NSPoint) -> NSPoint {
        let margin: CGFloat = 8

        var x = mouseLocation.x + 12
        if x + size.width + margin > visibleFrame.maxX {
            x = mouseLocation.x - size.width - 12
        }

        var y = mouseLocation.y - size.height - 12
        if y < visibleFrame.minY + margin {
            y = mouseLocation.y + 12
        }

        x = min(max(x, visibleFrame.minX + margin), visibleFrame.maxX - size.width - margin)
        y = min(max(y, visibleFrame.minY + margin), visibleFrame.maxY - size.height - margin)

        return NSPoint(x: x, y: y)
    }
}

private final class ChooserRecoveryView: NSVisualEffectView {
    let titleView: URLTitleView
    private let stack = NSStackView()
    private let feedback: NSTextField
    private var buttons: [RecoveryButton] = []
    private var defaultButton: RecoveryButton?

    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { true }

    init(link: IncomingLink, message: String, language: AppLanguage, pasteboard: any LinkCopyPasteboard) {
        titleView = URLTitleView(displayURL: ChooserView.displayURL(for: link.url), fullURL: link.url.absoluteString,
                                 showsInsecureHTTPWarning: ChooserView.showsInsecureHTTPWarning(for: link.url),
                                 language: language, pasteboard: pasteboard)
        feedback = NSTextField(wrappingLabelWithString: AppLanguageStore.localizedText("Could not copy the link. Try again.", for: language))
        super.init(frame: .zero)
        material = .popover
        blendingMode = .behindWindow
        state = .active
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(AppLanguageStore.localizedText("Action needed", for: language))
        setAccessibilityValue(message)
        let label = NSTextField(wrappingLabelWithString: message)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.preferredMaxLayoutWidth = 328
        label.alignment = .center
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.detachesHiddenViews = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        stack.addArrangedSubview(titleView)
        if let source = link.source {
            let sourceView = LinkSourceView(source: source, language: language)
            stack.addArrangedSubview(sourceView)
            sourceView.widthAnchor.constraint(equalTo: titleView.widthAnchor).isActive = true
            sourceView.heightAnchor.constraint(equalToConstant: LinkSourceView.lineHeight).isActive = true
        }
        stack.addArrangedSubview(label)
        feedback.textColor = .systemRed
        feedback.font = .systemFont(ofSize: 12)
        feedback.setAccessibilityIdentifier("recovery.copyFeedback")
        // Reserve space so a failed write never moves the user's buttons.
        feedback.isHidden = true
        stack.addArrangedSubview(feedback)
        titleView.onCopyResult = { [weak self] copied in
            self?.updateCopyFeedback(copied: copied)
        }
        NSLayoutConstraint.activate([
            titleView.widthAnchor.constraint(equalToConstant: 328), titleView.heightAnchor.constraint(equalToConstant: 20),
            label.widthAnchor.constraint(equalTo: titleView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func addAction(_ title: String, isDefault: Bool = false, perform: @escaping () -> Void) {
        let button = RecoveryButton(title: title, perform: perform)
        if isDefault {
            defaultButton = button
            button.keyEquivalent = "\r"
        }
        buttons.append(button)
        stack.addArrangedSubview(button)
    }

    func configureKeyboardFocusLoop() {
        let views: [NSView] = [self, titleView.copyButton, titleView.expandButton] + buttons
        for (index, view) in views.enumerated() {
            view.nextKeyView = views[(index + 1) % views.count]
            (view as? ChooserActionButton)?.onKeyDown = { [weak self] in self?.handleKeyDown($0) ?? false }
        }
    }

    func handleKeyDown(_ event: NSEvent) -> Bool {
        if event.keyCode == ChooserKeyTranslator.escape {
            if !titleView.dismissPreview() { buttons.last?.performClick(nil) }
            return true
        }
        if ChooserKeyTranslator.isCommandConfirm(event.keyCode, command: event.modifierFlags.contains(.command)) {
            defaultButton?.performClick(nil)
            return true
        }
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        if event.keyCode == ChooserKeyTranslator.tab {
            titleView.dismissTemporaryPreview()
            return false
        }
        guard ChooserKeyTranslator.isConfirm(event.keyCode) || event.keyCode == ChooserKeyTranslator.space else { return false }
        let button = (window?.firstResponder as? ChooserActionButton) ?? defaultButton
        button?.performClick(nil)
        return true
    }

    private func updateCopyFeedback(copied: Bool) {
        feedback.isHidden = copied
        guard !copied else { return }
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: feedback.stringValue, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

private final class RecoveryButton: ChooserActionButton {
    private let perform: () -> Void
    init(title: String, perform: @escaping () -> Void) {
        self.perform = perform
        super.init(frame: .zero)
        self.title = title
        bezelStyle = .rounded
        target = self
        action = #selector(run)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func run() { perform() }
}

/// Shared by the chooser, recovery and link preview, including in another app's full-screen Space.
class LinkPanel: NSPanel {
    private let isPanelVisible: @MainActor (NSWindow) -> Bool

    static func isOnScreen(_ window: NSWindow) -> Bool {
        window.isVisible && window.isOnActiveSpace && window.occlusionState.contains(.visible)
    }

    init(contentRect: NSRect, isPanelVisible: @escaping @MainActor (NSWindow) -> Bool = LinkPanel.isOnScreen) {
        self.isPanelVisible = isPanelVisible
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        allowsToolTipsWhenApplicationIsInactive = true
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
    var isVisibleForInput: Bool { isPanelVisible(self) }

    func setHelp(_ text: String, for view: NSView) {
        (contentView as? RoundedClipView)?.setHelp(text, for: view)
    }

    func dismissHelp() {
        (contentView as? RoundedClipView)?.dismissHelp()
    }

    // Keep untargeted Edit menu shortcuts out of the Settings field editor.
    static func isEditShortcut(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command),
              let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        return ["x", "c", "v", "a"].contains(key)
    }

    // A panel can still own the keyboard while it is off the current Space.
    // Filter before AppKit dispatches to a focused row, button or default action.
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged:
            // An Option release must end a temporary preview even off the current Space.
            if event.modifierFlags.contains(.option) && !isVisibleForInput { return }
        case .keyDown, .keyUp:
            if event.keyCode != ChooserKeyTranslator.escape && !isVisibleForInput { return }
        default: break
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode != ChooserKeyTranslator.escape && !isVisibleForInput { return true }
        return super.performKeyEquivalent(with: event)
    }
}

private final class ChooserPanel: LinkPanel {
    var keyHandler: ((NSEvent) -> Bool)?
    var flagsChangedHandler: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { !ignoresMouseEvents }
    override var canBecomeMain: Bool { !ignoresMouseEvents }

    override func sendEvent(_ event: NSEvent) {
        // A pinned preview owns the keyboard. Restore the chooser before
        // AppKit consumes the first click in the browser list to focus it.
        if event.type == .leftMouseDown, childWindows?.contains(where: { $0.isKeyWindow }) == true {
            makeKey()
        }
        switch event.type {
        case .keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel:
            dismissHelp()
        default: break
        }
        super.sendEvent(event)
    }

    override func keyDown(with event: NSEvent) {
        if keyHandler?(event) == true {
            return
        }

        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if ChooserKeyTranslator.isConfirm(event.keyCode) {
            guard isVisibleForInput else { return true }
            if keyHandler?(event) == true { return true }
        }
        return Self.isEditShortcut(event) || super.performKeyEquivalent(with: event)
    }

    override func flagsChanged(with event: NSEvent) {
        if flagsChangedHandler?(event) == true {
            return
        }

        super.flagsChanged(with: event)
    }
}

// AppKit can put its own help window outside the full-screen Space. Keep the
// hint inside the link panel so it shares the panel's visibility and focus.
final class PanelHelpView: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(text: String, near point: NSPoint, in bounds: NSRect) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .toolTipsFont(ofSize: 0)
        label.preferredMaxLayoutWidth = bounds.width - 28
        label.lineBreakMode = .byCharWrapping
        // Leave room for the label padding and the panel's rounded edges.
        let maximumHeight = bounds.height - 22
        if label.intrinsicContentSize.height > maximumHeight {
            label.font = .toolTipsFont(ofSize: NSFont.systemFontSize(for: .mini))
        }
        // Keep both ends of a long rule hint, including its destination and mode.
        var retained = text.count / 2
        while label.intrinsicContentSize.height > maximumHeight && retained > 0 {
            retained /= 2
            label.stringValue = "\(text.prefix(retained))…\(text.suffix(retained))"
        }
        label.setFrameSize(label.intrinsicContentSize)
        label.setFrameOrigin(NSPoint(x: 8, y: 5))
        let size = NSSize(width: label.frame.width + 16, height: label.frame.height + 10)
        let x = min(max(point.x - size.width / 2, 6), bounds.maxX - size.width - 6)
        let below = point.y - size.height - 16
        let y = below >= 6 ? below : min(point.y + 16, bounds.maxY - size.height - 6)
        super.init(frame: NSRect(origin: NSPoint(x: x, y: y), size: size))
        material = .toolTip
        state = .active
        blendingMode = .withinWindow
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class RoundedClipView: NSView {
    private var hoveredArea: NSTrackingArea?
    private var helpTimer: Timer?
    private var help: PanelHelpView?

    init(contentView: NSView, cornerRadius: CGFloat) {
        super.init(frame: contentView.frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.allowsEdgeAntialiasing = true

        contentView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentView)
        installHelp(in: contentView)

        NSLayoutConstraint.activate([
            contentView.topAnchor.constraint(equalTo: topAnchor),
            contentView.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setHelp(_ text: String, for view: NSView) {
        if let old = view.trackingAreas.first(where: { $0.owner === self }) {
            if old === hoveredArea { dismissHelp() }
            view.removeTrackingArea(old)
        }
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect],
                                            owner: self, userInfo: ["text": text]))
    }

    private func installHelp(in view: NSView) {
        if let text = view.toolTip {
            view.toolTip = nil
            if view.accessibilityHelp() == nil { view.setAccessibilityHelp(text) }
            setHelp(text, for: view)
        }
        view.subviews.forEach { installHelp(in: $0) }
    }

    override func mouseEntered(with event: NSEvent) {
        guard let area = event.trackingArea, let text = area.userInfo?["text"] as? String else { return }
        dismissHelp()
        hoveredArea = area
        helpTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.window as? LinkPanel, panel.isKeyWindow, panel.isVisibleForInput else { return }
                let point = self.convert(panel.mouseLocationOutsideOfEventStream, from: nil)
                let hint = PanelHelpView(text: text, near: point, in: self.bounds)
                self.addSubview(hint)
                self.help = hint
            }
        }
    }

    override func mouseExited(with event: NSEvent) {
        if event.trackingArea === hoveredArea { dismissHelp() }
    }

    func dismissHelp() {
        helpTimer?.invalidate()
        helpTimer = nil
        hoveredArea = nil
        help?.removeFromSuperview()
        help = nil
    }
}
