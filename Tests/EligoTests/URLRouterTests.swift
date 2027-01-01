import Foundation
import XCTest
@testable import Eligo

@MainActor
final class URLRouterTests: XCTestCase {
    func testLateCompletionCannotConsumeTheNextQueuedLink() {
        let router = URLRouter()
        var received: [URL] = []
        var completions: [@MainActor @Sendable () -> Void] = []
        router.setHandler { request in
            received.append(request.link.url)
            completions.append(request.finish)
        }
        let urls = (1...3).map { URL(string: "https://example.com/\($0)")! }
        urls.forEach { router.route(IncomingLink(url: $0)) }

        completions[0]()
        completions[0]() // A late callback still belongs to link 1.
        XCTAssertEqual(received, Array(urls.prefix(2)))
        completions[1]()
        XCTAssertEqual(received, urls)
    }

    func testQueuedURLsWaitUntilCurrentURLCompletes() {
        let router = URLRouter()
        let firstURL = URL(string: "https://example.com/first")!
        let secondURL = URL(string: "https://example.com/second")!
        var handledURLs: [URL] = []
        var completions: [@MainActor @Sendable () -> Void] = []

        router.setHandler { request in
            handledURLs.append(request.link.url)
            completions.append(request.finish)
        }

        router.route(IncomingLink(url: firstURL))
        router.route(IncomingLink(url: secondURL))

        XCTAssertEqual(handledURLs, [firstURL])
        XCTAssertEqual(completions.count, 1)

        completions[0]()

        XCTAssertEqual(handledURLs, [firstURL, secondURL])
        XCTAssertEqual(completions.count, 2)
    }

    func testSourceFlowsThroughTheQueueAlongsideItsURL() {
        let router = URLRouter()
        let firstURL = URL(string: "https://example.com/first")!
        let secondURL = URL(fileURLWithPath: "/tmp/page.html")
        let source = LinkSource.app(AppSender(
            name: "Slack",
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            appURL: URL(fileURLWithPath: "/Applications/Slack.app", isDirectory: true)
        ))
        var received: [IncomingLink] = []
        var completions: [@MainActor @Sendable () -> Void] = []

        router.setHandler { request in
            received.append(request.link)
            completions.append(request.finish)
        }

        router.route(IncomingLink(url: firstURL, source: source))
        router.route(IncomingLink(url: secondURL))

        XCTAssertEqual(received.map(\.url), [firstURL])
        XCTAssertEqual(received.first?.source, source)

        completions[0]()

        XCTAssertEqual(received.map(\.url), [firstURL, secondURL])
        XCTAssertEqual(received.count, 2)
        XCTAssertNil(received[1].source)
    }

    func testOnlyWebURLsAndHTMLFilesAreSupported() {
        XCTAssertTrue(URLRouter.isSupported(URL(string: "https://example.com")!))
        XCTAssertTrue(URLRouter.isSupported(URL(string: "http://example.com")!))
        XCTAssertTrue(URLRouter.isSupported(URL(fileURLWithPath: "/tmp/page.html")))
        XCTAssertTrue(URLRouter.isSupported(NSURL(string: "file:relative.html")! as URL))
        XCTAssertFalse(URLRouter.isSupported(NSURL(string: "file:notes.txt?name=a.html#b.htm")! as URL))
        XCTAssertFalse(URLRouter.isSupported(NSURL(string: "file:page.html%2F")! as URL))
        XCTAssertFalse(URLRouter.isSupported(URL(string: "mailto:test@example.com")!))
        XCTAssertFalse(URLRouter.isSupported(URL(fileURLWithPath: "/tmp/notes.txt")))
    }

    func testLinksReceivedBeforeHandlerAreRetainedAndResumeWithoutAnotherRequest() throws {
        let router = URLRouter()
        let links = [
            IncomingLink(url: URL(string: "https://example.com/first")!, source: .unknown),
            IncomingLink(url: URL(fileURLWithPath: "/tmp/second.html"))
        ]
        var received: [IncomingLink] = []
        var completions: [@MainActor @Sendable () -> Void] = []

        links.forEach { router.route($0) }
        XCTAssertTrue(received.isEmpty)
        XCTAssertTrue(completions.isEmpty)
        router.setHandler { request in
            received.append(request.link)
            completions.append(request.finish)
        }

        XCTAssertEqual(received, [links[0]])
        try XCTUnwrap(completions.first)()
        XCTAssertEqual(received, links)
        XCTAssertEqual(completions.count, 2)
        try XCTUnwrap(completions.last)()
        XCTAssertEqual(received, links)
    }

