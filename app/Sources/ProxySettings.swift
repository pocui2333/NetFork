import Foundation

enum ProxyRestartMode: String, CaseIterable, Identifiable {
    case none
    case app

    var id: String { rawValue }
    var label: String {
        switch self {
        case .app: return "自动重启代理应用"
        case .none: return "保持运行（推荐）"
        }
    }
}

enum ProxyPreset: String, CaseIterable, Identifiable {
    case monocloud
    case clash
    case surge
    case custom

    var id: String { rawValue }
    var title: String {
        switch self {
        case .monocloud: return "MonoCloud"
        case .clash: return "Clash / Mihomo"
        case .surge: return "Surge"
        case .custom: return "自定义"
        }
    }

    var defaults: ProxySettings {
        switch self {
        case .monocloud:
            return ProxySettings(
                restartMode: .none,
                proxyAppPath: "/Applications/MonoProxyMac.app",
                proxyBundleId: "com.MonoCloud.MonoProxyMac",
                proxyName: "MonoProxyMac",
                socksHost: "127.0.0.1",
                socksPort: 8119,
                dnsPort: 1277,
                logDir: "~/Library/Logs/MonoProxy"
            )
        case .clash:
            return ProxySettings(
                restartMode: .app,
                proxyAppPath: "/Applications/Clash Verge.app",
                proxyBundleId: "io.github.clash-verge-rev.clash-verge-rev",
                proxyName: "Clash Verge",
                socksHost: "127.0.0.1",
                socksPort: 7897,
                dnsPort: 0,
                logDir: ""
            )
        case .surge:
            return ProxySettings(
                restartMode: .app,
                proxyAppPath: "/Applications/Surge.app",
                proxyBundleId: "com.nssurge.surge-mac",
                proxyName: "Surge",
                socksHost: "127.0.0.1",
                socksPort: 6153,
                dnsPort: 0,
                logDir: ""
            )
        case .custom:
            return ProxySettings(
                restartMode: .none,
                proxyAppPath: "",
                proxyBundleId: "",
                proxyName: "自定义代理",
                socksHost: "127.0.0.1",
                socksPort: 1080,
                dnsPort: 0,
                logDir: ""
            )
        }
    }
}

struct ProxySettings: Equatable {
    var restartMode: ProxyRestartMode = .none
    var proxyAppPath: String = "/Applications/MonoProxyMac.app"
    var proxyBundleId: String = "com.MonoCloud.MonoProxyMac"
    var proxyName: String = "MonoProxyMac"
    var socksHost: String = "127.0.0.1"
    var socksPort: Int = 8119
    var dnsPort: Int = 1277
    var logDir: String = "~/Library/Logs/MonoProxy"

    private var isMonoCloud: Bool {
        proxyBundleId == "com.MonoCloud.MonoProxyMac" ||
            (proxyAppPath as NSString).lastPathComponent == "MonoProxyMac.app"
    }

    static func configPath(in stateDir: String) -> String {
        URL(fileURLWithPath: stateDir).appendingPathComponent(Config.proxyConfigFileName).path
    }

    static func load(in stateDir: String) throws -> ProxySettings {
        let url = URL(fileURLWithPath: configPath(in: stateDir))
        guard let text = try UserConfiguration.read(url) else {
            return ProxyPreset.monocloud.defaults
        }
        return parse(text)
    }

    static func ensureInitialized(in stateDir: String) throws {
        let url = URL(fileURLWithPath: configPath(in: stateDir))
        try UserConfiguration.createIfMissing(serialize(ProxyPreset.monocloud.defaults), at: url)
    }

    static func save(_ settings: ProxySettings, in stateDir: String) throws {
        let url = URL(fileURLWithPath: configPath(in: stateDir))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try UserConfiguration.write(serialize(settings), to: url)
    }

    static func parse(_ text: String) -> ProxySettings {
        var settings = ProxyPreset.monocloud.defaults
        var explicitRestart = false
        for rawLine in text.components(separatedBy: .newlines) {
            let clean = rawLine.components(separatedBy: "#")[0]
            let fields = clean.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard fields.count == 2 else { continue }
            let key = fields[0].trimmingCharacters(in: .whitespaces)
            let value = fields[1].trimmingCharacters(in: .whitespaces)
            switch key {
            case "restart_mode":
                explicitRestart = value == "explicit"
                settings.restartMode = explicitRestart ? .app : (ProxyRestartMode(rawValue: value) ?? .none)
            case "proxy_app_path":
                settings.proxyAppPath = sanitizeSingleLine(value)
            case "proxy_bundle_id":
                settings.proxyBundleId = sanitizeSingleLine(value)
            case "proxy_name":
                settings.proxyName = sanitizeSingleLine(value)
            case "socks_host":
                if isValidSocksHost(value) { settings.socksHost = value }
            case "socks_port":
                if let port = Int(value), (1...65535).contains(port) { settings.socksPort = port }
            case "dns_port":
                if let port = Int(value), (0...65535).contains(port) { settings.dnsPort = port }
            case "log_dir":
                settings.logDir = sanitizeSingleLine(value)
            default:
                break
            }
        }
        // 旧版 MonoCloud 预设自动写入 app，升级后仅保留用户在新版明确选择的重启。
        if settings.isMonoCloud && !explicitRestart { settings.restartMode = .none }
        return settings
    }

    static func serialize(_ settings: ProxySettings) -> Data {
        let host = isValidSocksHost(settings.socksHost) ? settings.socksHost : "127.0.0.1"
        let socks = (1...65535).contains(settings.socksPort) ? settings.socksPort : 8119
        let dns = (0...65535).contains(settings.dnsPort) ? settings.dnsPort : 0
        let mode = settings.isMonoCloud && settings.restartMode == .app ? "explicit" : settings.restartMode.rawValue
        let lines = [
            "# NetFork 通用代理配置",
            "restart_mode=\(mode)",
            "proxy_app_path=\(sanitizeSingleLine(settings.proxyAppPath))",
            "proxy_bundle_id=\(sanitizeSingleLine(settings.proxyBundleId))",
            "proxy_name=\(sanitizeSingleLine(settings.proxyName))",
            "socks_host=\(host)",
            "socks_port=\(socks)",
            "dns_port=\(dns)",
            "log_dir=\(sanitizeSingleLine(settings.logDir))"
        ]
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    static func isValidSocksHost(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == "localhost" || IPv4Network.address(trimmed) != nil
    }

    static func sanitizeSingleLine(_ value: String) -> String {
        value.replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "#", with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    func resolvedLogDirectory() -> URL? {
        let trimmed = logDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath)
    }
}
