import Darwin
import Foundation

struct InterfaceStatus {
    var exists = false
    var ipv4 = ""
    var ibytes: UInt64 = 0
    var obytes: UInt64 = 0
    var hasCounters: Bool = true
}

// 等待命令时同步读取输出，避免管道阻塞。
enum Shell {
    static func exec(_ path: String, _ arguments: [String], timeout: TimeInterval = 10) -> (status: Int32, output: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        task.environment = environment
        task.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        let descriptor = pipe.fileHandleForReading.fileDescriptor
        guard fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0 else { return (-1, "无法准备命令输出") }
        do {
            try task.run()
        } catch {
            return (-1, error.localizedDescription)
        }
        try? pipe.fileHandleForWriting.close()
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
            if count > 0, bytes.count < 1024 * 1024 {
                bytes.append(contentsOf: buffer.prefix(count))
            }
            if count <= 0 && !task.isRunning {
                return (task.terminationStatus, String(decoding: bytes, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines))
            }
            if ProcessInfo.processInfo.systemUptime >= deadline {
                if task.isRunning { task.terminate() }
                let killDeadline = ProcessInfo.processInfo.systemUptime + 0.25
                while task.isRunning && ProcessInfo.processInfo.systemUptime < killDeadline {
                    Thread.sleep(forTimeInterval: 0.01)
                }
                if task.isRunning { kill(task.processIdentifier, SIGKILL) }
                return (124, "命令执行超时")
            }
            if count <= 0 { Thread.sleep(forTimeInterval: 0.01) }
        }
    }
}

enum NetworkProbe {
    static func interfaces(_ names: [String]) -> [String: InterfaceStatus] {
        var result: [String: InterfaceStatus] = [:]
        readAddresses(names, into: &result)
        readByteCounters(names, into: &result)
        return result
    }

