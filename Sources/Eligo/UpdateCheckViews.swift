import AppKit
import SwiftUI

struct AutomaticUpdateCheckToggle: View, AppLocalizing {
    @ObservedObject var appLanguageStore: AppLanguageStore
    @Binding var isOn: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(t("Automatically Check for Updates"), isOn: $isOn)
            Text(t("Eligo checks GitHub directly for updates at most once a day when you enable this setting, when Eligo becomes active, or when it receives a web link. Requests include no links, device details, or usage data. Eligo never downloads or installs updates."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct UpdateCheckButton: View, AppLocalizing {
    @ObservedObject var appLanguageStore: AppLanguageStore
    @ObservedObject var updateChecker: UpdateChecker
    @State private var resultHost = UpdateResultAnchor.Host()

    var body: some View {
        let checking = updateChecker.lastCheckResult == .checking
        let title = t(checking ? "Checking for Updates…" : "Check for Updates")
        Button {
            Task {
                await updateChecker.checkManually { _ in resultHost.isVisible }
            }
        } label: {
            ZStack {
                Text(t("Checking for Updates…")).hidden().accessibilityHidden(true)
                Text(title)
            }
            .fixedSize()
        }
        .accessibilityLabel(title)
        .disabled(checking)
        .background {
            UpdateResultAnchor(host: resultHost)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

struct UpdateCheckStatus: View {
    @ObservedObject var appLanguageStore: AppLanguageStore
    @ObservedObject var updateChecker: UpdateChecker
    var compact = false
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var versionFocused: Bool
    @State private var expiredRetry: Date?

    var body: some View {
        let display = updateChecker.windowResult
        let update = updateChecker.knownUpdate
        if let message = appLanguageStore.updateCheckResultMessage(for: display, knownUpdate: update) {
            HStack(spacing: 7) {
                if compact {
                    Text("·").foregroundStyle(.secondary).accessibilityHidden(true)
                }
                if display == .updateAvailable, let update {
                    Button(message + " ↗") {
                        updateChecker.acknowledgeUpdate(update)
                        openURL(update.releasePageURL)
                    }
                    .buttonStyle(.link)
                    .accessibilityLabel(message)
                    .focused($versionFocused)
                    .keyboardShortcut(versionFocused ? .defaultAction : nil)
                } else if case let .failure(reason) = display {
                    Text(compact ? appLanguageStore.shortUpdateFailure(reason) : message)
                        .foregroundStyle(colorScheme == .dark
                            ? Color(red: 1, green: 0.54, blue: 0.51)
                            : Color(red: 0.69, green: 0.17, blue: 0.17))
                } else if case let .rateLimited(retryAt) = display {
                    Text(expiredRetry == retryAt ? appLanguageStore.text("Too many requests. Try again now.") : message)
                        .foregroundStyle(.secondary)
                        .task(id: retryAt) {
                            let delay = retryAt.timeIntervalSinceNow
                            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                            if !Task.isCancelled { expiredRetry = retryAt }
                        }
                } else {
                    Text(message).foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            .lineLimit(1)
        }
    }
}

// A retained window can keep its SwiftUI hierarchy mounted after it closes.
// Check the initiating controls' own window when the request finishes.
private struct UpdateResultAnchor: NSViewRepresentable {
    @MainActor final class Host {
        weak var view: NSView?

        var isVisible: Bool {
            guard let view, !view.isHiddenOrHasHiddenAncestor, let window = view.window else { return false }
            return !window.isMiniaturized && LinkPanel.isOnScreen(window)
        }
    }

    let host: Host

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        host.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

extension AppLanguageStore {
    func updateCheckResultMessage(
        for result: UpdateCheckResult, knownUpdate: KnownUpdate?, now: Date = Date(),
        forMenuFeedback: Bool = false
    ) -> String? {
        switch result {
        case .idle, .checking:
            return nil
        case .upToDate:
            return text("Eligo is up to date")
        case .updateAvailable:
            guard let update = knownUpdate else { return nil }
            return format("Update available: %@", update.displayVersion)
        case .releaseUnavailable:
            return text("No release information available")
        case let .rateLimited(retryAt):
            // A past or exactly-due retry time means the local wait is over
            // (the server may send a stale time). It does not promise the
            // next request will succeed.
            guard retryAt > now else {
                return text("Too many requests. Try again now.")
            }
            let message = text("Too many requests. Try again later.")
            return forMenuFeedback ? message.replacingOccurrences(of: ". ", with: ".\n") : message
        case let .failure(failure):
            var reason = updateCheckFailureMessage(failure)
            if forMenuFeedback, language == .simplifiedChinese, case .unexpectedHTTPStatus = failure {
                reason = "\n" + reason
            }
            return format("Could not check for updates: %@", reason)
        }
    }

    func shortUpdateFailure(_ failure: UpdateCheckFailure) -> String {
        switch failure {
        case .unexpectedHTTPStatus(let code), .serverError(let code):
            return format("Check failed (HTTP %ld)", code)
        case .networkUnavailable:
            return text("Check failed (network unavailable)")
        case .timeout:
            return text("Update check timed out")
        case .cancelled:
            return text("Update check cancelled")
        case .invalidResponse:
            return text("Check failed (invalid response)")
        case .invalidCurrentVersion:
            return text("Check failed (invalid app version)")
        }
    }

    private func updateCheckFailureMessage(_ failure: UpdateCheckFailure) -> String {
        switch failure {
        case .networkUnavailable:
            return text("network unavailable")
        case .timeout:
            return text("request timed out")
        case .cancelled:
            return text("cancelled")
        case .invalidResponse:
            return text("invalid response")
        case let .serverError(statusCode):
            return format("server error (%ld)", statusCode)
        case let .unexpectedHTTPStatus(statusCode):
            return format("unexpected HTTP status (%ld)", statusCode)
        case .invalidCurrentVersion:
            return text("invalid current version")
        }
    }
}
