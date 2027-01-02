import AppKit

// Standalone entry point. Both bundles link the original Eligo sources except main.swift.
@MainActor
enum Check {
    static let root = Bundle.main.bundleURL.deletingLastPathComponent()
    static let output = root.appendingPathComponent("evidence")
    static let full = root.lastPathComponent == "fullscreen"
    static let sourceID = "test.eligo.mac27.source"
    static let chromeID = "com.google.Chrome"
    static var front: NSRunningApplication? { NSWorkspace.shared.frontmostApplication }
    static var now: Double { ProcessInfo.processInfo.systemUptime }
    static func file(_ name: String) -> URL { output.appendingPathComponent(name) }
    static func has(_ name: String) -> Bool { FileManager.default.fileExists(atPath: file(name).path) }
    static func mark(_ name: String, _ value: String = "yes") {
        do { try value.write(to: file(name), atomically: true, encoding: .utf8) }
        catch { fatalError("Cannot record \(name): \(error)") }
    }
    static func log(_ message: String) {
        let text = "\(message) t=\(String(format: "%.3f", now)) app=\(Bundle.main.bundleIdentifier ?? "?") front=\(front?.bundleIdentifier ?? "-") pid=\(front?.processIdentifier ?? -1)\n"
        FileHandle.standardOutput.write(Data(text.utf8))
    }
    static func fail(_ why: String) -> Never {
        log("FAIL \(why)")
        mark("failed", why)
        exit(1)
    }
    static func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
    static func wait(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let end = now + seconds
        while now < end {
            if condition() { return true }
            await pause(50)
        }
        return condition()
    }
    @discardableResult
    static func shot(_ name: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-m", "-t", "png", file(name + ".png").path]
        do { try p.run() } catch { log("Screenshot error: \(error)"); return false }
        p.waitUntilExit()
        let ok = p.terminationStatus == 0 && has(name + ".png")
        log("capture=\(name) saved=\(ok)")
        return ok
    }
    // Read the real display captures, including both applications. A wallpaper-only
    // capture or an invisible chooser must not count as a successful screen check.
    static func verifyFrames(screen: NSRect, panel: NSRect) {
        let images = ["00-source", "01-before-cancel", "02-after-cancel"].compactMap { name -> NSBitmapImageRep? in
            guard let data = try? Data(contentsOf: file(name + ".png")) else { return nil }
            return NSBitmapImageRep(data: data)
        }
        guard images.count == 3 else { fail("Missing PNG screen data") }
        let w = images[0].pixelsWide, h = images[0].pixelsHigh
        guard w > 0 && h > 0 && images.allSatisfy({ $0.pixelsWide == w && $0.pixelsHigh == h }) else {
            fail("Different display sizes")
        }
        var samples = 0, background = 0, covered = 0, returned = 0, panelSamples = 0
        for y in stride(from: 2, to: h, by: max(3, h / 180)) {
            for x in stride(from: 2, to: w, by: max(3, w / 280)) {
                let px = screen.minX + CGFloat(x) * screen.width / CGFloat(w)
                let py = screen.maxY - CGFloat(y) * screen.height / CGFloat(h)
                let isPanel = panel.insetBy(dx: 3, dy: 3).contains(NSPoint(x: px, y: py))
                let pixels = images.compactMap { $0.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) }
                guard pixels.count == 3 else { fail("Unreadable screenshot pixels") }
                let teal = pixels.map { abs($0.redComponent - 0.07) < 0.09 && abs($0.greenComponent - 0.26) < 0.09 && abs($0.blueComponent - 0.34) < 0.09 }
                samples += 1
                if teal[0] && teal[1] && teal[2] { background += 1 }
                if isPanel && teal[0] {
                    panelSamples += 1
                    if !teal[1] { covered += 1 }
                    if teal[2] { returned += 1 }
                }
            }
        }
        let result = "screen=\(w)x\(h) sourcePixels=\(background)/\(samples) overlay=\(covered)/\(panelSamples) restored=\(returned)/\(panelSamples)"
        log(result)
        mark("pixels", result)
        guard background * 2 > samples, panelSamples > 0, covered * 2 > panelSamples, returned * 10 > panelSamples * 9 else {
            fail("Screenshots did not confirm the source, overlay and restored background; inspect captures")
        }
    }
    static func numbers() -> [Int] {
        NSWindow.windowNumbers(options: .allApplications)?.map(\.intValue) ?? []
    }
}

