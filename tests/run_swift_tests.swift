import Darwin
import Foundation

@main
struct NetForkTests {
    static func main() {
        let suites: [(String, () throws -> Void)] = [
            ("RouteRuleList", routeRules),
            ("ProxySettings", proxySettingsTests),
            ("RouteRecovery", routeRecovery),
            ("ProxyOnlyList", proxyList),
            ("UserConfiguration", configuration),
            ("TrafficMeter", traffic),
            ("LogParser", logs),
            ("NetworkProbe.parseHardwarePorts", hardwarePorts),
            ("Shell.exec", shell)
        ]
        do {
            for (name, test) in suites {
                try test()
                print("PASS \(name)")
            }
            print("Swift tests passed (\(suites.count) suites).")
        } catch {
            FileHandle.standardError.write(Data("FAIL \(error)\n".utf8))
            exit(1)
        }
    }

    private struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String,
                               line: UInt = #line) throws {
        guard condition() else { throw Failure(description: "line \(line): \(message)") }
    }

    private static func routeRules() throws {
        let examples: [(String, RouteRuleList.TargetKind?)] = [
            ("192.168.152.0/21", .cidr), ("101.0.0.0/8", .cidr), ("1.2.3.4/32", .cidr),
            ("8.8.8.8", .ipv4), ("256.2.3.4", nil), ("01.2.3.4", nil), ("10.0.0.0/99", nil),
            ("0.0.0.0/0", nil), ("32.0.0.0/7", nil), ("32.0.0.0/08", nil), ("127.0.0.1", nil),
            ("127.0.0.0/8", nil), ("169.254.0.0/16", nil), ("198.18.0.0/15", nil), ("198.19.1.1", nil),
            ("198.16.0.0/12", nil), ("224.0.0.1", nil), ("8.8.8.8/31", .cidr),
            ("valid-1.EXAMPLE", .domain), ("example.com.", .domain), ("-bad.example", nil),
            ("bad-.example", nil), ("a..example", nil), ("a.éxample", nil),
            (String(repeating: "a", count: 63) + ".com", .domain),
            (String(repeating: "a", count: 64) + ".com", nil)
        ]
        for (entry, kind) in examples {
            try expect(RouteRuleList.classify(entry) == kind, "classification for \(entry)")
        }
        let protecting = ["192.168.12.0/24", "10.2.3.1/32"].compactMap(IPv4Network.cidr)
        try expect(RouteRuleList.classify("192.168.12.1", protecting: protecting) == nil, "local network")
        try expect(RouteRuleList.classify("10.0.0.0/8", protecting: protecting) == nil, "gateway overlap")
        try expect(RouteRuleList.classify("192.168.13.1", protecting: protecting) == .ipv4, "adjacent subnet")
        let text = "# comment\n EXAMPLE.COM. # comment\nexample.com\ninvalid-.com\n8.8.8.8\n"
        try expect(RouteRuleList.parse(text) == ["example.com", "8.8.8.8"], "trim, validate and deduplicate")
        try expect(RouteRuleList.parse(text, includeInvalid: true).contains("invalid-.com"), "editable invalid rule")
        try expect(RouteRuleList.normalize(" HTTPS://user@EXAMPLE.COM.:8443/home?x=a@b ") == "example.com", "URL authority")
        try expect(RouteRuleList.normalize("192.168.152.0/21") == "192.168.152.0/21", "preserve CIDR")
        try expect(RouteRuleList.normalize("10.0.0.0/99") == "10.0.0.0/99", "keep invalid mask for rejection")
        try expect(RouteRuleList.parsePolicy("primary_port = usb # new\nproxy_port = wifi\nproxy_port=w ifi")
                   == RoutingPolicy(primaryPort: .usb, proxyPort: .wifi), "policy value parsing")
    }

    private static func proxySettingsTests() throws {
        var mono = ProxyPreset.monocloud.defaults
        try expect(mono.restartMode == .none, "MonoCloud stays open by default")
        try expect(ProxySettings.parse("restart_mode=app").restartMode == .none, "legacy MonoCloud default")
        mono.restartMode = .app
        for settings in [mono, ProxyPreset.clash.defaults, ProxyPreset.surge.defaults] {
            let text = String(decoding: ProxySettings.serialize(settings), as: UTF8.self)
            try expect(ProxySettings.parse(text) == settings, "preserve explicit restart")
        }
        let parsed = ProxySettings.parse("""
            # comment
            restart_mode = none
            proxy_app_path = /Applications/Clash Verge.app
            proxy_bundle_id = io.github.clash-verge-rev.clash-verge-rev
            proxy_name = Clash Verge
            socks_host = localhost
            socks_port = 7897
            dns_port = 0
            log_dir = ~/Logs
            """)
        try expect(parsed.restartMode == .none && parsed.socksHost == "localhost" && parsed.socksPort == 7897 && parsed.dnsPort == 0,
                   "proxy settings parsing")
        let serialized = String(decoding: ProxySettings.serialize(parsed), as: UTF8.self)
        try expect(ProxySettings.parse(serialized) == parsed, "proxy settings round trip")
        let invalid = ProxySettings.parse("socks_host=bad host\nsocks_port=99999\ndns_port=-1\n")
        try expect(invalid == ProxyPreset.monocloud.defaults, "invalid proxy values fall back to safe defaults")
    }

    private static func routeRecovery() throws {
        func status(_ extra: String = "") -> HelperStatus {
            HelperStatus("""
            version=2
            active=1
            health=ok
            primary_port=wifi
            proxy_port=usb
            primary_interface=en0
            primary_gateway=192.168.1.1
            proxy_interface=en5
            proxy_gateway=192.168.0.1
            default_interface=en0
            default_gateway=192.168.1.1
            node_interface=en5
            \(extra)
            """)!
        }
        let wifi = RouteLink(interface: "en0", ip: "192.168.1.10", gateway: "192.168.1.1")
        let usb = RouteLink(interface: "en5", ip: "192.168.0.10", gateway: "192.168.0.1")
        let missing = RouteLink(interface: "en5", ip: "", gateway: "")
        func sample(_ primary: RouteLink, _ secondary: RouteLink) -> NetworkObservation {
            NetworkObservation(wifi: primary, usb: secondary, tetherDeviceAvailable: false)
        }
        var recovery = RouteRecovery()
        let normal = sample(wifi, usb)
        let renewed = RouteLink(interface: "en0", ip: "192.168.1.11", gateway: wifi.gateway)
        try expect(recovery.observe(status(), normal, now: 0) == .ready, "stable")
        try expect(recovery.observe(status(), sample(renewed, usb), now: 2) == .ready, "DHCP renewal")
        let transient = sample(RouteLink(interface: "en0", ip: "169.254.1.5", gateway: wifi.gateway), usb)
        let changed = sample(RouteLink(interface: "en0", ip: "192.168.2.10", gateway: "192.168.2.1"), usb)
        func waiting(_ action: RouteRecovery.Action) -> Bool { if case .waiting = action { return true }; return false }
        func warning(_ action: RouteRecovery.Action) -> Bool { if case .warning = action { return true }; return false }
        try expect(waiting(recovery.observe(status(), transient, now: 3)), "no warning during DHCP")
        try expect(warning(recovery.observe(status(), transient, now: 12)), "no repair with invalid lease")
        try expect(waiting(recovery.observe(status(), changed, now: 13)), "confirm new gateway")
        try expect(recovery.observe(status(), changed, now: 15) == .repair, "gateway changed")
        try expect(warning(recovery.observe(status(), changed, now: 16)), "cooldown")
        try expect(recovery.observe(status(), changed, now: 30) == .repair, "retry")
        try expect(warning(recovery.observe(status(), changed, now: 45)), "increasing backoff")
        try expect(recovery.observe(status(), normal, now: 46) == .ready, "recovered")
        try expect(waiting(recovery.observe(status(), sample(wifi, missing), now: 47)), "USB transient")
        try expect(recovery.observe(status(), sample(wifi, missing), now: 49) == .repair, "USB protection")
        let down = status("proxy_link_down=1")
        _ = recovery.observe(down, sample(wifi, missing), now: 50)
        try expect(warning(recovery.observe(down, sample(wifi, missing), now: 60)), "no redundant protection")
        try expect(waiting(recovery.observe(down, normal, now: 61)), "confirm USB")
        try expect(recovery.observe(down, normal, now: 63) == .repair, "USB back")
        for issue in ["routes_missing=1", "default_gateway=192.168.1.8", "node_interface=en0"] {
            recovery = RouteRecovery()
            try expect(waiting(recovery.observe(status(issue), normal, now: 0)), "pending " + issue)
            try expect(recovery.observe(status(issue), normal, now: 3) == .repair, "repair " + issue)
        }
        let dns = status("dns_port=1277\nproxy_dns_ready=0")
        _ = recovery.observe(dns, normal, now: 4)
        try expect(warning(recovery.observe(dns, normal, now: 15)), "no route reset on DNS outage")
        let arp = "? (192.168.0.1) at (incomplete) on en5 ifscope [ethernet]"
        try expect(NetworkProbe.hasIncompleteEntry(arp, gateway: usb.gateway, on: "en5"), "USB gateway unreachable")
        try expect(!NetworkProbe.hasIncompleteEntry(arp, gateway: usb.gateway, on: "en0"), "independent interfaces")
    }

    private static func proxyList() throws {
        let legacy = """
        # 必须经代理访问的目标, 每行一个, 可用 * 通配。
        # 代理不可用时这些目标一律拦截, 在任何网络下都不直连。
        # group one
        HTTPS.example.COM.
        *.example.com # note
        # group two
        sample.net
        """
        let groups = ProxyOnlyList.parse(legacy)
        try expect(groups.map(\.title) == ["group one", "group two"], "group immediately follows legacy header")
        try expect(groups.first?.entries == ["https.example.com", "*.example.com"], "normalized entries")
        try expect(ProxyOnlyList.parse(ProxyOnlyList.serialize(groups)) == groups, "round trip")
        let noHeader = ProxyOnlyList.parse("# group\nexample.com")
        try expect(noHeader.first?.title == "group", "headerless group")
        let currentHeader = ProxyOnlyList.header.joined(separator: "\n")
        try expect(ProxyOnlyList.parse(currentHeader + "\n# group\nexample.com").first?.title == "group", "current header")
        try expect(ProxyOnlyList.normalize("ssh://user@EXAMPLE.COM.:22/path?q=a@b") == "example.com", "URL normalization")
        try expect(!ProxyOnlyList.isValidEntry("*.bad-.example"), "invalid wildcard label")
    }

    private static func configuration() throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/.swift-tests-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacy = directory.appendingPathComponent(Config.legacyExtraIpsFileName)
        try Data("203.0.113.5\n".utf8).write(to: legacy)
        try RouteRuleList.ensureInitialized(in: directory.path)
        let migrated = try RouteRuleList.loadEntries(for: .usb, in: directory.path)
        try expect(migrated == ["203.0.113.5"], "legacy USB rules migrate")
        try Data("203.0.113.6\n".utf8).write(to: legacy)
        try RouteRuleList.ensureInitialized(in: directory.path)
        let unchanged = try RouteRuleList.loadEntries(for: .usb, in: directory.path)
        try expect(unchanged == migrated, "migration preserves an existing destination")
        let initializedNodes = try RouteRuleList.loadEntries(for: .node, in: directory.path)
        try expect(initializedNodes.isEmpty, "public builds must start without preset proxy nodes")
        let initializedProxy = try ProxySettings.load(in: directory.path)
        try expect(initializedProxy == ProxyPreset.monocloud.defaults, "initializes default proxy.conf")

        let url = URL(fileURLWithPath: RouteRuleList.policyPath(in: directory.path))
        let original = RouteRuleList.policyData(RoutingPolicy())
        let edited = RouteRuleList.policyData(RoutingPolicy(primaryPort: .usb, proxyPort: .wifi))
        try UserConfiguration.write(original, to: url)
        try UserConfiguration.write(edited, to: url)
        try UserConfiguration.restore(original, replacing: edited, at: url)
        let restored = try UserConfiguration.data(at: url)
        try expect(restored == original, "failed apply restores original bytes")
        do {
            try UserConfiguration.restore(nil, replacing: edited, at: url)
            throw Failure(description: "rollback clobbered a concurrent edit")
        } catch is CocoaError {
            let current = try UserConfiguration.data(at: url)
            try expect(current == original, "concurrent edit preserved")
        }
        do {
            try UserConfiguration.write(Data(count: UserConfiguration.maximumBytes + 1), to: url)
            throw Failure(description: "oversized write succeeded")
        } catch is CocoaError {
            let current = try UserConfiguration.data(at: url)
            try expect(current == original, "write error preserved the original file")
        }
    }

    private static func traffic() throws {
        var meter = TrafficMeter()
        let base = UInt64(UInt32.max) - 1
        let first = meter.update(.init(exists: true, ibytes: base, obytes: base), connected: true, interval: 1)
        try expect(first.down == 0, "first sample is baseline")
        let second = meter.update(.init(exists: true, ibytes: base + 402, obytes: base + 50), connected: true, interval: 2)
        try expect(second == (402, 50) && meter.downSpeed == 201 && meter.upSpeed == 25, "64-bit counters")
        let reset = meter.update(.init(exists: true, ibytes: 40, obytes: 25), connected: true, interval: 1)
        try expect(reset == (0, 0), "counter reset produces zero delta")
        try expect(TrafficMeter.increase(from: base, to: 2) == 0, "a drop near 4 GiB is also a reset")
        meter.update(.init(exists: true, hasCounters: false), connected: true, interval: 1)
        let resumed = meter.update(.init(exists: true, ibytes: 1000, obytes: 500), connected: true, interval: 1)
        try expect(resumed == (0, 0), "missing counters reset baseline")

        let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/.traffic-tests-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let encoder = JSONEncoder()
        try encoder.encode(DayTraffic(date: "2026-11-30", wifiDown: 999, wifiUp: 1, tetherDown: 888, tetherUp: 2))
            .write(to: dir.appendingPathComponent("2026-11-30.json"))
        try encoder.encode(DayTraffic(date: "2026-12-01", wifiDown: 100, wifiUp: 50, tetherDown: 200, tetherUp: 25))
            .write(to: dir.appendingPathComponent("2026-12-01.json"))
        try encoder.encode(DayTraffic(date: "2026-12-17", wifiDown: 30, wifiUp: 20, tetherDown: 40, tetherUp: 10))
            .write(to: dir.appendingPathComponent("2026-12-17.json"))
        var components = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 12, day: 17, hour: 12)
        let dec17 = components.date!
        let store = DailyTrafficStore(directory: dir, saveInterval: 0, now: dec17)
        try expect(store.monthWifiTotal == 200 && store.monthTetherTotal == 275, "sums only current month")
        store.add(wifiDown: 10, wifiUp: 5, tetherDown: 20, tetherUp: 5, now: dec17)
        try expect(store.monthWifiTotal == 215 && store.monthTetherTotal == 300, "live add updates month total")
        components.day = 18
        let dec18 = components.date!
        store.add(wifiDown: 1, wifiUp: 2, tetherDown: 3, tetherUp: 4, now: dec18)
        try expect(store.monthWifiTotal == 218 && store.monthTetherTotal == 307, "midnight rollover preserves month sum")
    }

    private static func logs() throws {
        let result = LogParser.parse("""
            INFO  11:26:12.340 [rndis-ctl ] runtime.cc:258  RX 5 pps
            [131.076143][ERR][Tunnel][28] Connection lost
            plain line

            """)
        try expect(result.count == 3, "skip blank lines")
        try expect(result[0].time == "11:26:12" && result[0].module == "rndis-ctl" && result[0].isTrafficStat,
                   "TetherKit log")
        try expect(result[1].time == "+131s" && result[1].level == .error && result[1].message == "Connection lost",
                   "MonoProxy log")
        try expect(result[2].message == "plain line", "unknown format")
    }

    private static func hardwarePorts() throws {
        let ports = NetworkProbe.parseHardwarePorts("""
            Hardware Port: Ethernet
            Device: en0

            Hardware Port: Wi-Fi
            Device: en1
            Ethernet Address: 00:00:00:00:00:00

            Hardware Port: ALK Mobile Boardband
            Device: en5

            Hardware Port: Missing

            Device: en9
            Hardware Port: Wi-Fi
            Device: en7
            """)
        try expect(ports == ["Ethernet": "en0", "Wi-Fi": "en1", "ALK Mobile Boardband": "en5"], "device mapping")
        try expect(NetworkProbe.parseHardwarePorts("").isEmpty, "empty inventory")
        let usb = NetworkProbe.usbCandidates(from: [
            "Wi-Fi": "en0",
            "Thunderbolt 1": "en1",
            "Thunderbolt Bridge": "bridge0",
            "Bluetooth PAN": "en9",
            "ALK Mobile Boardband": "en5",
            "iPhone USB": "en6",
            "CDC NCM": "en7",
            "Custom Dongle": "en8"
        ], excludingWifi: "en0")
        try expect(usb == ["en5", "en6", "en7", "en8"], "universal USB candidates exclude built-ins")
    }

    private static func shell() throws {
        let result = Shell.exec("/bin/echo", ["hello"], timeout: 2)
        try expect(result.status == 0 && result.output == "hello", "process stdout")
        let timeout = Shell.exec("/bin/sleep", ["5"], timeout: 0.1)
        try expect(timeout.status == 124, "bounded process wait")
    }
}
