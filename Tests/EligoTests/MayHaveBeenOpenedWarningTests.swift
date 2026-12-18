import AppKit
import XCTest
@testable import Eligo

@MainActor
final class MayHaveBeenOpenedWarningTests: XCTestCase {
    func testChooserShowsExactWarningOnlyWhenLinkMayHaveBeenOpened() throws {
        for (language, expected) in [
            (AppLanguage.english, "This link may already have been opened; choosing a browser will request it again."),
            (.simplifiedChinese, "此链接之前可能已经打开，再次选择会再次请求")
        ] {
            let browser = makeBrowser(name: "Safari", bundleIdentifier: "com.apple.Safari")
            let destinations = [OpenDestination(browser: browser, mode: .normal)]
            let flagged = ChooserView(
                link: IncomingLink(url: URL(string: "https://example.com")!, mayHaveBeenOpened: true),
                destinations: destinations, recentBrowserID: nil,
                showsMayHaveBeenOpenedWarning: true, language: language
            )
            let unrecalled = ChooserView(
                link: IncomingLink(url: URL(string: "https://example.com")!, mayHaveBeenOpened: true),
                destinations: destinations, recentBrowserID: nil, language: language
            )
            let unflagged = ChooserView(
                link: IncomingLink(url: URL(string: "https://example.com")!),
                destinations: destinations, recentBrowserID: nil,
                showsMayHaveBeenOpenedWarning: true, language: language
            )

            XCTAssertNotNil(findLabel(expected, in: flagged), "\(language) chooser warning")
            XCTAssertNil(findLabel(expected, in: unrecalled), "\(language) chooser must not warn before recall")
            XCTAssertNil(findLabel(expected, in: unflagged), "\(language) chooser must not warn for an unopened link")
            XCTAssertGreaterThan(flagged.preferredSize.height, unrecalled.preferredSize.height)
            XCTAssertEqual(unrecalled.preferredSize.height, unflagged.preferredSize.height)
        }
    }

    func testWarningHeightFollowsClampedPanelWidth() throws {
        let browser = makeBrowser(name: "Safari", bundleIdentifier: "com.apple.Safari")
        var panel: NSPanel?
        let controller = ChooserWindowController(
            appLanguageStore: makeEnglishAppLanguageStore(),
            displayPanel: { panel = $0 },
            screenGeometry: {
                (visibleFrame: NSRect(x: 0, y: 0, width: 180, height: 600), mouseLocation: NSPoint(x: 90, y: 300))
            }
        )
        controller.present(
            link: IncomingLink(url: URL(string: "https://example.com")!, mayHaveBeenOpened: true),
            destinations: [OpenDestination(browser: browser, mode: .normal)],
            recentBrowserID: nil,
            showsMayHaveBeenOpenedWarning: true
        ) { _ in }
        defer { withExtendedLifetime(controller) { browserChooserView(in: panel?.contentView)?.onCancel?() } }

        let view = try XCTUnwrap(browserChooserView(in: panel?.contentView))
        panel?.contentView?.layoutSubtreeIfNeeded()
        let warning = try XCTUnwrap(findLabel(
            "This link may already have been opened; choosing a browser will request it again.", in: view
        ))
        XCTAssertLessThan(view.frame.width, 268)
        let expectedWarning = NSTextField(wrappingLabelWithString: warning.stringValue)
        expectedWarning.font = warning.font
        expectedWarning.preferredMaxLayoutWidth = warning.frame.width
        XCTAssertEqual(warning.frame.height, ceil(expectedWarning.fittingSize.height), accuracy: 1)
    }

    private func findLabel(_ text: String, in view: NSView) -> NSTextField? {
        if let label = view as? NSTextField, label.stringValue == text { return label }
        return view.subviews.lazy.compactMap { self.findLabel(text, in: $0) }.first
    }
}
