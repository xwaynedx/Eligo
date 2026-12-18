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

@MainActor
final class ChooserWindowController: NSObject, NSWindowDelegate {
    private let appLanguageStore: AppLanguageStore
    private let displayPanel: @MainActor (NSPanel) -> Void
    private let screenGeometry: () -> (visibleFrame: NSRect, mouseLocation: NSPoint)
    private let mouseEvents: ChooserMouseEvents
    private let isStatusItemClick: @MainActor (NSEvent) -> Bool
    private let now: () -> TimeInterval
    private let pasteboard: any LinkCopyPasteboard
    private let onDeferLink: @MainActor (IncomingLink) -> Void
    private var clickMonitor: ChooserClickMonitor?
    private var panel: ChooserPanel?
    private var currentChooserView: ChooserView?
    private weak var currentRecoveryView: ChooserRecoveryView?
    private var selectionCompletion: ((OpenDestination?) -> Void)?
    private var recoveryCancelHandler: (@MainActor @Sendable () -> Void)?
    private var currentLink: IncomingLink?
    private var isCompleting = false

    private enum PresentationEnd {
        case explicit
        case replacement
        case outsideClick

        var defersLink: Bool { self == .outsideClick }
    }

    init(
        appLanguageStore: AppLanguageStore,
        displayPanel: @escaping @MainActor (NSPanel) -> Void = { panel in
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        },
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
        onDeferLink: @escaping @MainActor (IncomingLink) -> Void = { _ in }
    ) {
        self.appLanguageStore = appLanguageStore
        self.displayPanel = displayPanel
        self.screenGeometry = screenGeometry
        self.mouseEvents = mouseEvents
        self.isStatusItemClick = isStatusItemClick
        self.now = now
        self.pasteboard = pasteboard
        self.onDeferLink = onDeferLink
        super.init()
    }

    var isInFront: Bool {
        guard let panel else { return false }
        return NSApp.isActive && (panel.isKeyWindow || panel.childWindows?.contains(where: \.isKeyWindow) == true)
    }

    func bringToFront() {
        guard let panel else { return }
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
        let panel = ChooserPanel(contentRect: NSRect(origin: .zero, size: size))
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
            self.finish(with: browser)
        }
        chooserView.onCancel = { [weak self, weak panel] in
            guard let self, let panel, self.panel === panel else { return }
            self.finish(with: nil)
        }
        if let onRescan {
            chooserView.onRescan = { [weak self, weak panel] in
                guard let self, let panel, self.panel === panel else { return }
                tearDownPanel()
                selectionCompletion = nil
                onRescan()
            }
        }
        if let onCreateRule {
            chooserView.onCreateRule = { [weak self, weak panel] host, destination in
                guard let self, let panel, self.panel === panel else { return }
                // The route still owns the link while Settings edits its rule.
                // Release the chooser without reporting cancellation to the queue.
                self.tearDownPanel()
                self.selectionCompletion = nil
                onCreateRule(host, destination)
            }
        }