    func testPausingAndReplacingHandlerPreservesInFlightAndQueuedOrder() throws {
        let router = URLRouter()
        let urls = (1...4).map { URL(string: "https://example.com/\($0)")! }
        var received: [URL] = []
        var completions: [@MainActor @Sendable () -> Void] = []
        let handler: URLRouter.URLHandler = { request in
            received.append(request.link.url)
            completions.append(request.finish)
        }
        router.route(IncomingLink(url: urls[0]))
        router.route(IncomingLink(url: urls[1]))
        router.setHandler(handler)
        router.route(IncomingLink(url: urls[2]))
        router.setHandler(handler)
        XCTAssertEqual(received, [urls[0]])

        router.setHandler(nil)
        try XCTUnwrap(completions.first)()
        router.route(IncomingLink(url: urls[3]))
        XCTAssertEqual(received, [urls[0]])
        var replacementReceived: [URL] = []
        router.setHandler { request in
            replacementReceived.append(request.link.url)
            handler(request)
        }
        XCTAssertEqual(received, Array(urls.prefix(2)))
        completions[0]() // The old handler cannot finish the replacement's request.
        XCTAssertEqual(received, Array(urls.prefix(2)))
        completions[1]()
        completions[2]()
        completions[3]()
        router.setHandler(handler)
        XCTAssertEqual(received, urls)
        XCTAssertEqual(replacementReceived, Array(urls.dropFirst()))
    }

    func testSynchronousRecoveryAndReentrantEnqueueKeepFIFOWithDuplicateCompletions() {
        let router = URLRouter()
        let urls = (1...3).map { URL(string: "https://example.com/\($0)")! }
        router.route(IncomingLink(url: urls[0]))
        router.route(IncomingLink(url: urls[1]))
        var received: [URL] = []
        router.setHandler { request in
            received.append(request.link.url)
            if request.link.url == urls[0] {
                router.route(IncomingLink(url: urls[2]))
            }
            request.finish()
            request.finish()
        }
        XCTAssertEqual(received, urls)
    }

    func testRetainedInputsKeepSourcesAndTreatRepeatedURLAsIndependentRequests() {
        let router = URLRouter()
        let source = LinkSource.app(AppSender(name: "Sender", bundleIdentifier: "test.sender", appURL: nil))
        let web = IncomingLink(url: URL(string: "https://example.com/repeated")!, source: source)
        let links = [web, IncomingLink(url: URL(string: "http://example.com")!, source: .unknown)]
            + ["html", "HTM", "xhtml"].map { IncomingLink(url: URL(fileURLWithPath: "/tmp/page.\($0)")) }
            + [web]
        links.forEach { router.route($0) }
        router.route(IncomingLink(url: URL(fileURLWithPath: "/tmp/notes.txt")))
        router.route(IncomingLink(url: URL(string: "mailto:test@example.com")!))
        var received: [IncomingLink] = []
        router.setHandler { request in
            received.append(request.link)
            request.finish()
        }
        XCTAssertEqual(received, links)
    }

    func testAsynchronousCompletionAfterRestoringHandlerAdvancesOnlyOnce() async throws {
        let router = URLRouter()
        let urls = (1...3).map { URL(string: "https://example.com/\($0)")! }
        urls.forEach { router.route(IncomingLink(url: $0)) }
        var received: [URL] = []
        var completions: [@MainActor @Sendable () -> Void] = []
        router.setHandler { request in
            received.append(request.link.url)
            completions.append(request.finish)
        }
        let first = try XCTUnwrap(completions.first)
        await Task { @MainActor in
            await Task.yield()
            first()
            first()
        }.value
        XCTAssertEqual(received, Array(urls.prefix(2)))
        completions[1]()
        XCTAssertEqual(received, urls)
        completions[2]()
    }

    func testHandlerCanPauseDuringSynchronousRecoveryWithoutConsumingNextRequest() {
        let router = URLRouter()
        let urls = (1...2).map { URL(string: "https://example.com/\($0)")! }
        urls.forEach { router.route(IncomingLink(url: $0)) }
        var received: [URL] = []
        router.setHandler { request in
            received.append(request.link.url)
            router.setHandler(nil)
            request.finish()
        }
        XCTAssertEqual(received, [urls[0]])
        router.setHandler { request in
            received.append(request.link.url)
            request.finish()
        }
        XCTAssertEqual(received, urls)
    }