    static func parseHardwarePorts(_ text: String) -> [String: String] {
        var ports: [String: String] = [:]
        var port: String?
        for line in text.components(separatedBy: .newlines) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Hardware Port: ") {
                port = String(line.dropFirst("Hardware Port: ".count))
            } else if line.hasPrefix("Device: "), let name = port {
                let device = String(line.dropFirst("Device: ".count))
                if !device.isEmpty && ports[name] == nil { ports[name] = device }
                port = nil
            } else if line.isEmpty {
                port = nil
            }
        }
        return ports
    }

    static func hardwarePorts() -> [String: String] {
        let result = Shell.exec("/usr/sbin/networksetup", ["-listallhardwareports"])
        return result.status == 0 ? parseHardwarePorts(result.output) : [:]
    }

    static func usbCandidates(from ports: [String: String], excludingWifi wifi: String) -> [String] {
        let excluded = ["wi-fi", "airport", "thunderbolt", "bluetooth", "firewire", "bridge"]
        let preferred = ["alk", "iphone", "usb", "rndis", "cdc", "ncm", "ecm",
                         "modem", "mobile", "hotspot", "tether", "gadget",
                         "broadband", "boardband", "lan", "ethernet"]
        var primary: [String] = []
        var secondary: [String] = []
        var seen = Set<String>()
        for (portName, device) in ports.sorted(by: {
            (Int($0.value.dropFirst(2)) ?? Int.max) < (Int($1.value.dropFirst(2)) ?? Int.max)
        }) {
            guard device != wifi, device.hasPrefix("en"),
                  device.dropFirst(2).allSatisfy(\.isNumber),
                  !device.dropFirst(2).isEmpty else { continue }
            let lower = portName.lowercased()
            if excluded.contains(where: { lower == $0 || lower.contains($0) }) { continue }
            guard seen.insert(device).inserted else { continue }
            if preferred.contains(where: { lower.contains($0) }) {
                primary.append(device)
            } else {
                secondary.append(device)
            }
        }
        return primary + secondary
    }

    static func gateway(for iface: String) -> String {
        let result = Shell.exec("/usr/sbin/ipconfig", ["getoption", iface, "router"])
        if result.status == 0, let value = result.output.split(whereSeparator: \.isWhitespace).first,
           IPv4Network.address(String(value)) != nil { return String(value) }
        // 静态配置没有 DHCP 选项，回退逻辑与助手保持一致。
        let table = Shell.exec("/usr/sbin/netstat", ["-rnW", "-f", "inet"])
        for line in table.output.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            if fields.count >= 4, fields[0] == "default", fields[3] == iface,
               IPv4Network.address(String(fields[1])) != nil { return String(fields[1]) }
        }
        return ""
    }

    static func gatewayUnresolved(_ gateway: String, on iface: String) -> Bool {
        let result = Shell.exec("/usr/sbin/arp", ["-an", "-i", iface], timeout: 2)
        return result.status == 0 && hasIncompleteEntry(result.output, gateway: gateway, on: iface)
    }

    static func hasIncompleteEntry(_ table: String, gateway: String, on iface: String) -> Bool {
        table.split(separator: "\n").contains { row in
            let fields = row.split(whereSeparator: \.isWhitespace)
            return fields.count >= 6 && fields[1] == "(\(gateway))" &&
                fields[3] == "(incomplete)" && fields[5] == iface
        }
    }

    // 与特权助手使用相同的网段重叠规则。
    static func localNetworks() -> [IPv4Network] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [] }
        defer { freeifaddrs(head) }
        var networks: [IPv4Network] = []
        var cursor = head
        while let entry = cursor?.pointee {
            cursor = entry.ifa_next
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            networks.append(IPv4Network(address: ip, prefix: 32))
            if let netmask = entry.ifa_netmask {
                let mask = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
                }
                let prefix = (~mask).leadingZeroBitCount
                if prefix > 0, mask == UInt32.max << (32 - prefix) {
                    networks.append(IPv4Network(address: ip, prefix: prefix))
                }
            }
        }
        return networks
    }

    private static func readAddresses(_ names: [String], into result: inout [String: InterfaceStatus]) {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return }
        defer { freeifaddrs(head) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let name = String(cString: entry.pointee.ifa_name)
            guard names.contains(name) else { continue }
            var status = result[name] ?? InterfaceStatus(hasCounters: false)
            status.exists = true
            if status.ipv4.isEmpty, let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    status.ipv4 = String(decoding: host.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self)
                }
            }
            result[name] = status
        }
    }

    // 使用 64 位计数器，避免流量超过 4 GiB 后回绕。
    private static func readByteCounters(_ names: [String], into result: inout [String: InterfaceStatus]) {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else { return }

        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + 4 <= length {
                let messageLength = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard messageLength >= 4, messageLength <= length - offset else { break }
                if Int32(raw[offset + 3]) == RTM_IFINFO2, messageLength >= MemoryLayout<if_msghdr2>.size {
                    let info = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    var nameBuffer = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    if if_indextoname(UInt32(info.ifm_index), &nameBuffer) != nil {
                        let name = String(decoding: nameBuffer.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self)
                        if names.contains(name) {
                            var status = result[name] ?? InterfaceStatus()
                            status.exists = true
                            status.hasCounters = true
                            status.ibytes = info.ifm_data.ifi_ibytes
                            status.obytes = info.ifm_data.ifi_obytes
                            result[name] = status
                        }
                    }
                }
                offset += messageLength
            }
        }
    }
}

struct TrafficMeter {
    private(set) var downSpeed: Double = 0
    private(set) var upSpeed: Double = 0
    private var previous: (ibytes: UInt64, obytes: UInt64)?

    mutating func reset() {
        self = TrafficMeter()
    }

    @discardableResult
    mutating func update(_ status: InterfaceStatus, connected: Bool, interval: TimeInterval) -> (down: UInt64, up: UInt64) {
        guard status.exists, status.hasCounters, connected else {
            downSpeed = 0
            upSpeed = 0
            previous = nil
            return (0, 0)
        }
        var down: UInt64 = 0
        var up: UInt64 = 0
        downSpeed = 0
        upSpeed = 0
        if let previous = previous {
            down = Self.increase(from: previous.ibytes, to: status.ibytes)
            up = Self.increase(from: previous.obytes, to: status.obytes)
            if interval > 0 {
                downSpeed = Double(down) / interval
                upSpeed = Double(up) / interval
            }
        }
        previous = (status.ibytes, status.obytes)
        return (down, up)
    }

    static func increase(from old: UInt64, to new: UInt64) -> UInt64 {
        new >= old ? new - old : 0
    }
}