        AppLog.chooser.info("Showing chooser for URL: \(chooserView.displayURL, privacy: .private)")
        show(panel, contentView: chooserView, size: size)
    }

    func presentRecovery(
        link: IncomingLink, message: String, actions: [ChooserRecoveryAction], copyAndOpenSettings: ChooserRecoveryAction,
        onCancel: @escaping @MainActor @Sendable () -> Void
    ) {
        cancelCurrentPresentation()
        recoveryCancelHandler = onCancel
        currentLink = link
        let view = ChooserRecoveryView(link: link, message: message, language: appLanguageStore.language, pasteboard: pasteboard)
        let panel = ChooserPanel(contentRect: .zero)
        panel.autorecalculatesKeyViewLoop = false
        func perform(_ action: @escaping @MainActor @Sendable () -> Void) -> () -> Void {
            { [weak self, weak panel] in
                guard let self, let panel, self.panel === panel else { return }
                self.finishRecovery(executing: action)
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
        let cancel = perform(onCancel)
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
        show(panel, contentView: view, size: view.fittingSize)
    }

    func windowDidResignKey(_ notification: Notification) {
        guard !isCompleting, let window = notification.object as? NSWindow, window === panel else { return }
        AppLog.chooser.info("Pending link retained after passive focus loss")
    }

    private func cancelCurrentPresentation(_ cause: PresentationEnd = .replacement) {
        if selectionCompletion != nil {
            finish(with: nil, cause: cause)
        } else if let recoveryCancelHandler {
            finishRecovery(executing: recoveryCancelHandler, cause: cause)
        }
    }

    private func finish(with destination: OpenDestination?, cause: PresentationEnd = .explicit) {
        guard !isCompleting else { return }
        isCompleting = true
        let completion = selectionCompletion
        endPresentationState(cause: cause)

        if let destination {
            AppLog.chooser.info("Chooser selected destination: \(destination.browser.name, privacy: .public)")
        } else if cause.defersLink {
            AppLog.chooser.info("Chooser deferred")
        } else {
            AppLog.chooser.info("Chooser cancelled")
        }

        isCompleting = false
        completion?(destination)
    }

    private func finishRecovery(executing action: @MainActor @Sendable () -> Void, cause: PresentationEnd = .explicit) {
        guard !isCompleting else { return }
        isCompleting = true
        endPresentationState(cause: cause)

        isCompleting = false
        action()
    }

    private func endPresentationState(cause: PresentationEnd) {
        let deferredLink = cause.defersLink ? currentLink : nil
        let closingPanel = tearDownPanel(orderingOut: !cause.defersLink)

        selectionCompletion = nil
        recoveryCancelHandler = nil

        if let closingPanel, cause.defersLink {
            fadeOutAndOrderOut(closingPanel)
        }
        if let deferredLink {
            onDeferLink(deferredLink)
        }
    }

    @discardableResult
    private func tearDownPanel(orderingOut: Bool = true) -> ChooserPanel? {
        clickMonitor = nil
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
        if orderingOut {
            closingPanel?.orderOut(nil)
        }
        closingPanel?.delegate = nil
        panel = nil
        currentLink = nil
        return closingPanel
    }

    private func fadeOutAndOrderOut(_ panel: NSPanel) {
        panel.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            panel.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                panel.orderOut(nil)
            }
        })
    }

    private func show(_ panel: ChooserPanel, contentView: NSView, size: NSSize) {
        let geometry = screenGeometry()
        let maximumSize = NSSize(
            width: max(1, geometry.visibleFrame.width - 16),
            height: max(1, geometry.visibleFrame.height - 16)
        )
        let fittedSize = NSSize(width: min(size.width, maximumSize.width), height: min(size.height, maximumSize.height))
        panel.maxSize = maximumSize
        panel.setContentSize(fittedSize)
        contentView.setFrameSize(fittedSize)
        panel.delegate = self
        panel.contentView = RoundedClipView(contentView: contentView, cornerRadius: 14)
        panel.setFrameOrigin(Self.position(for: fittedSize, visibleFrame: geometry.visibleFrame, mouseLocation: geometry.mouseLocation))
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.alphaValue = 0
        self.panel = panel
        currentChooserView = contentView as? ChooserView
        currentRecoveryView = contentView as? ChooserRecoveryView
        // Give the chooser initial focus so AppKit follows the configured Tab order when the panel first appears.
        panel.initialFirstResponder = contentView
        isCompleting = false

        clickMonitor = ChooserClickMonitor(panel: panel, events: mouseEvents, startedAt: now(), isStatusItemClick: isStatusItemClick) { [weak self, weak panel] in
            guard let self, let panel, self.panel === panel else { return }
            self.cancelCurrentPresentation(.outsideClick)
        }
        displayPanel(panel)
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

private final class ChooserPanel: NSPanel {
    var keyHandler: ((NSEvent) -> Bool)?
    var flagsChangedHandler: ((NSEvent) -> Bool)?

    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        true
    }

    override func keyDown(with event: NSEvent) {
        if keyHandler?(event) == true {
            return
        }

        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if ChooserKeyTranslator.isConfirm(event.keyCode),
           keyHandler?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func flagsChanged(with event: NSEvent) {
        if flagsChangedHandler?(event) == true {
            return
        }

        super.flagsChanged(with: event)
    }
}

private final class RoundedClipView: NSView {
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
}
