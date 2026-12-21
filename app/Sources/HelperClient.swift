import Cocoa

struct HelperStatus {
    let active: Bool
    let health: String
    let routesMissing: Bool
    let defaultGateway: String
    let wifiGateway: String
    let usbGateway: String
    let proxyDown: Bool
    let dnsUnavailable: Bool
    let unresolved: Int
    let policy: RoutingPolicy?
    let wifiInterface: String
    let usbInterface: String
    let primaryInterface: String
    let primaryGateway: String
    let proxyInterface: String
    let proxyGateway: String
    let defaultInterface: String
    let nodeInterface: String

    init?(_ output: String) {
        var fields: [String: String] = [:]
        for line in output.split(separator: "\n") {
            guard let separator = line.firstIndex(of: "=") else { continue }
            fields[String(line[..<separator])] = String(line[line.index(after: separator)...])
        }
        guard fields["version"] == "2", let state = fields["active"], state == "0" || state == "1" else { return nil }
        active = state == "1"
        health = fields["health"] ?? "warning"
        defaultGateway = fields["default_gateway"] ?? ""
        wifiGateway = fields["wifi_gateway"] ?? ""
        usbGateway = fields["usb_gateway"] ?? ""
        proxyDown = fields["proxy_link_down"] == "1"
        dnsUnavailable = (Int(fields["dns_port"] ?? "") ?? 0) > 0 && fields["proxy_dns_ready"] == "0"
        unresolved = Int(fields["unresolved_domains"] ?? "") ?? 0
        routesMissing = fields["routes_missing"] == "1"
        if let primary = NetworkPort(rawValue: fields["primary_port"] ?? ""),
           let proxy = NetworkPort(rawValue: fields["proxy_port"] ?? "") {
            policy = RoutingPolicy(primaryPort: primary, proxyPort: proxy)
        } else {
            policy = nil
        }
        wifiInterface = fields["wifi_interface"] ?? ""
        usbInterface = fields["usb_interface"] ?? ""
        primaryInterface = fields["primary_interface"] ?? ""
        primaryGateway = fields["primary_gateway"] ?? ""
        proxyInterface = fields["proxy_interface"] ?? ""
        proxyGateway = fields["proxy_gateway"] ?? ""
        defaultInterface = fields["default_interface"] ?? ""
        nodeInterface = fields["node_interface"] ?? ""
    }
}

enum HelperAction: String {
    case start, reroute, stop
    case clearLog = "clear-log"
}

final class HelperClient {
    private let queue = DispatchQueue(label: "netfork.helper", qos: .userInitiated)
    private let username = NSUserName()
    private let path = Config.systemHelperPath

    // 状态轮询不提权，避免反复请求密码。
    func status() -> Result<HelperStatus, HelperError> {
        guard trustedInstallation() else {
            return .failure(HelperError(message: "未找到可用的特权助手。运行 ./enable-passwordless.sh 安装。"))
        }
        let result = Shell.exec(path, ["status", username])
        guard result.status == 0, let status = HelperStatus(result.output) else {
            return .failure(HelperError(message: "无法读取分流状态。检查特权助手的安装和版本。"))
        }
        return .success(status)
    }

    func run(_ action: HelperAction, allowPrompt: Bool = true,
             completion: @escaping (Result<String, HelperError>) -> Void) {
        queue.async {
            if case .failure(let error) = self.status() {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            let arguments = [self.path, action.rawValue, self.username]
            let result = Shell.exec("/usr/bin/sudo", ["-n", "--"] + arguments, timeout: 120)
            DispatchQueue.main.async {
                if result.status == 0 {
                    completion(.success(result.output))
                } else if allowPrompt && result.output.split(separator: "\n").contains(where: {
                    $0.hasPrefix("sudo:") && ($0.contains("a password is required") ||
                                              $0.contains("not allowed to execute") || $0.contains("not in the sudoers"))
                }) {
                    completion(self.runWithAuthorization(arguments))
                } else {
                    let message = result.output.isEmpty ? "特权助手执行失败 (\(result.status))" : result.output
                    completion(.failure(HelperError(message: message)))
                }
            }
        }
    }

    private func trustedInstallation() -> Bool {
        var current = URL(fileURLWithPath: path)
        while current.path != "/" {
            var metadata = stat()
            guard lstat(current.path, &metadata) == 0, metadata.st_uid == 0,
                  metadata.st_mode & 0o022 == 0 else { return false }
            let kind = metadata.st_mode & S_IFMT
            guard kind == (current.path == path ? S_IFREG : S_IFDIR) else { return false }
            // 只读权限仍可能被 ACL 中的写入授权覆盖。
            let acl = Shell.exec("/bin/ls", ["-lde", current.path])
            guard acl.status == 0,
                  !acl.output.split(separator: "\n").dropFirst().contains(where: { $0.contains(" allow ") }) else { return false }
            current.deleteLastPathComponent()
        }
        return FileManager.default.isExecutableFile(atPath: path)
    }

    private func runWithAuthorization(_ arguments: [String]) -> Result<String, HelperError> {
        dispatchPrecondition(condition: .onQueue(.main))
        let quoted = arguments.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        let escaped = quoted.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let source = """
        with timeout of 125 seconds
          do shell script "\(escaped)" with administrator privileges without altering line endings
        end timeout
        """
        var error: NSDictionary?
        if let result = NSAppleScript(source: source)?.executeAndReturnError(&error), let output = result.stringValue {
            return .success(output)
        }
        return .failure(HelperError(message: error?[NSAppleScript.errorMessage] as? String ?? "管理员授权失败"))
    }
}
