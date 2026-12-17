import Foundation

enum HostTarget {
    static func normalize(_ input: String, preserveCIDR: Bool = false) -> String {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if preserveCIDR {
            let parts = text.split(separator: "/", omittingEmptySubsequences: false)
            if parts.count == 2, IPv4Network.address(String(parts[0])) != nil {
                return text
            }
        }
        var authority = text[...]
        if let separator = authority.range(of: "://") {
            authority = authority[separator.upperBound...]
        }
        if let separator = authority.firstIndex(where: { "/?#".contains($0) }) {
            authority = authority[..<separator]
        }
        if let at = authority.lastIndex(of: "@") {
            authority = authority[authority.index(after: at)...]
        }
        if let colon = authority.firstIndex(of: ":") {
            authority = authority[..<colon]
        }
        return removingTrailingDot(String(authority))
    }

    static func removingTrailingDot(_ value: String) -> String {
        value.hasSuffix(".") ? String(value.dropLast()) : value
    }

    static func isDomain(_ value: String) -> Bool {
        let labels = value.split(separator: ".", omittingEmptySubsequences: false)
        guard value.utf8.count <= 253, labels.count >= 2, let topLevel = labels.last,
              (2...63).contains(topLevel.utf8.count), topLevel.utf8.allSatisfy(isLetter) else { return false }
        return labels.allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
                label.utf8.allSatisfy { isLetter($0) || (48...57).contains($0) || $0 == 45 }
        }
    }

    private static func isLetter(_ ascii: UInt8) -> Bool {
        (65...90).contains(ascii) || (97...122).contains(ascii)
    }
}

struct IPv4Network: Equatable {
    let first: UInt32
    let last: UInt32

    init(address: UInt32, prefix: Int) {
        let mask: UInt32 = prefix == 0 ? 0 : UInt32.max << (32 - prefix)
        first = address & mask
        last = first | ~mask
    }

    func overlaps(_ other: Self) -> Bool {
        first <= other.last && other.first <= last
    }

    static func address(_ value: String) -> UInt32? {
        let octets = value.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return nil }
        var address: UInt32 = 0
        for octet in octets {
            guard let number = UInt8(octet), String(number) == octet else { return nil }
            address = (address << 8) | UInt32(number)
        }
        return address
    }

    static func host(_ value: String) -> Self? {
        address(value).map { Self(address: $0, prefix: 32) }
    }

    static func cidr(_ value: String) -> Self? {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let address = address(String(parts[0])),
              let prefix = Int(parts[1]), (8...32).contains(prefix), String(prefix) == parts[1] else { return nil }
        return Self(address: address, prefix: prefix)
    }

    static let reserved = ["0.0.0.0/8", "127.0.0.0/8", "169.254.0.0/16", "198.18.0.0/15"]
        .compactMap(cidr) + [Self(address: 0xe0000000, prefix: 3)]
}
