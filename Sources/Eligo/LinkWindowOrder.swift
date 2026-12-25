import AppKit

/// One activation can raise several Eligo windows before the open event arrives.
@MainActor
final class LinkWindowOrder {
    enum Restoration {
        case unchanged
        case expired
        case anchorDisappeared
        case restored
    }

    struct Snapshot {
        let frontToBack: [Int]
        let appWindows: Set<Int>
        let eligibleWindows: Set<Int>
        var keySheet: (sheet: Int, owner: Int)?

        @MainActor
        static func current() -> Snapshot {
            let windows = NSApp.windows
            let ordinary = windows.compactMap { window -> Int? in
                guard window is EligoWindow, window.isVisible, !window.isMiniaturized,
                      window.isOnActiveSpace else { return nil }
                return window.windowNumber
            }
            guard !ordinary.isEmpty else { return Snapshot(frontToBack: [], appWindows: [], eligibleWindows: []) }
            // Only the window numbers on the current Space are needed.
            let numbers = NSWindow.windowNumbers(options: .allApplications) ?? []
            var order = Snapshot(frontToBack: numbers.map(\.intValue),
                                 appWindows: Set(windows.map(\.windowNumber)), eligibleWindows: Set(ordinary))
            if let sheet = NSApp.keyWindow, var owner = sheet.sheetParent {
                while let parent = owner.sheetParent { owner = parent }
                order.keySheet = (sheet.windowNumber, owner.windowNumber)
            }
            return order
        }
    }

    // Cmd-Tab can activate the app without delivering an open event. Bound
    // the lifetime of that activation's order without delaying any delivery.
    private static let activationLifetime: TimeInterval = 0.25
    private let now: @MainActor () -> TimeInterval
    private let snapshot: @MainActor () -> Snapshot
    private let orderBelow: @MainActor (Int, Int) -> Void
    private var captured: (order: Snapshot, time: TimeInterval)?

    private static func moveBelow(_ number: Int, _ anchor: Int) {
        NSApp.window(withWindowNumber: number)?.order(.below, relativeTo: anchor)
    }

    init(now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         snapshot: @escaping @MainActor () -> Snapshot = Snapshot.current,
         orderBelow: @escaping @MainActor (Int, Int) -> Void = LinkWindowOrder.moveBelow) {
        self.now = now
        self.snapshot = snapshot
        self.orderBelow = orderBelow
    }

    func capture(includingEmpty: Bool = false) {
        let time = now()
        let order = snapshot()
        captured = includingEmpty || !order.eligibleWindows.isEmpty ? (order, time) : nil
    }

    func discard() {
        captured = nil
    }

    func restore() -> Restoration? {
        guard let (before, time) = captured else { return nil }
        discard()
        guard now() - time < Self.activationLifetime else { return .expired }
        guard !before.eligibleWindows.isEmpty else { return .unchanged }
        return Self.restore(from: before, to: snapshot(), orderBelow: orderBelow)
    }

    static func orderOutPreservingSheetOrder(_ panel: NSPanel) {
        guard panel.isKeyWindow, NSApp.windows.contains(where: { $0 is EligoWindow && $0.attachedSheet != nil }) else {
            panel.orderOut(nil)
            return
        }
        // Use the order at dismissal, independent of the earlier link activation.
        let before = Snapshot.current()
        panel.orderOut(nil)
        let current = Snapshot.current()
        guard let keySheet = current.keySheet, before.eligibleWindows.contains(keySheet.owner) else { return }
        _ = restore(from: before, to: current, orderBelow: moveBelow)
    }

    static func restore(from before: Snapshot, to current: Snapshot,
                        orderBelow: (Int, Int) -> Void) -> Restoration {
        var indices = Dictionary(uniqueKeysWithValues: current.frontToBack.enumerated().map { ($1, $0) })
        // AppKit can raise the new key sheet before its owner. Move the whole
        // group via the owner even when only the sheet has crossed the anchor.
        if let keySheet = current.keySheet, let sheet = indices[keySheet.sheet], let owner = indices[keySheet.owner] {
            indices[keySheet.owner] = min(sheet, owner)
        }
        let eligible = before.eligibleWindows.intersection(current.eligibleWindows)
        var missingAnchor = false
        var restoredAnchor: Int?
        // Rebuild each group back to front, using the nearest surviving external
        // window. A higher-level window always stays ahead and cannot start a move.
        for (offset, window) in before.frontToBack.enumerated().reversed() where eligible.contains(window) {
            guard let index = indices[window] else { continue }
            for anchor in before.frontToBack[..<offset].reversed() where !before.appWindows.contains(anchor) {
                guard !current.appWindows.contains(anchor) else { break }
                guard let anchorIndex = indices[anchor] else {
                    missingAnchor = true
                    continue
                }
                if index < anchorIndex || restoredAnchor == anchor {
                    orderBelow(window, anchor)
                    restoredAnchor = anchor
                }
                break
            }
        }
        if restoredAnchor != nil { return .restored }
        return missingAnchor ? .anchorDisappeared : .unchanged
    }
}
