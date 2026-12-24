import AppKit
import SwiftUI

extension RoutingScopeCoverage {
    var badge: (title: String, explanation: String)? {
        switch self {
        case .full: nil
        case .partial:
            ("Partially active", "Only some matching hosts are within Routing Scope. More specific rules and Always Show Chooser still apply.")
        case .none:
            ("Inactive", "Matching hosts are outside Routing Scope. This rule is kept for future scope changes.")
        }
    }
}

enum RulesSettingsAction: Equatable, Sendable {
    case addRule
    case addRulesInBulk
    case requestDeleteSelectedRules
    case requestClearAllRules
    case setRuleSelection(ruleID: DomainRule.ID, isSelected: Bool)
    case addRuleMatcherToRoutingScope(ruleID: DomainRule.ID)
    case editRule(ruleID: DomainRule.ID)
    case setRuleDestination(ruleID: DomainRule.ID, destinationID: OpenDestinationID)
    case requestDeleteRule(ruleID: DomainRule.ID)
}

struct RulesSettingsView: View, AppLocalizing {
    let rules: [DomainRule]
    let scope: RoutingScope
    let destinationContext: RuleDestinationContext
    let selectedRuleIDs: Set<DomainRule.ID>
    let message: String?
    let onAction: (RulesSettingsAction) -> Void
    let onEditRoutingScope: () -> Void
    var appLanguageStore: AppLanguageStore { destinationContext.appLanguageStore }
    @EnvironmentObject private var sectionSelection: SettingsSectionSelection
    @Environment(\.controlActiveState) private var controlActiveState
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool
    @State private var browserFilter: Browser.ID?

