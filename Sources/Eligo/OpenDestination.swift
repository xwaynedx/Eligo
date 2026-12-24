import Foundation

extension URL {
    var isSupportedLink: Bool {
        let scheme = self.scheme?.lowercased()
        if scheme == "http" || scheme == "https" { return true }
        return isFileURL && ["html", "htm", "xhtml"].contains(pathExtension.lowercased())
    }

    fileprivate var hasAbsoluteLocalPath: Bool {
        guard path(percentEncoded: true).hasPrefix("/") else { return false }
        let host = self.host(percentEncoded: true) ?? ""
        return host.isEmpty || host.lowercased() == "localhost"
    }
}

enum OpeningMode: String, Codable, Hashable, Sendable {
    case normal
    case privateBrowsing

    func supports(_ url: URL) -> Bool {
        guard self == .privateBrowsing else { return true }
        guard url.isSupportedLink else { return false }
        return !url.isFileURL || url.hasAbsoluteLocalPath
    }
}

struct OpenDestinationID: Codable, Hashable, Sendable {
    let browserID: Browser.ID
    let mode: OpeningMode
}

struct OpenDestination: Identifiable, Hashable, Sendable {
    let browser: Browser
    let mode: OpeningMode

    var id: OpenDestinationID {
        OpenDestinationID(browserID: browser.id, mode: mode)
    }
}
