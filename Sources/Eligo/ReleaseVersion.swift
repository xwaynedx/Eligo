import Foundation

struct ReleaseVersion: Equatable, Comparable, Sendable {
    let major: Int
    let minor: Int
    let patch: Int

    init?(tag: String) {
        var text = tag
        if text.hasPrefix("v") {
            text.removeFirst()
        }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3,
              let values = Self.numericComponents(parts) else {
            return nil
        }
        major = values[0]
        minor = values[1]
        patch = values.count == 3 ? values[2] : 0
    }

    static func < (lhs: ReleaseVersion, rhs: ReleaseVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }

    static func displayText(forTag tag: String) -> String {
        tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    }

    private static func numericComponents(_ parts: [Substring]) -> [Int]? {
        var values: [Int] = []
        for part in parts {
            guard !part.isEmpty,
                  part.allSatisfy({ $0 >= "0" && $0 <= "9" }),
                  let value = Int(part) else {
                return nil
            }
            values.append(value)
        }
        return values
    }
}
