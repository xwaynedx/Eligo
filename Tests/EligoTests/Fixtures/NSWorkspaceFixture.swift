import AppKit

@main
struct NSWorkspaceFixture {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let showsWindow = Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool == false
        application.setActivationPolicy(showsWindow ? .regular : .prohibited)
        let delegate = FixtureDelegate(showsWindow: showsWindow)
        application.delegate = delegate
        // A crashed test host must not leave a resident fixture behind.
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { application.terminate(nil) }
        withExtendedLifetime(delegate) { application.run() }
    }
}

@MainActor
private final class FixtureDelegate: NSObject, NSApplicationDelegate {
    private let window: NSWindow?
    private var received: [URL] = []

    init(showsWindow: Bool) {
        window = showsWindow ? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 100),
                                        styleMask: [.titled], backing: .buffered, defer: false) : nil
        super.init()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let window {
            window.title = urls.first?.lastPathComponent ?? ""
            window.makeKeyAndOrderFront(nil)
            application.activate(ignoringOtherApps: true)
        }
        received.append(contentsOf: urls)
        let file = Bundle.main.bundleURL.deletingLastPathComponent()
            .appendingPathComponent("records/\(ProcessInfo.processInfo.processIdentifier)-urls.json")
        do {
            try JSONEncoder().encode(received).write(to: file, options: .atomic)
        } catch {
            FileHandle.standardError.write(Data("Could not record URL delivery: \(error)\n".utf8))
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let record: [String: Any] = [
            "processIdentifier": ProcessInfo.processInfo.processIdentifier,
            "launchID": UUID().uuidString,
            "bundleIdentifier": Bundle.main.bundleIdentifier!,
            "arguments": Array(ProcessInfo.processInfo.arguments.dropFirst())
        ]
        let records = Bundle.main.bundleURL.deletingLastPathComponent()
            .appendingPathComponent("records", isDirectory: true)
        do {
            let data = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
            try data.write(
                to: records.appendingPathComponent("\(ProcessInfo.processInfo.processIdentifier).json"),
                options: .atomic
            )
        } catch {
            FileHandle.standardError.write(Data("NSWorkspace fixture could not record launch: \(error)\n".utf8))
            NSApplication.shared.terminate(nil)
        }
    }
}
