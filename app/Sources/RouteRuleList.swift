import Darwin
import Foundation

enum RouteRuleList {
    enum TargetKind: String {
        case ipv4 = "IP"
        case cidr = "网段"
        case domain = "域名"
    }

    static let defaultNodeEntries: [String] = []

    static func policyPath(in stateDir: String) -> String {
        URL(fileURLWithPath: stateDir).appendingPathComponent(Config.policyFileName).path
    }

    static func listPath(for target: RouteListTarget, in stateDir: String) -> String {
        let name: String
        switch target {
        case .wifi: name = Config.wifiRoutesFileName
        case .usb: name = Config.usbRoutesFileName
        case .node: name = Config.nodeRoutesFileName
        }
        return URL(fileURLWithPath: stateDir).appendingPathComponent(name).path
    }

    static func loadPolicy(in stateDir: String) throws -> RoutingPolicy {
        let file = URL(fileURLWithPath: policyPath(in: stateDir))
        return parsePolicy(try UserConfiguration.read(file) ?? "")
    }

    static func parsePolicy(_ text: String) -> RoutingPolicy {
        var policy = RoutingPolicy()
        for rawLine in text.components(separatedBy: .newlines) {
            let fields = rawLine.components(separatedBy: "#")[0].split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard fields.count == 2,
                  let port = NetworkPort(rawValue: fields[1].trimmingCharacters(in: .whitespaces)) else { continue }
            switch fields[0].trimmingCharacters(in: .whitespaces) {
            case "primary_port": policy.primaryPort = port
            case "proxy_port": policy.proxyPort = port
            default: break
            }
        }
        return policy
    }

    static func policyData(_ policy: RoutingPolicy) -> Data {
        Data("# NetFork 双网口分流策略\nprimary_port=\(policy.primaryPort.rawValue)\nproxy_port=\(policy.proxyPort.rawValue)\n".utf8)
    }

