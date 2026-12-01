import AppKit

/// Only the AppKit event registration boundary is replaceable in tests.
struct ChooserMouseEvents {
    var addLocal: (NSEvent.EventTypeMask, @escaping (NSEvent) -> NSEvent?) -> Any? = {
        NSEvent.addLocalMonitorForEvents(matching: $0, handler: $1)
    }
    var addGlobal: (NSEvent.EventTypeMask, @escaping (NSEvent) -> Void) -> Any? = {
        NSEvent.addGlobalMonitorForEvents(matching: $0, handler: $1)
    }
    var remove: (Any) -> Void = { NSEvent.removeMonitor($0) }
}

/// A focus notification has no user-intent provenance. Observe actual clicks
/// instead, so a browser's delayed window activation cannot discard a URL.
/// The owner drops this observation before completing its presentation.
final class ChooserClickMonitor {
    private let tokens: [Any]
    private let remove: (Any) -> Void

    @MainActor
    init(
        panel: NSPanel,
        events: ChooserMouseEvents,
        startedAt: TimeInterval,
        isStatusItemClick: @escaping @MainActor (NSEvent) -> Bool = { _ in false },
        onOutsideClick: @escaping @MainActor () -> Void
    ) {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        // AppKit calls both monitors on the main thread. Either may see a click
        // inside the chooser before a Private button sends its action.
        let handleClick: (NSEvent) -> Void = { [weak panel] event in
            MainActor.assumeIsolated {
                guard let panel, event.timestamp > startedAt, !isStatusItemClick(event),
                      !Self.belongsToChooser(event.window, panel: panel) else { return }
                onOutsideClick()
            }
        }
        let local = events.addLocal(mask) { event in
            handleClick(event)
            return event // Never swallow the user's click in another Eligo window.
        }
        let global = events.addGlobal(mask, handleClick)
        tokens = [local, global].compactMap { $0 }
        remove = events.remove
        if local == nil || global == nil {
            AppLog.chooser.error("Could not install all chooser outside-click monitors; Escape remains available")
        }
    }

    deinit {
        tokens.forEach(remove)
    }

    @MainActor
    private static func belongsToChooser(_ window: NSWindow?, panel: NSPanel) -> Bool {
        var current = window
        while let candidate = current {
            if candidate === panel { return true }
            current = candidate.parent
        }
        return false
    }
}
