import AppKit

struct MenuFeedbackAnchor: Equatable {
    let point: NSPoint
    let screen: NSRect
    private(set) var showsArrow = true
    var arrowHeight: CGFloat { showsArrow ? 7 : 0 }

    @MainActor static func current(for item: NSStatusItem) -> Self? {
        guard let button = item.button, let window = button.window, let display = window.screen else { return nil }
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        guard !rect.isEmpty, display.frame.contains(NSPoint(x: rect.midX, y: rect.midY)) else { return nil }
        // The button can end inside the menu bar, above the usable window area.
        let top = min(rect.minY, display.visibleFrame.maxY)
        return Self(point: NSPoint(x: rect.midX, y: top), screen: display.frame)
    }

    @MainActor static func visible(for item: NSStatusItem) -> Self? {
        guard item.isVisible, NSMenu.menuBarVisible(), let button = item.button,
              !button.isHiddenOrHasHiddenAncestor, let window = button.window,
              window.isVisible, window.occlusionState.contains(.visible),
              let anchor = current(for: item) else { return nil }
        return anchor
    }

    // Only immediate feedback for a user action can appear without a visible icon.
    @MainActor static func actionFeedback(for item: NSStatusItem) -> Self? {
        if let anchor = visible(for: item) { return anchor }
        guard let frame = (item.button?.window?.screen ?? NSScreen.main)?.visibleFrame else { return nil }
        return Self(point: NSPoint(x: frame.midX, y: frame.maxY), screen: frame, showsArrow: false)
    }

    func frame(for size: NSSize) -> NSRect {
        // Give the arrow more room when the item is at either end of the bar.
        let left = min(8, max(3, point.x - screen.minX - 21))
        let right = min(8, max(3, screen.maxX - point.x - 21))
        let x = min(max(point.x - size.width / 2, screen.minX + left), screen.maxX - size.width - right)
        let gap: CGFloat = showsArrow ? 1 : 6
        return NSRect(origin: NSPoint(x: x, y: point.y - gap - size.height), size: size)
    }
}

/// Even an inactive app's popover can receive keys while the chooser is closing.
final class MenuFeedbackPanel: LinkPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private let background: NSVisualEffectView
    private let bodyHeight: CGFloat
    private(set) var tipX: CGFloat = 0
    let reminder: KnownUpdate?

    init(text: String, anchor: MenuFeedbackAnchor, reminder: KnownUpdate? = nil) {
        self.reminder = reminder
        let message = NSTextField(labelWithString: text)
        message.font = .systemFont(ofSize: 12, weight: .medium)
        message.textColor = .labelColor
        message.alignment = .center
        message.lineBreakMode = .byWordWrapping
        message.maximumNumberOfLines = 2
        message.preferredMaxLayoutWidth = 206
        message.translatesAutoresizingMaskIntoConstraints = false

        let bodyHeight = max(38, message.fittingSize.height + 14)
        self.bodyHeight = bodyHeight
        let background = NSVisualEffectView()
        self.background = background
        let size = NSSize(width: 230, height: bodyHeight + anchor.arrowHeight)
        super.init(contentRect: anchor.frame(for: size))
        if reminder != nil {
            // VoiceOver reads the window title in the foreground and the
            // text field's value and label in the background.
            title = "Eligo \(text)"
            message.setAccessibilityLabel("Eligo")
        } else {
            title = text
        }
        ignoresMouseEvents = true
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        contentView = background
        background.addSubview(message)
        NSLayoutConstraint.activate([
            message.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 12),
            message.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -12),
            // The arrow adds height only above the body.
            message.centerYAnchor.constraint(equalTo: background.bottomAnchor, constant: -bodyHeight / 2)
        ])
        position(at: anchor)
    }

    func position(at anchor: MenuFeedbackAnchor) {
        let size = NSSize(width: frame.width, height: bodyHeight + anchor.arrowHeight)
        let target = anchor.frame(for: size)
        let resized = frame.size != size
        if frame != target { setFrame(target, display: true) }
        let tip = anchor.point.x - frame.minX
        guard resized || tip != tipX || background.maskImage == nil else { return }
        tipX = tip
        // One silhouette for the material and its window shadow, including the arrow.
        let width = frame.width
        let height = frame.height
        let top = height - anchor.arrowHeight
        let base = min(max(tip, 14), width - 14)
        let left = min(14, base - 7)
        let right = min(14, width - base - 7)
        background.maskImage = NSImage(size: frame.size, flipped: false) { _ in
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 14, y: 0))
            path.appendArc(from: NSPoint(x: width, y: 0), to: NSPoint(x: width, y: top), radius: 14)
            path.appendArc(from: NSPoint(x: width, y: top), to: NSPoint(x: base + 7, y: top), radius: right)
            if anchor.showsArrow {
                path.line(to: NSPoint(x: base + 7, y: top))
                path.curve(to: NSPoint(x: tip, y: height), controlPoint1: NSPoint(x: base + 4, y: top),
                           controlPoint2: NSPoint(x: tip + 1.3, y: height))
                path.curve(to: NSPoint(x: base - 7, y: top), controlPoint1: NSPoint(x: tip - 1.3, y: height),
                           controlPoint2: NSPoint(x: base - 4, y: top))
            }
            path.appendArc(from: NSPoint(x: 0, y: top), to: .zero, radius: left)
            path.appendArc(from: .zero, to: NSPoint(x: 14, y: 0), radius: 14)
            path.close()
            NSColor.white.setFill()
            path.fill()
            return true
        }
        invalidateShadow()
    }
}