    func testDeferredLinksMoveRepeatedURLToFrontWithNewIDLatestSourceAndStickyWarning() throws {
        let router = URLRouter()
        let url = URL(string: "https://example.com/repeated")!
        let source = LinkSource.app(AppSender(name: "Sender", bundleIdentifier: "test.sender", appURL: nil))
        var requests: [RoutingRequest] = []
        router.setHandler { requests.append($0) }
        let first = router.deferLink(IncomingLink(url: url, source: .unknown, mayHaveBeenOpened: true))
        let other = router.deferLink(IncomingLink(url: URL(string: "https://example.com/other")!))
        let second = router.deferLink(IncomingLink(url: url, source: source))

        XCTAssertEqual(router.deferredLinkStore.items.map(\.id), [second.id, other.id])
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(router.deferredLinkStore.items.map(\.link), [
            IncomingLink(url: url, source: source, mayHaveBeenOpened: true), other.link
        ])
        XCTAssertFalse(router.recallDeferredLink(id: first.id))
        XCTAssertTrue(router.recallDeferredLink(id: second.id))
        let recall = try XCTUnwrap(requests.first)
        XCTAssertTrue(recall.explicitDecisionRequired)
        XCTAssertEqual(recall.link, second.link)
        XCTAssertTrue(recall.link.mayHaveBeenOpened)
        XCTAssertEqual(router.deferredLinkStore.items, [other])
    }

    func testDeferredIdentityIncludesExactQueryFragmentAndLocalFileURL() throws {
        let router = URLRouter()
        let addresses = ["https://example.com/?q=1#a", "https://example.com/?q=2#a",
                         "https://example.com/?q=1#b", "https://example.com/?q=%31#a",
                         "file:///tmp/page.html#first", "file:///tmp/page.html#last"]
        for address in addresses {
            let link = IncomingLink(url: try XCTUnwrap(URL(string: address)))
            let first = router.deferLink(link)
            let latest = router.deferLink(link.markingMayHaveBeenOpened())
            XCTAssertNotEqual(latest.id, first.id)
            XCTAssertTrue(latest.link.mayHaveBeenOpened)
            XCTAssertFalse(router.deferredLinkStore.contains(first.id))
        }
        XCTAssertEqual(router.deferredLinkStore.items.map { $0.link.url.absoluteString }, Array(addresses.reversed()))
    }

    func testRoutingTheSameURLKeepsTheDeferredEntryAndBothLiveRequests() throws {
        let router = URLRouter()
        let link = IncomingLink(url: URL(string: "https://example.com/repeated")!)
        let deferred = router.deferLink(link)
        var requests: [RoutingRequest] = []
        router.setHandler { requests.append($0) }
        router.route(link)
        router.route(link)
        XCTAssertEqual(router.pendingCount, 1)
        try XCTUnwrap(requests.first).finish()
        XCTAssertEqual(requests.map(\.link), [link, link])
        requests.last?.finish()
        XCTAssertEqual(router.deferredLinkStore.items, [deferred])
    }

    func testRecallConsumesDeferredIDAndStartsExplicitDecisionRequestSynchronously() throws {
        let router = URLRouter()
        let link = IncomingLink(url: URL(string: "https://example.com/recalled")!, source: .unknown)
        let deferred = router.deferLink(link)
        var requests: [RoutingRequest] = []
        router.setHandler { requests.append($0) }

        XCTAssertTrue(router.recallDeferredLink(id: deferred.id))

        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(request.link, link)
        XCTAssertTrue(request.explicitDecisionRequired)
        XCTAssertEqual(router.activeRequestID, request.id)
        XCTAssertTrue(router.deferredLinkStore.items.isEmpty)

        XCTAssertFalse(router.recallDeferredLink(id: deferred.id))
        XCTAssertEqual(requests.count, 1, "The consumed DeferredID cannot create a second active request")
    }

    func testRecallWhileActiveOrWithoutHandlerIsASilentNoOpThatRetainsTheItem() throws {
        let router = URLRouter()
        let deferred = router.deferLink(IncomingLink(url: URL(string: "https://example.com/deferred")!))
        XCTAssertFalse(router.recallDeferredLink(id: deferred.id))
        XCTAssertEqual(router.deferredLinkStore.items.map(\.id), [deferred.id])

        var activeCompletion: (@MainActor @Sendable () -> Void)?
        var requests: [RoutingRequest] = []
        router.setHandler { request in
            requests.append(request)
            activeCompletion = request.finish
        }
        router.route(IncomingLink(url: URL(string: "https://example.com/active")!))
        XCTAssertEqual(requests.count, 1)

        XCTAssertFalse(router.recallDeferredLink(id: deferred.id))
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(router.deferredLinkStore.items.map(\.id), [deferred.id])

        try XCTUnwrap(activeCompletion)()
        XCTAssertTrue(router.recallDeferredLink(id: deferred.id))
        XCTAssertEqual(requests.count, 2)
        XCTAssertNotEqual(requests[0].id, requests[1].id)
    }
}
