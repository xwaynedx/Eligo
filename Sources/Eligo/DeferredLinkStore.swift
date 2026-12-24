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
        let deferred = DeferredLink(id: DeferredID(), link: link)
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
