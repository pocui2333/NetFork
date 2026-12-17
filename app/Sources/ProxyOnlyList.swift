import Foundation

struct ProxyOnlyGroup: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var entries: [String]

    static func == (lhs: ProxyOnlyGroup, rhs: ProxyOnlyGroup) -> Bool {
        lhs.title == rhs.title && lhs.entries == rhs.entries
    }
}

// 文件头之后，注释行表示分组名，每行一个目标。
enum ProxyOnlyList {
    static let ungroupedTitle = "其他"
    private static let legacyHeader = [
        "# 必须经代理访问的目标, 每行一个, 可用 * 通配。",
        "# 代理不可用时这些目标一律拦截, 在任何网络下都不直连。",
    ]

    static let header = [
        "# SSH 代理名单，每行一个目标，可使用 * 通配。",
        "# 此文件由 NetFork 的 SSH ProxyCommand 读取。",
    ]

    static func parse(_ text: String) -> [ProxyOnlyGroup] {
        var groups: [ProxyOnlyGroup] = []
        var pendingTitle: String?

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                if !header.contains(line), !legacyHeader.contains(line), !line.hasPrefix("# 来源:") {
                    pendingTitle = line.drop(while: { $0 == "#" || $0 == " " }).trimmingCharacters(in: .whitespaces)
                }
                continue
            }
            let entry = HostTarget.removingTrailingDot(
                line.components(separatedBy: "#")[0].trimmingCharacters(in: .whitespaces).lowercased()
            )
            guard isValidEntry(entry) else { continue }
            if let title = pendingTitle {
                groups.append(ProxyOnlyGroup(title: title, entries: [entry]))
                pendingTitle = nil
            } else if groups.isEmpty {
                groups.append(ProxyOnlyGroup(title: ungroupedTitle, entries: [entry]))
            } else {
                groups[groups.count - 1].entries.append(entry)
            }
        }
        return groups
    }

    static func serialize(_ groups: [ProxyOnlyGroup]) -> String {
        var lines = header
        for group in groups where !group.entries.isEmpty {
            lines.append("")
            lines.append("# \(group.title)")
            lines.append(contentsOf: group.entries)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func count(_ groups: [ProxyOnlyGroup]) -> Int {
        groups.reduce(0) { $0 + $1.entries.count }
    }

    static func isValidEntry(_ entry: String) -> Bool {
        let value = HostTarget.removingTrailingDot(entry)
        if !value.contains("*") {
            return IPv4Network.address(value) != nil || HostTarget.isDomain(value) || value == "localhost"
        }
        return value.utf8.count <= 253 && value.contains(".") &&
            value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
                (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
                    label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 42 }
            }
    }

    static func normalize(_ input: String) -> String {
        HostTarget.normalize(input)
    }

    static func save(_ groups: [ProxyOnlyGroup], to path: String) throws {
        let file = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try UserConfiguration.write(Data(serialize(groups).utf8), to: file)
    }
}
