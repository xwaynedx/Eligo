import AppKit
import Combine

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private static let visibleDeferredLinkLimit = 10
    private let router: URLRouter
    private let activator: any ApplicationActivating
    private let presentClearConfirmation: (LinkMenuPanel) -> Void
    private var clearConfirmationWindow: LinkMenuPanel?
    private var queuedLinkNotice: LinkMenuPanel?
    private var pendingItems: [NSMenuItem] = []
    let menu = NSMenu()
    private let statusItem: NSStatusItem
    private let routingPreferencesStore: RoutingPreferencesStore
    private let appLanguageStore: AppLanguageStore
    private let settingsItem: NSMenuItem
    private let alwaysShowChooserItem: NSMenuItem
    private let rescanBrowsersItem: NSMenuItem
    private let helpSetDefaultBrowserItem: NSMenuItem
    private let aboutItem: NSMenuItem
    private let checkForUpdatesItem: NSMenuItem
    private let updateAvailableItem: NSMenuItem
    private let showWelcomeGuideItem: NSMenuItem
    private let quitItem: NSMenuItem
    private let updateChecker: UpdateChecker
    private let urlOpener: (URL) -> Void
    private var isUpdateCheckInFlight = false
    private var currentKnownUpdate: KnownUpdate?
    private var updateAvailableItemInMenu = false
    private var settingsCancellable: AnyCancellable?
    private var languageCancellable: AnyCancellable?
    private var updateCheckerCancellables: Set<AnyCancellable> = []
    private let visibleAnchor: @MainActor (NSStatusItem) -> MenuFeedbackAnchor?
    private var menuIsTracking = false
    private var deferredFeedbackScheduled = false
    private var anchorCheckScheduled = false
    private var awaitingVisibility: AnyCancellable?
    private(set) var confirmationPanel: MenuFeedbackPanel?

    init(
        onOpenSettings: @escaping () -> Void,
        onRescanBrowsers: @escaping () -> Void,
        onHelpSetDefaultBrowser: @escaping () -> Void,
        onOpenAbout: @escaping () -> Void,
        onShowWelcomeGuide: @escaping () -> Void,
        routingPreferencesStore: RoutingPreferencesStore,
        appLanguageStore: AppLanguageStore,
        updateChecker: UpdateChecker,
        router: URLRouter, activator: any ApplicationActivating,
        statusItem: NSStatusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength),
        visibleAnchor: @escaping @MainActor (NSStatusItem) -> MenuFeedbackAnchor? = MenuFeedbackAnchor.visible(for:),
        urlOpener: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
        presentClearConfirmation: @escaping (LinkMenuPanel) -> Void = { $0.makeKeyAndOrderFront(nil) },
        onQuit: @escaping () -> Void
    ) {
        self.router = router
        self.activator = activator
        self.routingPreferencesStore = routingPreferencesStore
        self.appLanguageStore = appLanguageStore
        self.updateChecker = updateChecker
        self.urlOpener = urlOpener
        self.presentClearConfirmation = presentClearConfirmation
        self.statusItem = statusItem
        self.visibleAnchor = visibleAnchor
        settingsItem = MenuActionItem(title: appLanguageStore.text("Settings"), actionHandler: onOpenSettings)
        alwaysShowChooserItem = NSMenuItem(title: appLanguageStore.text("Always Show Chooser"), action: nil, keyEquivalent: "")
        rescanBrowsersItem = MenuActionItem(title: appLanguageStore.text("Rescan Browsers"), actionHandler: onRescanBrowsers)
        helpSetDefaultBrowserItem = MenuActionItem(title: appLanguageStore.text("Help Set Default Browser"), actionHandler: onHelpSetDefaultBrowser)
        aboutItem = MenuActionItem(title: appLanguageStore.text("About Eligo"), actionHandler: onOpenAbout)
        checkForUpdatesItem = NSMenuItem(title: appLanguageStore.text("Check for Updates…"), action: nil, keyEquivalent: "")
        updateAvailableItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        showWelcomeGuideItem = MenuActionItem(title: appLanguageStore.text("Show Welcome Guide"), actionHandler: onShowWelcomeGuide)
        quitItem = MenuActionItem(title: appLanguageStore.text("Quit"), actionHandler: onQuit)

        super.init()
        menu.delegate = self
        menu.addItem(settingsItem)
        alwaysShowChooserItem.target = self
        alwaysShowChooserItem.action = #selector(toggleAlwaysShowChooser)
        menu.addItem(alwaysShowChooserItem)
        menu.addItem(rescanBrowsersItem)
        menu.addItem(helpSetDefaultBrowserItem)
        menu.addItem(aboutItem)
        menu.addItem(checkForUpdatesItem)
        checkForUpdatesItem.target = self
        checkForUpdatesItem.action = #selector(checkForUpdatesManually)
        updateAvailableItem.target = self
        updateAvailableItem.action = #selector(openDownloadPage)
        menu.addItem(showWelcomeGuideItem)
        menu.addItem(.separator())
        menu.addItem(quitItem)
        statusItem.menu = menu
        router.stateChanged = { [weak self, weak menu] in
            if let menu { self?.updatePendingItems(in: menu) }
            self?.scheduleReminder()
        }

        isUpdateCheckInFlight = updateChecker.lastCheckResult == .checking
        currentKnownUpdate = updateChecker.knownUpdate
        refreshUpdateMenuItems()

        updateChecker.$lastCheckResult.sink { [weak self] result in
            // @Published fires before the property updates, so the emitted
            // value is the fresh one; store it before re-rendering.
            self?.isUpdateCheckInFlight = result == .checking
            self?.refreshUpdateMenuItems()
        }.store(in: &updateCheckerCancellables)
        updateChecker.$knownUpdate.sink { [weak self] update in
            self?.currentKnownUpdate = update
            self?.refreshUpdateMenuItems()
        }.store(in: &updateCheckerCancellables)
        updateChecker.$pendingAutomaticReminder.sink { [weak self] _ in
            // Read the committed value after any other feedback from this event.
            DispatchQueue.main.async { self?.refreshReminder() }
        }.store(in: &updateCheckerCancellables)

        settingsCancellable = routingPreferencesStore.$settings.sink { [weak self] settings in
            self?.updateAlwaysShowChooserState(isEnabled: settings.alwaysShowChooser)
        }
        languageCancellable = appLanguageStore.$language.sink { [weak self] language in
            // @Published delivers the new value before the stored property is
            // updated. Use the emitted language instead of reading the store
            // again, otherwise the menu can remain in the previous language.
            self?.updateLocalizedMenuTitles(for: language)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) { updatePendingItems(in: menu) }

    func menuWillOpen(_ menu: NSMenu) {
        menuIsTracking = true
        if confirmationPanel?.reminder != nil { dismissConfirmation() }
    }

    func menuDidClose(_ menu: NSMenu) {
        menuIsTracking = false
        scheduleReminder()
    }

    @objc func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem === checkForUpdatesItem { return !isUpdateCheckInFlight }
        if let deferredID = menuItem.representedObject as? DeferredID {
            return router.activeRequestID == nil && router.deferredLinkStore.contains(deferredID)
        }
        return true
    }

    func isMenuInteraction(in eventWindow: NSWindow?, at location: NSPoint) -> Bool {
        // Confirming a menu action must not defer the active chooser or recovery panel.
        if let clearConfirmationWindow, eventWindow === clearConfirmationWindow { return true }
        guard let button = statusItem.button, let window = button.window else { return false }
        if eventWindow === window { return true }
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        return eventWindow == nil && rect.contains(location)
    }

    private func updatePendingItems(in menu: NSMenu, language pendingLanguage: AppLanguage? = nil) {
        let language = pendingLanguage ?? appLanguageStore.language
        pendingItems.forEach { menu.removeItem($0) }
        pendingItems.removeAll()
        let deferredLinks = router.deferredLinkStore.items
        var waitingCount = router.pendingCount + deferredLinks.count
        if let phase = router.phase, case let .awaitingUser(context) = phase, !context.isInFront() {
            waitingCount += 1
        }
        if waitingCount > 0 {
            let title = waitingCount == 1 ? appLanguageStore.text("1 link waiting", for: language)
                : String(format: appLanguageStore.text("%ld links waiting", for: language), waitingCount)
            let count = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            count.isEnabled = false
            pendingItems.append(count)
        }
        if let id = router.activeRequestID {
            switch router.phase {
            case let .awaitingUser(context) where !context.isInFront():
                pendingItems.append(MenuActionItem(title: appLanguageStore.text("Return to Pending Link", for: language)) { [weak router] in
                    guard router?.activeRequestID == id, case let .awaitingUser(current) = router?.phase,
                          current === context, !context.isInFront() else { return }
                    context.bringToFront()
                })
            case let .settlingActivation(token):
                pendingItems.append(MenuActionItem(title: appLanguageStore.text("Stop Waiting for Browser Activation and Continue", for: language)) { [weak self] in
                    guard let self, router.activeRequestID == id, case .settlingActivation(token) = router.phase else { return }
                    activator.releaseManually(token: token)
                })
            default: break
            }
        }
        if !deferredLinks.isEmpty { appendDeferredItems(deferredLinks, language: language) }
        if !pendingItems.isEmpty { pendingItems.append(.separator()) }
        for (index, item) in pendingItems.enumerated() { menu.insertItem(item, at: index) }
    }

    private func appendDeferredItems(_ links: [DeferredLink], language: AppLanguage) {
        let hostCounts = links.reduce(into: [String: Int]()) { counts, deferred in
            guard !deferred.link.url.isFileURL else { return }
            counts[deferredHost(for: deferred.link.url), default: 0] += 1
        }
        func recallItem(_ deferred: DeferredLink) -> NSMenuItem {
            let url = deferred.link.url
            let includePath = !url.isFileURL && hostCounts[deferredHost(for: url)] != 1
            let item = NSMenuItem(
                title: deferredMenuTitle(for: deferred.link, includePath: includePath, language: language),
                action: #selector(recallDeferredLink(_:)), keyEquivalent: ""
            )
            item.target = self
            item.representedObject = deferred.id
            item.toolTip = url.absoluteString
            item.isEnabled = router.activeRequestID == nil
            return item
        }
        for link in links.prefix(Self.visibleDeferredLinkLimit) {
            pendingItems.append(recallItem(link))
        }
        let earlier = links.dropFirst(Self.visibleDeferredLinkLimit)
        if !earlier.isEmpty {
            let title = earlier.count == 1 ? appLanguageStore.text("1 Earlier Link", for: language)
                : String(format: appLanguageStore.text("%ld Earlier Links", for: language), earlier.count)
            let submenu = NSMenu(title: title)
            for link in earlier { submenu.addItem(recallItem(link)) }
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            pendingItems.append(item)
        }
        let clear = NSMenuItem(
            title: appLanguageStore.text("Clear All Deferred Links…", for: language),
            action: #selector(clearDeferredLinks(_:)), keyEquivalent: ""
        )
        clear.target = self
        pendingItems.append(clear)
        let boundary = NSMenuItem(title: appLanguageStore.text("Deferred links are cleared when Eligo quits.", for: language), action: nil, keyEquivalent: "")
        boundary.isEnabled = false
        pendingItems.append(boundary)
    }

    private func deferredMenuTitle(for link: IncomingLink, includePath: Bool, language: AppLanguage) -> String {
        if link.url.isFileURL {
            let filename = link.url.lastPathComponent.isEmpty ? appLanguageStore.text("Local file", for: language) : link.url.lastPathComponent
            return "\(filename) — \(appLanguageStore.text("Local file", for: language))"
        }
        var identity = deferredHost(for: link.url)
        if includePath {
            identity += truncatedURLDetail(for: link.url)
        }
        return "\(identity) — \(deferredSourceText(for: link, language: language))"
    }

    private func deferredHost(for url: URL) -> String {
        url.host ?? url.absoluteString
    }

    private func deferredSourceText(for link: IncomingLink, language: AppLanguage) -> String {
        if link.url.isFileURL { return appLanguageStore.text("Local file", for: language) }
        if case let .app(sender) = link.source { return sender.name }
        return appLanguageStore.text("Unknown source", for: language)
    }

    private func truncatedURLDetail(for url: URL) -> String {
        var detail = url.path == "/" ? "" : url.path
        if let query = url.query, !query.isEmpty { detail += "?" + query }
        if let fragment = url.fragment, !fragment.isEmpty { detail += "#" + fragment }
        guard detail.count > 40 else { return detail }
        return String(detail.prefix(18)) + "…" + String(detail.suffix(18))
    }

    @objc private func recallDeferredLink(_ sender: NSMenuItem) {
        guard let deferredID = sender.representedObject as? DeferredID else { return }
        if router.recallDeferredLink(id: deferredID) {
            clearConfirmationWindow?.cancelClear()
        }
    }

    @objc private func clearDeferredLinks(_ sender: NSMenuItem) {
        guard sender.menu === menu else { return }
        // Each explicit request gets a fresh snapshot. Later arrivals stay outside it.
        clearConfirmationWindow?.cancelClear()
        let ids = Set(router.deferredLinkStore.items.map(\.id))
        let panel = LinkMenuPanel(language: appLanguageStore, purpose: .clearDeferredLinks(count: ids.count) { [weak self] confirmed in
            guard let self else { return }
            clearConfirmationWindow = nil
            if confirmed { router.clearDeferredLinks(ids) }
            scheduleReminder()
        })
        clearConfirmationWindow = panel
        presentClearConfirmation(panel)
    }

    @objc private func toggleAlwaysShowChooser() {
        let settings = routingPreferencesStore.settings
        do {
            let isEnabled = !settings.alwaysShowChooser
            try routingPreferencesStore.replace(with: settings.replacing(alwaysShowChooser: isEnabled))
            showToggleConfirmation(isEnabled: isEnabled)
        } catch {
            AppLog.routing.error("Failed to update Always Show Chooser")
        }
    }

    @objc private func checkForUpdatesManually() {
        Task {
            await updateChecker.checkManually { [self] result in
                guard let text = appLanguageStore.updateCheckResultMessage(
                    for: result, knownUpdate: updateChecker.knownUpdate, forMenuFeedback: true
                ) else { return false }
                return showTransientConfirmation(text)
            }
        }
    }

    @objc private func openDownloadPage() {
        guard let update = updateChecker.knownUpdate else { return }
        updateChecker.acknowledgeUpdate(update)
        urlOpener(update.releasePageURL)
    }

    private func refreshUpdateMenuItems(for language: AppLanguage? = nil) {
        let language = language ?? appLanguageStore.language
        checkForUpdatesItem.isEnabled = !isUpdateCheckInFlight
        checkForUpdatesItem.title = appLanguageStore.text(
            isUpdateCheckInFlight ? "Checking for Updates…" : "Check for Updates…",
            for: language
        )
        if let update = currentKnownUpdate {
            updateAvailableItem.title = String(
                format: appLanguageStore.text("Update Available: %@…", for: language),
                update.displayVersion
            )
            if !updateAvailableItemInMenu {
                menu.insertItem(updateAvailableItem, at: menu.index(of: checkForUpdatesItem))
                updateAvailableItemInMenu = true
            }
        } else if updateAvailableItemInMenu {
            menu.removeItem(updateAvailableItem)
            updateAvailableItemInMenu = false
        }
    }

    private func updateAlwaysShowChooserState(isEnabled: Bool, language: AppLanguage? = nil) {
        alwaysShowChooserItem.state = isEnabled ? .on : .off
        statusItem.button?.image = EligoIcon.menuBarIcon(alwaysShowChooser: isEnabled)
        let language = language ?? appLanguageStore.language
        statusItem.button?.toolTip = isEnabled
            ? appLanguageStore.text("Always Show Chooser is On", for: language)
            : "Eligo"
    }

    private func showToggleConfirmation(isEnabled: Bool) {
        showTransientConfirmation(appLanguageStore.text(isEnabled ? "Always Show Chooser is On" : "Always Show Chooser is Off"))
    }

    func showDeferredLinkFeedback() {
        // Adding the deferred link has already scheduled a menu refresh.
        // Reserve this turn for the user's feedback before the route finishes.
        deferredFeedbackScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            deferredFeedbackScheduled = false
            let text = appLanguageStore.text("Link still pending — return to it from the Eligo menu")
            showTransientConfirmation(text)
            guard let button = statusItem.button else { return }
            NSAccessibility.post(element: button, notification: .announcementRequested,
                                 userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }

    func showQueuedLinkFeedback() {
        queuedLinkNotice?.orderOut(nil)
        let notice = LinkMenuPanel(language: appLanguageStore, purpose: .queued)
        queuedLinkNotice = notice
        notice.orderFrontRegardless()
        NSAccessibility.post(element: notice, notification: .announcementRequested,
                             userInfo: [.announcement: notice.title + ". " + notice.detail.stringValue,
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self, weak notice] in
            guard let self, let notice, queuedLinkNotice === notice else { return }
            notice.orderOut(nil)
            queuedLinkNotice = nil
            scheduleReminder()
        }
    }

    @discardableResult
    private func showTransientConfirmation(_ text: String) -> Bool {
        guard let anchor = MenuFeedbackAnchor.actionFeedback(for: statusItem) else { return false }
        dismissConfirmation()
        let panel = MenuFeedbackPanel(text: text, anchor: anchor)
        confirmationPanel = panel
        panel.orderFrontRegardless()
        dismissAfter(1.4, panel: panel)
        checkAnchorAfter(0.25)
        return panel.isVisible
    }

    private func dismissConfirmation() {
        awaitingVisibility = nil
        confirmationPanel?.orderOut(nil)
        confirmationPanel = nil
    }

    private func dismissAfter(_ duration: TimeInterval, panel: MenuFeedbackPanel) {
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self, weak panel] in
            guard let self, let panel, self.confirmationPanel === panel else { return }
            dismissConfirmation()
            refreshReminder()
        }
    }

    private func scheduleReminder() {
        guard updateChecker.pendingAutomaticReminder != nil || confirmationPanel?.reminder != nil else { return }
        DispatchQueue.main.async { [weak self] in self?.refreshReminder() }
    }

    private func refreshReminder() {
        // The status item can move after the action changes its image.
        // Reposition the current feedback without restarting its timer.
        if let panel = confirmationPanel, panel.reminder == nil {
            if let anchor = MenuFeedbackAnchor.actionFeedback(for: statusItem) {
                panel.position(at: anchor)
            }
            checkAnchorAfter(0.25)
            return
        }
        let pending = updateChecker.pendingAutomaticReminder
        let showing = confirmationPanel?.reminder
        guard pending != nil || showing != nil else { return }
        guard updateChecker.automaticChecksEnabled, !menuIsTracking, !deferredFeedbackScheduled,
              router.activeRequestID == nil, router.pendingCount == 0,
              clearConfirmationWindow == nil, queuedLinkNotice == nil else {
            if showing != nil { dismissConfirmation() }
            return
        }
        if let showing, showing != updateChecker.knownUpdate || (awaitingVisibility != nil && pending != showing) {
            dismissConfirmation()
        }
        // AppKit can hide or move a status item without changing the screen
        // configuration. Track only a pending or displayed reminder.
        guard let anchor = visibleAnchor(statusItem), let button = statusItem.button else {
            dismissConfirmation()
            if pending != nil { checkAnchorAfter(1) }
            return
        }
        if let panel = confirmationPanel {
            panel.position(at: anchor)
        } else if let pending, pending == updateChecker.knownUpdate,
                  let text = appLanguageStore.updateCheckResultMessage(for: .updateAvailable, knownUpdate: pending) {
            let panel = MenuFeedbackPanel(text: text, anchor: anchor, reminder: pending)
            confirmationPanel = panel
            // Start reading time as soon as the window becomes visible, even
            // if it was initially covered or AppKit ordered it asynchronously.
            awaitingVisibility = NotificationCenter.default.publisher(
                for: NSWindow.didChangeOcclusionStateNotification, object: panel
            ).sink { [weak self] _ in self?.scheduleReminder() }
            panel.orderFrontRegardless()
        }
        guard let panel = confirmationPanel else { return }
        if awaitingVisibility != nil, let pending, panel.reminder == pending, panel.isVisibleForInput {
            awaitingVisibility = nil
            updateChecker.acknowledgeUpdate(pending)
            NSAccessibility.post(element: button, notification: .announcementRequested,
                                 userInfo: [.announcement: "Eligo. " + panel.title,
                                            .priority: NSAccessibilityPriorityLevel.medium.rawValue])
            dismissAfter(3.5, panel: panel)
        }
        checkAnchorAfter(0.25)
    }

    private func checkAnchorAfter(_ seconds: TimeInterval) {
        guard !anchorCheckScheduled else { return }
        anchorCheckScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            self?.anchorCheckScheduled = false
            self?.refreshReminder()
        }
    }

    private func updateLocalizedMenuTitles(for language: AppLanguage) {
        settingsItem.title = appLanguageStore.text("Settings", for: language)
        alwaysShowChooserItem.title = appLanguageStore.text("Always Show Chooser", for: language)
        rescanBrowsersItem.title = appLanguageStore.text("Rescan Browsers", for: language)
        helpSetDefaultBrowserItem.title = appLanguageStore.text("Help Set Default Browser", for: language)
        aboutItem.title = appLanguageStore.text("About Eligo", for: language)
        showWelcomeGuideItem.title = appLanguageStore.text("Show Welcome Guide", for: language)
        quitItem.title = appLanguageStore.text("Quit", for: language)
        updateAlwaysShowChooserState(
            isEnabled: routingPreferencesStore.settings.alwaysShowChooser,
            language: language
        )
        refreshUpdateMenuItems(for: language)
        updatePendingItems(in: menu, language: language)
    }
}

private final class MenuActionItem: NSMenuItem {
    private let actionHandler: () -> Void

    init(title: String, actionHandler: @escaping () -> Void) {
        self.actionHandler = actionHandler
        super.init(title: title, action: #selector(runAction), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func runAction() {
        actionHandler()
    }
}