@MainActor
final class Sender: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow!
    var entered = false
    var failed = false
    var changes = 0
    var offSpace = false
    var tracking = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(changed),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 540),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = "Link Source"
        window.backgroundColor = NSColor(srgbRed: 0.07, green: 0.26, blue: 0.34, alpha: 1)
        window.collectionBehavior = [.fullScreenPrimary]
        window.delegate = self
        let content = window.contentView!
        let title = NSTextField(labelWithString: "Link Source")
        let detail = NSTextField(labelWithString: "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)   /   Window \(window.windowNumber)")
        for label in [title, detail] {
            label.textColor = .white
            label.font = .systemFont(ofSize: label === title ? 32 : 15, weight: .medium)
            label.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(label)
            label.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 56).isActive = true
        }
        title.topAnchor.constraint(equalTo: content.topAnchor, constant: 58).isActive = true
        detail.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8).isActive = true
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        Task { await run() }
    }

    @objc func changed(_ notification: Notification) {
        if tracking { changes += 1 }
        Check.log("spaceChanged monitoring=\(tracking) changes=\(changes)")
    }
    func windowDidEnterFullScreen(_ notification: Notification) { entered = true; Check.log("didEnterFullScreen") }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { failed = true; Check.log("didFailToEnterFullScreen") }
    func windowDidExitFullScreen(_ notification: Notification) { entered = false; Check.log("didExitFullScreen") }
    var sourceInFront: Bool {
        Check.front?.processIdentifier == getpid() && window.isKeyWindow && window.isOnActiveSpace
            && window.occlusionState.contains(.visible)
    }
    var fullscreen: Bool {
        guard let screen = window.screen else { return false }
        return entered && window.styleMask.contains(.fullScreen) && window.isOnActiveSpace
            && window.occlusionState.contains(.visible) && window.frame.insetBy(dx: -2, dy: -2).contains(screen.frame)
    }
    func sample(_ step: String) {
        Check.log("\(step) id=\(window.windowNumber) frame=\(window.frame) screen=\(String(describing: window.screen?.frame)) full=\(fullscreen) onSpace=\(window.isOnActiveSpace) key=\(window.isKeyWindow) changes=\(changes) offSpace=\(offSpace)")
    }
    func run() async {
        let ready = await Check.wait(8) { self.sourceInFront }
        sample("desktop")
        if !Check.full {
            guard ready else { Check.fail("Source app did not reach the foreground before recall") }
            Check.mark("source-ready")
            return
        }
        if ready {
            await Check.pause(400)
            window.toggleFullScreen(nil)
            _ = await Check.wait(12) { self.failed || (self.fullscreen && self.sourceInFront) }
            await Check.pause(900)
        }
        sample("preflight")
        guard fullscreen && sourceInFront else {
            Check.shot("source-unavailable")
            Check.mark("no-fullscreen", "No verified native full-screen source; link was not opened")
            return
        }
        let id = window.windowNumber
        let baseline = Check.shot("00-source")
        guard fullscreen && sourceInFront else { Check.fail("Lost full-screen source before opening") }
        tracking = true
        Check.mark("source-id", String(id))
        let target = Check.root.appendingPathComponent("Eligo.app")
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.addsToRecentItems = false
        let link = URL(string: "https://example.com/eligo-macos27-fullscreen")!
        Check.log("open URL via LaunchServices")
        NSWorkspace.shared.open([link], withApplicationAt: target, configuration: config) { _, error in
            if let error { Task { @MainActor in Check.fail("Open failed: \(error)") } }
        }
        let timeout = Check.now + 24
        var seen = false
        while !Check.has("cancelled") && Check.now < timeout {
            if !fullscreen { offSpace = true }
            if !seen && Check.has("visible") {
                seen = true
                sample("with-chooser")
                Check.mark("source-sampled")
            }
            await Check.pause(25)
        }
        guard seen && Check.has("cancelled") else { Check.fail("Chooser did not reach cancellation") }
        let deadline = Check.now + 2.0
        while Check.now < deadline {
            if !fullscreen { offSpace = true }
            await Check.pause(25)
        }
        let after = Check.shot("02-after-cancel")
        sample("after-cancel")
        guard fullscreen && sourceInFront && window.windowNumber == id && changes == 0 && !offSpace else {
            Check.fail("Source/Space/focus changed across open or cancellation")
        }
        guard baseline && after && Check.has("01-before-cancel.png") else {
            Check.fail("Full-screen state observed; screen capture unavailable")
        }
        let frame = NSRectFromString(try! String(contentsOf: Check.file("panel-frame"), encoding: .utf8))
        Check.verifyFrames(screen: window.screen!.frame, panel: frame)
        Check.mark("complete", "sourceWindow=\(id) didEnterFullScreen=true sameWindow=true spaceChanges=0 sourceKeyAfter=true")
    }
}

