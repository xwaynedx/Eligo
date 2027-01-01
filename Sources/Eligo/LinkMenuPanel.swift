import AppKit

/// The window shadow needs the same outline as the popover material.
final class RoundedPanelBackground: NSVisualEffectView {
    private let radius: CGFloat

    init(frame: NSRect, radius: CGFloat) {
        self.radius = radius
        super.init(frame: frame)
        material = .popover
        state = .active
        wantsLayer = true
        updateMask()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateMask()
    }

    private func updateMask() {
        guard !bounds.isEmpty, maskImage?.size != bounds.size else { return }
        let corner = min(radius, bounds.width / 2, bounds.height / 2)
        maskImage = NSImage(size: bounds.size, flipped: false) { rect in
            NSColor.white.setFill()
            NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner).fill()
            return true
        }
        if let window, window.isVisible { window.invalidateShadow() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        // The preview can be resized between attaching the content and ordering it on screen.
        DispatchQueue.main.async { [weak window] in window?.invalidateShadow() }
    }
}

/// Menu feedback and confirmation share the chooser's full-screen behavior.
/// Only the confirmation has controls and can take the keyboard.
final class LinkMenuPanel: LinkPanel {
    enum Purpose {
        case queued
        case clearDeferredLinks(count: Int, reply: (Bool) -> Void)
    }

    let heading: NSTextField
    let detail: NSTextField
    let buttons: [NSButton]
    private var completion: ((Bool) -> Void)?

    override var canBecomeKey: Bool { !buttons.isEmpty }
    override var canBecomeMain: Bool { !buttons.isEmpty }

    init(language: AppLanguageStore, purpose: Purpose,
         isPanelVisible: @escaping @MainActor (NSWindow) -> Bool = LinkPanel.isOnScreen) {
        switch purpose {
        case let .clearDeferredLinks(count, reply):
            completion = reply
            heading = NSTextField(labelWithString: count == 1 ? language.text("Clear 1 deferred link?")
                : language.format("Clear %ld deferred links?", count))
            detail = NSTextField(wrappingLabelWithString: language.text("This can’t be undone. The current link and queued links will be kept."))
            let cancel = ChooserActionButton(title: language.text("Cancel"), target: nil, action: #selector(cancelClear))
            cancel.keyEquivalent = "\u{1b}"
            let clear = ChooserActionButton(title: language.text("Clear"), target: nil, action: #selector(confirmClear))
            clear.hasDestructiveAction = true
            cancel.nextKeyView = clear
            clear.nextKeyView = cancel
            buttons = [cancel, clear]
        case .queued:
            heading = NSTextField(labelWithString: language.text("Link queued"))
            detail = NSTextField(wrappingLabelWithString: language.text("To continue editing your rule, choose “Return to Pending Link” from the Eligo menu."))
            buttons = []
        }

        super.init(contentRect: .zero, isPanelVisible: isPanelVisible)
        ignoresMouseEvents = buttons.isEmpty
        title = heading.stringValue
        heading.font = .systemFont(ofSize: 14, weight: .semibold)
        detail.font = .systemFont(ofSize: 13)
        detail.textColor = .secondaryLabelColor
        detail.preferredMaxLayoutWidth = 300
        detail.widthAnchor.constraint(equalToConstant: 300).isActive = true

        let stack = NSStackView(views: [heading, detail])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)
        stack.spacing = 6
        if !buttons.isEmpty {
            for button in buttons {
                button.target = self
                button.bezelStyle = .rounded
                button.widthAnchor.constraint(greaterThanOrEqualToConstant: 84).isActive = true
            }
            let row = NSStackView(views: buttons)
            stack.setCustomSpacing(14, after: detail)
            stack.addArrangedSubview(row)
            row.trailingAnchor.constraint(equalTo: detail.trailingAnchor).isActive = true
        }

        let size = stack.fittingSize
        let background = RoundedPanelBackground(frame: NSRect(origin: .zero, size: size), radius: 14)
        stack.frame = background.bounds
        background.addSubview(stack)
        contentView = background
        setContentSize(size)
        if let cancel = buttons.first {
            // With Keyboard Navigation off, AppKit can leave focus on the panel itself.
            initialFirstResponder = cancel
            makeFirstResponder(cancel)
        }
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let frame = screen.visibleFrame
            let y = buttons.isEmpty ? frame.maxY - size.height - 24 : frame.midY - size.height / 2
            setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: y))
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && event.keyCode == ChooserKeyTranslator.escape {
            cancelClear()
            return
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        Self.isEditShortcut(event) || super.performKeyEquivalent(with: event)
    }

    @objc func cancelClear() { finish(false) }
    @objc private func confirmClear() { finish(true) }

    private func finish(_ confirmed: Bool) {
        guard let completion else { return }
        self.completion = nil
        LinkWindowOrder.orderOutPreservingSheetOrder(self)
        completion(confirmed)
    }
}
