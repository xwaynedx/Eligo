import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let browserRepository: BrowserRepository
    private let routingPreferencesStore: RoutingPreferencesStore
    private let setupGuideStore: SetupGuideStore
    private let appLanguageStore: AppLanguageStore
    private let launchAtLoginController: LaunchAtLoginController
    private let defaultBrowserController: DefaultBrowserController
    private let activator = NSRunningApplicationActivator()
    private let browserLauncher = BrowserLauncher()
    private let applicationPresentationController: ApplicationPresentationController
    private let updateChecker: UpdateChecker
    private lazy var chooserWindowController = ChooserWindowController(appLanguageStore: appLanguageStore, isStatusItemClick: { [weak self] in
        self?.menuBarController?.isMenuInteraction(in: $0.window, at: $0.locationInWindow) == true
    }, onWillDismiss: { [applicationPresentationController, urlRouter] reason in
        applicationPresentationController.panelFocus.panelWillClose(reason, hasQueuedLink: urlRouter.pendingCount > 0)
    }, onDeferLink: { [weak self] link in
        self?.urlRouter.deferLink(link)
        self?.menuBarController?.showDeferredLinkFeedback()
    })
    private lazy var applicationMenuController = ApplicationMenuController(appLanguageStore: appLanguageStore)
    private let urlRouter: URLRouter
    private let replyToOpenOrPrint: (NSApplication, NSApplication.DelegateReply) -> Void
    private var menuBarController: MenuBarController?
    private lazy var settingsWindowController = SettingsWindowController(
        browserRepository: browserRepository,
        routingPreferencesStore: routingPreferencesStore,
        appLanguageStore: appLanguageStore,
        launchAtLoginController: launchAtLoginController,
        defaultBrowserController: defaultBrowserController,
        applicationPresentationController: applicationPresentationController,
        updateChecker: updateChecker
    )
    private var aboutWindowController: AboutWindowController?
    private var welcomeWindowController: WelcomeWindowController?
    private lazy var linkRoutingCoordinator = LinkRoutingCoordinator(
        browserRepository: browserRepository,
        destinationLauncher: browserLauncher,
        chooser: chooserWindowController,
        activator: activator,
        routingPolicy: RoutingPolicy(),
        routingPreferencesStore: routingPreferencesStore,
        appLanguageStore: appLanguageStore,
        editorContext: { [settingsWindowController] in settingsWindowController.pendingRuleContext },
        onOpenSettings: { [weak self] in self?.settingsWindowController.showFromRecovery() },
        onCreateRule: { [weak self] host, destination, completion in
            self?.settingsWindowController.requestRuleFromChooser(
                host: host, destination: destination, completion: completion
            )
        }
    )

    init(
        browserRepository: BrowserRepository = BrowserRepository(),
        routingPreferencesStore: RoutingPreferencesStore = RoutingPreferencesStore(),
        setupGuideStore: SetupGuideStore = SetupGuideStore(),
        appLanguageStore: AppLanguageStore = AppLanguageStore(),
        launchAtLoginController: LaunchAtLoginController = LaunchAtLoginController(),
        defaultBrowserController: DefaultBrowserController = DefaultBrowserController(),
        urlRouter: URLRouter = URLRouter(),
        applicationPresentationController: ApplicationPresentationController = ApplicationPresentationController(),
        updateChecker: UpdateChecker = UpdateChecker(),
        replyToOpenOrPrint: @escaping (NSApplication, NSApplication.DelegateReply) -> Void = {
            $0.reply(toOpenOrPrint: $1)
        }
    ) {
        self.browserRepository = browserRepository
        self.routingPreferencesStore = routingPreferencesStore
        self.setupGuideStore = setupGuideStore
        self.appLanguageStore = appLanguageStore
        self.launchAtLoginController = launchAtLoginController
        self.defaultBrowserController = defaultBrowserController
        self.urlRouter = urlRouter
        self.applicationPresentationController = applicationPresentationController
        self.updateChecker = updateChecker
        self.replyToOpenOrPrint = replyToOpenOrPrint
        super.init()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        applicationPresentationController.panelFocus.startObserving()
        // A cold launch can deliver Get URL before didFinishLaunching.
        // URLRouter queues the link until installURLRouterHandler() runs.
        installURLHandler()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        applicationPresentationController.enterBackgroundMode()
        NSApp.applicationIconImage = EligoIcon.appIcon()
        applicationMenuController.install()
        LaunchServicesBrowserManager.registerCurrentApplication()

        aboutWindowController = AboutWindowController(
            appLanguageStore: appLanguageStore,
            updateChecker: updateChecker,
            applicationPresentationController: applicationPresentationController
        )
        welcomeWindowController = WelcomeWindowController(
            appLanguageStore: appLanguageStore,
            browserRepository: browserRepository,
            defaultBrowserController: defaultBrowserController,
            updateChecker: updateChecker,
            applicationPresentationController: applicationPresentationController,
            onOpenSettings: { [weak self] in self?.showSettings() },
            onAddFirstRule: { [weak self] in self?.showSettingsRevealingRules() }
        )
        menuBarController = MenuBarController(
            onOpenSettings: { [weak self] in self?.showSettings() },
            onRescanBrowsers: { [weak self] in
                guard let self else { return }
                Task {
                    let result = await self.browserRepository.rescan().value
                    if !result.wasAccepted, result != .superseded {
                        self.showSettings()
                    }
                }
            },
            onHelpSetDefaultBrowser: { [weak self] in self?.showSettings() },
            onOpenAbout: { [weak self] in self?.showAbout() },
            onShowWelcomeGuide: { [weak self] in self?.welcomeWindowController?.show() },
            routingPreferencesStore: routingPreferencesStore,
            appLanguageStore: appLanguageStore,
            updateChecker: updateChecker,
            router: urlRouter, activator: activator,
            onQuit: {
                NSApp.terminate(nil)
            }
        )

        installURLRouterHandler()
        presentSetupGuideIfActivationIncomplete()

        AppLog.app.info("Eligo launched")
    }

    func applicationWillBecomeActive(_ notification: Notification) {
        applicationPresentationController.panelFocus.applicationWillBecomeActive()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if flag { applicationPresentationController.panelFocus.userChoseWindow() }
        return true
    }

    func applicationDidResignActive(_ notification: Notification) {
        applicationPresentationController.panelFocus.clearRequestFocus()
    }

    func applicationWillTerminate(_ notification: Notification) {
        applicationPresentationController.panelFocus.stopObserving()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        defaultBrowserController.applicationDidBecomeActive()
        browserRepository.refreshInstallations()
        scheduleAutomaticUpdateCheckIfDue()
    }

    private func scheduleAutomaticUpdateCheckIfDue() {
        guard updateChecker.shouldAutomaticallyCheckNow else { return }
        Task { [updateChecker] in await updateChecker.performCheck(trigger: .automatic) }
    }

    private func installURLHandler() {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )

        AppLog.routing.info("Installed URL event handler")
    }

    private func installURLRouterHandler() {
        urlRouter.setHandler { [weak self] request in
            guard let self else { request.finish(); return }
            applicationPresentationController.panelFocus.beginRequest(request)
            linkRoutingCoordinator.route(request)
        }
    }

    @objc private func handleGetURLEvent(_ event: NSAppleEventDescriptor, withReplyEvent replyEvent: NSAppleEventDescriptor) {
        guard
            let urlString = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
            let url = URL(string: urlString)
        else {
            AppLog.routing.error("Received invalid URL event")
            return
        }

        routeExternalLink(IncomingLink(url: url, source: LinkSourceResolver.source(for: event)))
    }

    private func routeExternalLink(_ link: IncomingLink) {
        let supported = URLRouter.isSupported(link.url)
        if supported { applicationPresentationController.panelFocus.prepareForIncomingLink() }
        urlRouter.route(link)
        guard supported else { return }
        // A background or cold Get URL can reach the browser without activating Eligo.
        if !link.url.isFileURL, link.url.host?.isEmpty == false {
            scheduleAutomaticUpdateCheckIfDue()
        }
        if case let .awaitingUser(context) = urlRouter.phase, context.surface == .ruleEditor {
            menuBarController?.showQueuedLinkFeedback()
        }
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        var acceptedAnyFile = false

        for filename in filenames {
            let url = URL(fileURLWithPath: filename)
            guard URLRouter.isSupported(url) else {
                AppLog.routing.warning("Ignored unsupported file open request: \(filename, privacy: .private)")
                continue
            }

            AppLog.routing.info("Received file open request: \(url.absoluteString, privacy: .private)")
            routeExternalLink(IncomingLink(url: url))
            acceptedAnyFile = true
        }

        // Success acknowledges Router ownership, before any chooser decision.
        replyToOpenOrPrint(sender, acceptedAnyFile ? .success : .failure)
    }

    /// Auto-opens the Welcome Guide exactly once per install, and only while
    /// activation is incomplete. Users who postpone are reminded passively via
    /// the menu bar's Help Set Default Browser item instead of repeated windows.
    private func presentSetupGuideIfActivationIncomplete() {
        defaultBrowserController.refresh()
        guard SetupGuideActivation.shouldAutoShow(
            hasAutoShownSetup: setupGuideStore.hasAutoShownSetup,
            isDefaultBrowser: defaultBrowserController.state.isDefaultBrowser,
            hasUsableBrowsers: !browserRepository.enabledBrowsers.isEmpty
        ) else {
            return
        }

        // Mark before showing so a crash while presenting cannot loop the window.
        setupGuideStore.markSetupAutoShown()
        welcomeWindowController?.show(userInitiated: false)
    }

    /// The complete page's "Add Your First Rule" follow-through: land the
    /// user directly on the Rules tab, mirroring `requestRuleFromChooser`.
    private func showSettingsRevealingRules() {
        settingsWindowController.selectedSection = .rules
        showSettings()
    }

    private func showSettings() {
        settingsWindowController.show()
    }

    private func showAbout() {
        aboutWindowController?.show()
    }
}