@MainActor
final class Host {
    let router = URLRouter()
    let browsers = BrowserRepository()
    let language = AppLanguageStore()
    let delegate: AppDelegate
    init() {
        let setup = SetupGuideStore()
        setup.markSetupAutoShown()
        delegate = AppDelegate(browserRepository: browsers, setupGuideStore: setup,
                               appLanguageStore: language, urlRouter: router)
    }
    var panel: NSWindow? {
        guard case .awaitingUser(let context) = router.phase, context.surface == .chooser, context.isInFront(),
              let w = NSApp.keyWindow as? LinkPanel, w.isVisibleForInput, w.alphaValue > 0.99 else { return nil }
        return w
    }
    func press(_ window: NSWindow, _ key: UInt16, _ text: String, shift: Bool = false) {
        guard NSApp.keyWindow === window, window.isKeyWindow,
              let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [],
                  timestamp: Check.now, windowNumber: window.windowNumber, context: nil, characters: text,
                  charactersIgnoringModifiers: text, isARepeat: false, keyCode: key) else { Check.fail("No key chooser") }
        Check.log("NSApp.sendEvent keyCode=\(key) shift=\(shift) window=\(window.windowNumber)")
        NSApp.sendEvent(e)
    }
    func run() async {
        guard await Check.wait(15, { !self.browsers.isScanning }) else { Check.fail("Browser discovery timed out") }
        guard let controller = Mirror(reflecting: delegate).children.first(where: { $0.label == "menuBarController" })?.value as? MenuBarController else {
            Check.fail("Status menu was not installed")
        }
        let menu = controller.menu
        let i = menu.indexOfItem(withTitle: language.text("Settings"))
        guard i >= 0 else { Check.fail("No Settings menu item") }
        menu.performActionForItem(at: i)
        guard await Check.wait(8, { NSApp.activationPolicy() == .regular && NSApp.windows.contains { $0 is EligoWindow && $0.isVisible } }) else {
            Check.fail("Settings did not open on the desktop")
        }
        await Check.pause(600)
        Check.log("Settings open, policy=regular; browsers=\(browsers.enabledBrowsers.map(\.bundleIdentifier))")
        Check.mark("ready")
        if Check.full {
            guard await Check.wait(35, { Check.has("source-id") }) else { Check.fail("No native fullscreen preflight") }
            await checkCancel()
        } else {
            await checkChrome(controller)
        }
    }
    func visibleChooser() async -> NSWindow {
        guard await Check.wait(10, { self.panel != nil }), let w = panel else {
            Check.shot("no-key-chooser")
            Check.fail("No visible key chooser")
        }
        await Check.pause(400)
        guard panel === w else { Check.fail("Chooser did not stay visible and key") }
        Check.log("Chooser id=\(w.windowNumber) frame=\(w.frame) key=\(w.isKeyWindow) activeSpace=\(w.isOnActiveSpace) unoccluded=\(w.occlusionState.contains(.visible))")
        return w
    }
    func checkCancel() async {
        let w = await visibleChooser()
        let source = Int(try! String(contentsOf: Check.file("source-id"), encoding: .utf8))!
        let stack = Check.numbers()
        let above = stack.firstIndex(of: w.windowNumber).flatMap { p in stack.firstIndex(of: source).map { p < $0 } } ?? false
        Check.log("chooserAboveSource=\(above) source=\(source)")
        Check.mark("panel-frame", NSStringFromRect(w.frame))
        Check.mark("visible")
        Check.shot("01-before-cancel")
        guard await Check.wait(3, { Check.has("source-sampled") }) else { Check.fail("Source stopped responding") }
        guard above, panel === w, w.isOnActiveSpace, w.occlusionState.contains(.visible) else { Check.fail("Chooser is not over the source window") }
        press(w, 53, "\u{1b}")
        guard await Check.wait(3, { !w.isVisible && self.router.activeRequestID == nil }) && router.deferredLinkStore.items.isEmpty else {
            Check.fail("Esc did not dismiss and discard the link")
        }
        Check.mark("cancelled")
    }
    func checkChrome(_ controller: MenuBarController) async {
        guard await Check.wait(40, { Check.has("source-ready") }) else { Check.fail("No source for warm recall") }
        await Check.pause(500)
        let expectedPID = try! String(contentsOf: Check.file("warm-pid"), encoding: .utf8)
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: Check.chromeID).filter { !$0.isTerminated }
        Check.log("::notice title=Warm precondition::expectedPID=\(expectedPID) Chrome=\(running.map(\.processIdentifier))")
        guard running.count == 1, let chrome = running.first, String(chrome.processIdentifier) == expectedPID,
              chrome.isFinishedLaunching, Check.has("normal-ready"),
              Check.front?.bundleIdentifier == Check.sourceID else { Check.fail("Warm Chrome/source precondition failed") }
        let url = URL(string: try! String(contentsOf: Check.file("link"), encoding: .utf8))!
        Check.mark("warm-background", "Chrome PID=\(chrome.processIdentifier) foreground=\(Check.front?.bundleIdentifier ?? "-")")
        Check.shot("01-background")
        let deferred = router.deferLink(IncomingLink(url: url))
        let menu = controller.menu
        controller.menuNeedsUpdate(menu)
        guard let index = menu.items.firstIndex(where: { $0.representedObject as? DeferredID == deferred.id }),
              menu.items[index].isEnabled, controller.validateMenuItem(menu.items[index]) else { Check.fail("No deferred menu item") }
        guard Check.front?.bundleIdentifier == Check.sourceID, !chrome.isActive, !chrome.isTerminated else {
            Check.fail("The previously running Chrome was not in the background at recall")
        }
        Check.log("::notice title=Menu recall::Chrome already running pid=\(chrome.processIdentifier); recall menu item=\(menu.items[index].title)")
        menu.performActionForItem(at: index)
        guard !router.deferredLinkStore.contains(deferred.id), router.activeRequestID != nil else { Check.fail("Menu did not recall the link") }
        let w = await visibleChooser()
        let rows = DestinationCatalog(enabledBrowsers: browsers.enabledBrowsers).normalDestinations
        let keys: [UInt16] = [18,19,20,21,23,22,26,28,25,29]
        guard let i = rows.firstIndex(where: { $0.browser.bundleIdentifier == Check.chromeID }), i < keys.count,
              !chrome.isTerminated && Check.front?.bundleIdentifier == Check.sourceID else { Check.fail("Chrome missing or source lost before selection") }
        Check.shot("02-recalled-chooser")
        guard panel === w, Check.front?.bundleIdentifier == Check.sourceID, !chrome.isTerminated else {
            Check.fail("Lost the source or key chooser before selecting Private")
        }
        Check.log("::notice title=Private selection::Shift+\((i+1)%10) browser=\(rows[i].browser.bundleIdentifier)")
        let start = Check.now
        press(w, keys[i], String((i + 1) % 10), shift: true)
        let inFront = await Check.wait(12) { Check.front?.processIdentifier == chrome.processIdentifier && chrome.isActive }
        let ms = Int(1000 * (Check.now - start))
        Check.log("::notice title=Chrome foreground::warmChromeFront=\(inFront) deltaMs=\(ms) pid=\(chrome.processIdentifier)")
        let received = await Check.wait(10) { Check.has("private-focused") && self.router.activeRequestID == nil }
        await Check.pause(800)
        Check.shot("03-chrome")
        Check.log("::notice title=After selection::isolatedPageFocused=\(Check.has("private-focused")) routerFinished=\(router.activeRequestID == nil) chooserClosed=\(!w.isVisible)")
        guard received, inFront, !chrome.isTerminated, chrome.isActive,
              Check.front?.processIdentifier == chrome.processIdentifier, !w.isVisible else {
            Check.fail("Chrome foreground, isolated focused page or router completion missing")
        }
        Check.mark("complete", "menuRecall=true warmChromePID=\(chrome.processIdentifier) frontPID=\(Check.front!.processIdentifier) isolatedFocusedPage=true frontMs=\(ms)")
    }
}

// Capture Chrome's own PID before Eligo takes focus. The open tool has already exited.
if Bundle.main.bundleIdentifier != Check.sourceID && !Check.full {
    guard let chrome = Check.front, chrome.bundleIdentifier == Check.chromeID,
          chrome.bundleURL?.standardizedFileURL.path == "/Applications/Google Chrome.app",
          chrome.isFinishedLaunching, Check.has("normal-ready") else {
        Check.fail("The installed Chrome was not frontmost after opening the regular page")
    }
    Check.mark("warm-pid", String(chrome.processIdentifier))
    Check.log("::notice title=Regular Chrome ready::pid=\(chrome.processIdentifier) front=true")
}

let app = NSApplication.shared
if Bundle.main.bundleIdentifier == Check.sourceID {
    app.setActivationPolicy(.regular)
    let sender = Sender()
    app.delegate = sender
    withExtendedLifetime(sender) { app.run() }
} else {
    let host = Host()
    app.delegate = host.delegate
    Task { @MainActor in await Check.pause(350); await host.run() }
    withExtendedLifetime(host) { app.run() }
}
