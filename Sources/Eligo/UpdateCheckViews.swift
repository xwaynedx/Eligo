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

struct UpdateCheckControls: View, AppLocalizing {
    @ObservedObject var appLanguageStore: AppLanguageStore
    @ObservedObject var updateChecker: UpdateChecker
    var alignment: HorizontalAlignment = .center
    @Environment(\.openURL) private var openURL
    @State private var resultHost = UpdateResultAnchor.Host()

    var body: some View {
        let result = updateChecker.lastCheckResult
        let checking = result == .checking
        VStack(alignment: alignment, spacing: 8) {
            if let version = appLanguageStore.updateCheckResultMessage(
                for: .updateAvailable, knownUpdate: updateChecker.knownUpdate
            ) {
                Text(version).fontWeight(.medium)
            }

            // The known release survives a failed check and a relaunch.
            // Show its version once, independently of the most recent result.
            if result != .updateAvailable {
                ZStack(alignment: Alignment(horizontal: alignment, vertical: .top)) {
                    // Reserve the localized failure message's wrapped height even on the first check.
                    resultLabel(.failure(.unexpectedHTTPStatus(statusCode: 599)))
                        .hidden()
                        .accessibilityHidden(true)
                    if case let .rateLimited(retryAt) = result, retryAt > .now {
                        TimelineView(.explicit([Date.now, retryAt])) { context in
                            resultLabel(result, now: context.date)
                        }
                    } else {
                        resultLabel(result)
                    }
                }
            }

            HStack(spacing: 10) {
                Button {
                    Task {
                        await updateChecker.checkManually { _ in resultHost.isVisible }
                    }
                } label: {
                    ZStack {
                        Text(t("Checking for Updates…")).hidden().accessibilityHidden(true)
                        Text(t(checking ? "Checking for Updates…" : "Check for Updates"))
                    }
                    .fixedSize()
                }
                .accessibilityLabel(t(checking ? "Checking for Updates…" : "Check for Updates"))
                .disabled(checking)

                if let update = updateChecker.knownUpdate {
                    Button(t("Go to Download Page")) {
                        updateChecker.acknowledgeUpdate(update)
                        openURL(update.releasePageURL)
                    }
                }
            }
        }
        .background {
            UpdateResultAnchor(host: resultHost)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private func resultLabel(_ result: UpdateCheckResult, now: Date = Date()) -> some View {
        if let message = appLanguageStore.updateCheckResultMessage(
            for: result, knownUpdate: updateChecker.knownUpdate, now: now
        ) {
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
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