    static func filteredRules(
        _ rules: [DomainRule], query: String, browserID: Browser.ID?,
        context: RuleDestinationContext
    ) -> [DomainRule] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return rules.filter { rule in
            (browserID == nil || rule.destinationID.browserID == browserID)
                && (query.isEmpty || rule.matcher.normalizedHost.localizedStandardContains(query)
                    || context.displayName(rule.destinationID)
                        .localizedStandardContains(query))
        }
    }

    private var visibleRules: [DomainRule] {
        Self.filteredRules(rules, query: searchText, browserID: browserFilter,
                           context: destinationContext)
    }

    private var filterBrowserIDs: [Browser.ID] {
        Set(rules.map { $0.destinationID.browserID } + destinationContext.destinations.map { $0.browser.id })
            .sorted { destinationContext.browserName($0).localizedStandardCompare(destinationContext.browserName($1)) == .orderedAscending }
    }

    private var isOnlyTheseScope: Bool {
        if case .onlyThese = scope {
            return true
        }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(t("Rules"))
                    .font(.headline)
                Text(t("Matching links within Routing Scope follow the most specific rule. Always Show Chooser pauses direct opening."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(t("Search domains or browsers"), text: $searchText)
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                        .onChange(of: sectionSelection.focusRuleSearch && controlActiveState == .key, initial: true) { _, requested in
                            guard requested else { return }
                            searchFocused = true
                            sectionSelection.focusRuleSearch = false
                        }
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(t("Clear search"))
                    }
                }
                .padding(7)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                Picker(t("Target browser"), selection: $browserFilter) {
                    Text(t("All browsers")).tag(Optional<Browser.ID>.none)
                    ForEach(filterBrowserIDs, id: \.self) { id in
                        Text(destinationContext.browserName(id)).tag(Optional(id))
                    }
                }
                .labelsHidden()
                .frame(width: 180)
            }

            HStack(spacing: 8) {
                Text(appLanguageStore.format("%@ of %@ rules · %@ selected",
                    String(visibleRules.count), String(rules.count), String(selectedRuleIDs.count)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(t("Add Rule…")) { onAction(.addRule) }
                Button(t("Add Rules in Bulk…")) { onAction(.addRulesInBulk) }
                Button(t("Delete Selected Rules"), role: .destructive) {
                    onAction(.requestDeleteSelectedRules)
                }
                    .disabled(selectedRuleIDs.isEmpty)
                if !rules.isEmpty {
                    Button(t("Clear All Rules"), role: .destructive) {
                        onAction(.requestClearAllRules)
                    }
                }
            }

            if let message {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            if rules.isEmpty {
                ContentUnavailableView(
                    t("No Domain Rules"),
                    systemImage: "slider.horizontal.3",
                    description: Text(t("Add a rule to always open a website in a browser."))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleRules.isEmpty {
                ContentUnavailableView(t("No matching rules"), systemImage: "magnifyingglass",
                    description: Text(t("Try another search or browser filter.")))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(visibleRules) { rule in
                        let coverage = scope.coverage(of: rule.matcher)
                        RuleRowView(
                            rule: rule,
                            destinations: destinationContext.destinations,
                            unavailableDestinationTitle: destinationContext.unavailableDestinationTitle(rule.destinationID),
                            coverage: coverage,
                            canAddToScope: isOnlyTheseScope && coverage != .full,
                            isSelected: selectedRuleIDs.contains(rule.id),
                            onSelectionChange: {
                                onAction(.setRuleSelection(ruleID: rule.id, isSelected: $0))
                            },
                            onAddToScope: {
                                onAction(.addRuleMatcherToRoutingScope(ruleID: rule.id))
                            },
                            onEditScope: onEditRoutingScope,
                            onEdit: { onAction(.editRule(ruleID: rule.id)) },
                            onDestinationChange: { onAction(.setRuleDestination(ruleID: rule.id, destinationID: $0)) },
                            onDelete: { onAction(.requestDeleteRule(ruleID: rule.id)) },
                            appLanguageStore: appLanguageStore
                        )
                    }
                }
                .listStyle(.inset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: filterBrowserIDs) { _, ids in
            if let browserFilter, !ids.contains(browserFilter) { self.browserFilter = nil }
        }
    }

}

private struct RuleRowView: View {
    let rule: DomainRule
    let destinations: [OpenDestination]
    let unavailableDestinationTitle: String
    let coverage: RoutingScopeCoverage
    let canAddToScope: Bool
    let isSelected: Bool
    let onSelectionChange: (Bool) -> Void
    let onAddToScope: () -> Void
    let onEditScope: () -> Void
    let onEdit: () -> Void
    let onDestinationChange: (OpenDestinationID) -> Void
    let onDelete: () -> Void
    @ObservedObject var appLanguageStore: AppLanguageStore

    var body: some View {
        HStack(spacing: 10) {
            Toggle(
                "",
                isOn: Binding(
                    get: { isSelected },
                    set: { onSelectionChange($0) }
                )
            )
            .labelsHidden()
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .accessibilityLabel(
                appLanguageStore.format("Select rule %@", rule.matcher.normalizedHost)
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(rule.matcher.normalizedHost)
                        .fontWeight(.medium)
                    if rule.matcher.includesSubdomains {
                        Text(appLanguageStore.text("and subdomains"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let badge = coverage.badge {
                        Text(appLanguageStore.text(badge.title))
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                            .help(appLanguageStore.text(badge.explanation))
                    }
                }
                if canAddToScope {
                    Button(appLanguageStore.text("Add Domain to Routing Scope"), action: onAddToScope)
                        .controlSize(.small)
                } else if coverage != .full {
                    Button(appLanguageStore.text("Edit Routing Scope…"), action: onEditScope)
                        .controlSize(.small)
                }
            }

            Spacer()

            RuleDestinationPopUp(
                selection: rule.destinationID,
                destinations: destinations,
                unavailableTitle: unavailableDestinationTitle,
                accessibilityLabel: appLanguageStore.text("Open Destination") + ", "
                    + appLanguageStore.format("Destination for %@", rule.matcher.normalizedHost),
                appLanguageStore: appLanguageStore,
                onSelect: onDestinationChange
            )
            .frame(width: 180)
            Button(appLanguageStore.text("Edit"), action: onEdit)
                .controlSize(.small)
            Button(appLanguageStore.text("Delete"), role: .destructive, action: onDelete)
                .controlSize(.small)
        }
        .padding(.vertical, 3)
    }
}

/// The Open Destination pop-up of one rule row. Its whole menu is built when it opens or
/// has keyboard focus; otherwise it holds only the saved destination. A SwiftUI Picker
/// resolves every option of every row as the row appears, which dominated the cost of
/// scrolling hundreds of rules.
private struct RuleDestinationPopUp: NSViewRepresentable {
    let selection: OpenDestinationID
    let destinations: [OpenDestination]
    let unavailableTitle: String
    let accessibilityLabel: String
    let appLanguageStore: AppLanguageStore
    let onSelect: (OpenDestinationID) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = RuleDestinationButton(frame: .zero, pullsDown: false)
        (button.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingTail
        button.menu?.delegate = context.coordinator
        button.coordinator = context.coordinator
        context.coordinator.button = button
        // Not menuNeedsUpdate: AppKit also sends that while sizing the button.
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.fillMenu),
            name: NSPopUpButton.willPopUpNotification, object: button
        )
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.parent = self
        context.coordinator.showSelection()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? {
        let size = context.coordinator.fullMenuSize()
        return CGSize(width: min(size.width, proposal.width ?? size.width), height: size.height)
    }

    @MainActor
    final class Coordinator: NSObject, NSMenuDelegate {
        var parent: RuleDestinationPopUp
        weak var button: NSPopUpButton?
        private var isMenuOpen = false
        private static var fullMenuSizes: [[String]: CGSize] = [:]

        init(_ parent: RuleDestinationPopUp) { self.parent = parent }

        private var savedDestination: OpenDestination? {
            parent.destinations.first { $0.id == parent.selection }
        }

        /// While closed and without keyboard focus, the menu holds only the saved destination.
        func showSelection() {
            // An update must not replace the items under an open menu.
            guard let button, !isMenuOpen else { return }
            if button.window?.firstResponder === button {
                // With keyboard focus the menu stays whole: a typed name selects from it unopened.
                fillMenu()
            } else {
                let item = menuItem(for: savedDestination)
                button.removeAllItems()
                button.menu?.addItem(item)
                button.select(item)
            }
            button.cell?.setAccessibilityLabel(parent.accessibilityLabel)
            button.cell?.setAccessibilityValue(button.selectedItem?.accessibilityTitle())
        }

        @objc func fillMenu() {
            guard let button else { return }
            button.removeAllItems()
            fullMenu().forEach { button.menu?.addItem($0) }
            button.select(button.itemArray.first { $0.representedObject as? OpenDestinationID == parent.selection })
        }

        /// The button keeps the width its whole menu needs, as the Picker it replaced did.
        /// Rows with the same menu share one measurement.
        func fullMenuSize() -> CGSize {
            let key = [savedDestination == nil ? parent.unavailableTitle : ""]
                + parent.destinations.map { "\($0.mode.rawValue) \($0.browser.name)" }
            if let size = Self.fullMenuSizes[key] { return size }
            // shortcut: AppKit's measurement outside a window, up to 1.5 pt wider than the SwiftUI
            // Picker was on Retina displays; measuring in a window only narrows that to 0.5 pt,
            // so reproduce SwiftUI's sizing if the difference ever matters.
            let measure = NSPopUpButton(frame: .zero, pullsDown: false)
            fullMenu().forEach { measure.menu?.addItem($0) }
            Self.fullMenuSizes[key] = measure.intrinsicContentSize
            return measure.intrinsicContentSize
        }

        func menuWillOpen(_ menu: NSMenu) { isMenuOpen = true }

        func menuDidClose(_ menu: NSMenu) {
            isMenuOpen = false
            // AppKit sends the chosen item's action after this call, so restore the closed state on the next turn.
            DispatchQueue.main.async { [weak self] in self?.showSelection() }
        }

        /// Same order as OpenDestinationPickerOptions.
        private func fullMenu() -> [NSMenuItem] {
            var items = savedDestination == nil ? [menuItem(for: nil)] : []
            items += parent.destinations.filter { $0.mode == .normal }.map(menuItem(for:))
            let privateItems = parent.destinations.filter { $0.mode == .privateBrowsing }.map(menuItem(for:))
            if !privateItems.isEmpty { items += [.separator()] + privateItems }
            return items
        }

        /// `nil` stands for a saved destination that is no longer available.
        private func menuItem(for destination: OpenDestination?) -> NSMenuItem {
            let item = NSMenuItem(title: parent.unavailableTitle, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = destination?.id ?? parent.selection
            guard let destination else { return item }
            item.title = destination.browser.name
            if destination.mode == .privateBrowsing {
                let name = destination.displayName(using: parent.appLanguageStore)
                item.image = NSImage(systemSymbolName: "eyeglasses", accessibilityDescription: nil)
                item.toolTip = name
                item.setAccessibilityTitle(name)
                item.setAccessibilityHelp(name)
            }
            return item
        }

        @objc private func choose(_ item: NSMenuItem) {
            // A choice typed on the focused button has no menuDidClose to put the saved one back.
            defer { DispatchQueue.main.async { [weak self] in self?.showSelection() } }
            // shortcut: an open menu keeps listing a destination withdrawn meanwhile (the Picker
            // dropped it at once) and choosing it does nothing; rebuild the open menu if that matters.
            guard let id = item.representedObject as? OpenDestinationID, id != parent.selection,
                  parent.destinations.contains(where: { $0.id == id }) else { return }
            parent.onSelect(id)
        }
    }
}

/// A name typed on the focused pop-up selects a destination without opening the menu, a
/// moment after the key press, so the menu is whole for as long as the button has focus.
private final class RuleDestinationButton: NSPopUpButton {
    weak var coordinator: RuleDestinationPopUp.Coordinator?

    override class var cellClass: AnyClass? {
        get { RuleDestinationCell.self }
        set {}
    }

    override func becomeFirstResponder() -> Bool {
        refreshMenuAfterFocusChange()
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        refreshMenuAfterFocusChange()
        return super.resignFirstResponder()
    }

    /// The window names its new first responder only after these calls return.
    private func refreshMenuAfterFocusChange() {
        DispatchQueue.main.async { [weak coordinator] in coordinator?.showSelection() }
    }
}

/// Offers Press alone, as the Picker did. AppKit's Show Menu opens the menu without
/// announcing it, which would show the single closed item.
private final class RuleDestinationCell: NSPopUpButtonCell {
    override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        selector != #selector(accessibilityPerformShowMenu) && super.isAccessibilitySelectorAllowed(selector)
    }

    override func accessibilityActionNames() -> [NSAccessibility.Action] { [.press] }
}
