import Foundation

struct DeferredID: Hashable, Sendable { let value = UUID() }

struct DeferredLink: Equatable, Sendable {
    let id: DeferredID
    let link: IncomingLink
}

@MainActor
final class DeferredLinkStore {
    private(set) var items: [DeferredLink] = []

    @discardableResult
    func add(_ link: IncomingLink) -> DeferredLink {
        var latest = link
        if let index = items.firstIndex(where: { $0.link.url.absoluteString == link.url.absoluteString }) {
            let previous = items.remove(at: index)
            if previous.link.mayHaveBeenOpened { latest = link.markingMayHaveBeenOpened() }
        }
        // A clear confirmation or menu action captured before this deferral owns only the old ID.
        let deferred = DeferredLink(id: DeferredID(), link: latest)
        items.insert(deferred, at: 0)
        return deferred
    }

    func contains(_ id: DeferredID) -> Bool {
        items.contains { $0.id == id }
    }

    func remove(_ ids: Set<DeferredID>) {
        items.removeAll { ids.contains($0.id) }
    }

    @discardableResult
    func consume(_ id: DeferredID) -> DeferredLink? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        return items.remove(at: index)
    }
}
