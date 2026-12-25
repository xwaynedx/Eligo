import AppKit

@MainActor
protocol ApplicationActivationPolicyControlling: AnyObject {
    func activationPolicy() -> NSApplication.ActivationPolicy
    @discardableResult
    func setActivationPolicy(_ activationPolicy: NSApplication.ActivationPolicy) -> Bool
    func activate(ignoringOtherApps flag: Bool)
}

extension NSApplication: ApplicationActivationPolicyControlling {}

@MainActor
final class ApplicationPresentationController {
    let panelFocus: LinkPanelFocusController
    private let application: ApplicationActivationPolicyControlling

    init(application: ApplicationActivationPolicyControlling = NSApplication.shared,
         panelFocus: LinkPanelFocusController = LinkPanelFocusController()) {
        self.application = application
        self.panelFocus = panelFocus
    }

    func enterBackgroundMode() {
        transition(to: .accessory)
    }

    func settingsWillShow() {
        transition(to: .regular)
        windowWillShow()
    }

    func windowWillShow(userInitiated: Bool = true) {
        if userInitiated { panelFocus.userChoseWindow() }
        // The chooser can own keyboard focus while another app is still in front.
        application.activate(ignoringOtherApps: true)
    }

    func settingsDidClose() {
        transition(to: .accessory)
    }

    private func transition(to policy: NSApplication.ActivationPolicy) {
        guard application.activationPolicy() != policy else { return }

        guard application.setActivationPolicy(policy) else {
            AppLog.app.error("Failed to change application activation policy to \(String(describing: policy), privacy: .public)")
            return
        }

        AppLog.app.info("Changed application activation policy to \(String(describing: policy), privacy: .public)")
    }
}