    static func ensureInitialized(in stateDir: String) throws {
        let fm = FileManager.default
        let directory = URL(fileURLWithPath: stateDir)
        let legacyDir = URL(fileURLWithPath: Config.legacyStateDirectory)
        if stateDir == Config.stateDirectory,
           !fm.fileExists(atPath: directory.path),
           fm.fileExists(atPath: legacyDir.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            for item in [Config.policyFileName, Config.proxyConfigFileName, Config.wifiRoutesFileName,
                         Config.usbRoutesFileName, Config.nodeRoutesFileName, Config.legacyExtraIpsFileName] {
                let src = legacyDir.appendingPathComponent(item)
                let dst = directory.appendingPathComponent(item)
                if fm.fileExists(atPath: src.path), !fm.fileExists(atPath: dst.path),
                   let data = try? UserConfiguration.data(at: src) {
                    try? UserConfiguration.createIfMissing(data, at: dst)
                }
            }
            let legacyTraffic = legacyDir.appendingPathComponent("traffic")
            let newTraffic = directory.appendingPathComponent("traffic")
            if fm.fileExists(atPath: legacyTraffic.path), !fm.fileExists(atPath: newTraffic.path) {
                try? fm.copyItem(at: legacyTraffic, to: newTraffic)
            }
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        if stateDir == Config.stateDirectory {
            let newProxyOnly = URL(fileURLWithPath: Config.proxyOnlyListPath)
            let oldProxyOnly = URL(fileURLWithPath: Config.legacyProxyOnlyListPath)
            if !fm.fileExists(atPath: newProxyOnly.path),
               fm.fileExists(atPath: oldProxyOnly.path),
               let data = try? UserConfiguration.data(at: oldProxyOnly) {
                try? fm.createDirectory(at: newProxyOnly.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? UserConfiguration.createIfMissing(data, at: newProxyOnly)
            }
        }
        let usbPath = URL(fileURLWithPath: listPath(for: .usb, in: stateDir))
        if !fm.fileExists(atPath: usbPath.path) {
            let legacy = directory.appendingPathComponent(Config.legacyExtraIpsFileName)
            try UserConfiguration.createIfMissing(try UserConfiguration.read(legacy).map { Data($0.utf8) } ?? listData([], for: .usb), at: usbPath)
        }
        try UserConfiguration.createIfMissing(listData([], for: .wifi), at: URL(fileURLWithPath: listPath(for: .wifi, in: stateDir)))
        try UserConfiguration.createIfMissing(listData(defaultNodeEntries, for: .node), at: URL(fileURLWithPath: listPath(for: .node, in: stateDir)))
        try ProxySettings.ensureInitialized(in: stateDir)
    }

    static func loadEntries(for target: RouteListTarget, in stateDir: String) throws -> [String] {
        let file = URL(fileURLWithPath: listPath(for: target, in: stateDir))
        return parse(try UserConfiguration.read(file) ?? "", includeInvalid: true)
    }

    static func listData(_ entries: [String], for target: RouteListTarget) -> Data {
        let title = "# \(target.shortLabel)名单 (每行一个 IPv4 地址、CIDR 网段或域名)"
        return Data(([title] + entries).joined(separator: "\n").appending("\n").utf8)
    }

    static func parse(_ text: String, includeInvalid: Bool = false) -> [String] {
        var seen = Set<String>()
        return text.components(separatedBy: .newlines).compactMap { rawLine in
            let value = rawLine.components(separatedBy: "#")[0].trimmingCharacters(in: .whitespaces).lowercased()
            // 保留无效条目，便于在编辑器中修正或删除。
            let entry = value.hasSuffix(".") && HostTarget.isDomain(HostTarget.removingTrailingDot(value))
                ? HostTarget.removingTrailingDot(value) : value
            guard !entry.isEmpty, includeInvalid || classify(entry) != nil else { return nil }
            return seen.insert(entry).inserted ? entry : nil
        }
    }

    static func normalize(_ input: String) -> String {
        HostTarget.normalize(input, preserveCIDR: true)
    }

    static func classify(_ value: String, protecting localNetworks: [IPv4Network] = []) -> TargetKind? {
        let kind: TargetKind
        let network: IPv4Network
        if let address = IPv4Network.host(value) {
            kind = .ipv4
            network = address
        } else if let cidr = IPv4Network.cidr(value) {
            kind = .cidr
            network = cidr
        } else {
            return HostTarget.isDomain(HostTarget.removingTrailingDot(value)) ? .domain : nil
        }
        return (IPv4Network.reserved + localNetworks).contains(where: network.overlaps) ? nil : kind
    }
}

// 原子写入配置，操作失败时仅回滚未被再次修改的文件。
enum UserConfiguration {
    static let maximumBytes = 65_536
    static func data(at url: URL) throws -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSURLErrorKey: url])
        }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var metadata = stat()
        let limit = maximumBytes
        guard fstat(descriptor, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
              metadata.st_size <= limit else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "无效或过大的配置文件：\(url.path)"])
        }
        let bytes = try file.read(upToCount: limit + 1) ?? Data()
        guard bytes.count <= limit else {
            throw CocoaError(.fileReadTooLarge, userInfo: [NSURLErrorKey: url])
        }
        return bytes
    }

    static func read(_ url: URL) throws -> String? {
        guard let bytes = try data(at: url) else { return nil }
        guard let text = String(data: bytes, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding, userInfo: [NSURLErrorKey: url])
        }
        return text
    }

    static func write(_ data: Data, to url: URL) throws {
        guard data.count <= maximumBytes else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "配置文件超过 64 KiB：\(url.path)"])
        }
        try data.write(to: url, options: .atomic)
    }

    static func createIfMissing(_ data: Data, at url: URL) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        // 避免覆盖其他入口刚迁移的文件。
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".netfork-\(UUID())")
        try data.write(to: temporary, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: temporary) }
        if link(temporary.path, url.path) != 0 && errno != EEXIST {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSURLErrorKey: url])
        }
    }

    static func restore(_ original: Data?, replacing attempted: Data, at url: URL) throws {
        guard try data(at: url) == attempted else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "文件已被其他程序修改"])
        }
        if let original {
            try original.write(to: url, options: .atomic)
        } else {
            try FileManager.default.removeItem(at: url)
        }
    }
}
