import Cocoa
import Darwin
import Foundation

enum ProxyManager {
    private static let queue = DispatchQueue(label: "netfork.proxy", qos: .userInitiated)

    static func resolvedAppURL(for settings: ProxySettings) -> URL? {
        if !settings.proxyAppPath.isEmpty {
            let expanded = (settings.proxyAppPath as NSString).expandingTildeInPath
            if FileManager.default.fileExists(atPath: expanded) {
                return URL(fileURLWithPath: expanded)
            }
        }
        if !settings.proxyBundleId.isEmpty {
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: settings.proxyBundleId)
        }
        return nil
    }

    static func inspectAppBundle(at url: URL) -> (path: String, bundleId: String, name: String)? {
        guard let bundle = Bundle(url: url),
              let bundleId = bundle.bundleIdentifier, !bundleId.isEmpty else { return nil }
        let display = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        return (url.path, bundleId, display)
    }

    static func isProxyRunning(_ settings: ProxySettings) -> Bool {
        if !settings.proxyBundleId.isEmpty,
           !NSRunningApplication.runningApplications(withBundleIdentifier: settings.proxyBundleId).isEmpty {
            return true
        }
        if let appURL = resolvedAppURL(for: settings) {
            let standardized = appURL.standardizedFileURL.path
            if NSWorkspace.shared.runningApplications.contains(where: {
                $0.bundleURL?.standardizedFileURL.path == standardized
            }) {
                return true
            }
        }
        return isPortOpen(host: settings.socksHost, port: settings.socksPort, timeoutMs: 250)
    }

    static func isPortOpen(host: String, port: Int, timeoutMs: Int32 = 300) -> Bool {
        guard (1...65535).contains(port) else { return false }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        let targetHost = (host == "localhost") ? "127.0.0.1" : host
        guard inet_pton(AF_INET, targetHost, &addr.sin_addr) == 1 else { return false }

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }

        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if connectResult == 0 { return true }
        guard errno == EINPROGRESS else { return false }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&pfd, 1, timeoutMs) > 0, (pfd.revents & Int16(POLLOUT)) != 0 else { return false }
        var soError: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len) == 0 else { return false }
        return soError == 0
    }

    static func stop(_ settings: ProxySettings, completion: @escaping (Result<Void, HelperError>) -> Void) {
        guard settings.restartMode == .app else {
            completion(.success(()))
            return
        }
        guard let appURL = resolvedAppURL(for: settings) else {
            completion(.failure(HelperError(message: "未找到代理应用。在「代理设置」中重新选择应用。")))
            return
        }
        let running = runningApplications(for: settings, appURL: appURL)
        if running.isEmpty {
            completion(.success(()))
            return
        }
        for app in running {
            _ = app.terminate()
        }
        queue.async {
            let deadline = Date().addingTimeInterval(3.5)
            while Date() < deadline {
                let alive = DispatchQueue.main.sync {
                    !runningApplications(for: settings, appURL: appURL).isEmpty
                }
                if !alive { break }
                Thread.sleep(forTimeInterval: 0.15)
            }
            let stillRunning = DispatchQueue.main.sync {
                !runningApplications(for: settings, appURL: appURL).isEmpty
            }
            DispatchQueue.main.async {
                if stillRunning {
                    let name = settings.proxyName.isEmpty ? "代理软件" : settings.proxyName
                    completion(.failure(HelperError(message: "\(name) 未自动退出。手动退出后重试。")))
                } else {
                    completion(.success(()))
                }
            }
        }
    }

    static func launch(_ settings: ProxySettings, completion: @escaping (Result<Void, HelperError>) -> Void) {
        guard settings.restartMode == .app else {
            completion(.success(()))
            return
        }
        guard let appURL = resolvedAppURL(for: settings) else {
            completion(.failure(HelperError(message: "未找到代理应用。在「代理设置」中重新选择应用。")))
            return
        }
        queue.async {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.createsNewApplicationInstance = false
            NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, error in
                if let error {
                    DispatchQueue.main.async {
                        completion(.failure(HelperError(message: "代理启动失败：\(error.localizedDescription)")))
                    }
                    return
                }
                // 等待代理和可选的 DNS 服务就绪后再检查状态。
                let portDeadline = Date().addingTimeInterval(4.0)
                while Date() < portDeadline {
                    let socksReady = isPortOpen(host: settings.socksHost, port: settings.socksPort, timeoutMs: 200)
                    let dnsReady = settings.dnsPort <= 0 || isPortOpen(host: "127.0.0.1", port: settings.dnsPort, timeoutMs: 150)
                    if socksReady && dnsReady { break }
                    Thread.sleep(forTimeInterval: 0.2)
                }
                DispatchQueue.main.async { completion(.success(())) }
            }
        }
    }

    private static func runningApplications(for settings: ProxySettings, appURL: URL) -> [NSRunningApplication] {
        var seen = Set<pid_t>()
        var matches: [NSRunningApplication] = []
        if !settings.proxyBundleId.isEmpty {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: settings.proxyBundleId) {
                if seen.insert(app.processIdentifier).inserted { matches.append(app) }
            }
        }
        let targetPath = appURL.standardizedFileURL.path
        for app in NSWorkspace.shared.runningApplications where app.bundleURL?.standardizedFileURL.path == targetPath {
            if seen.insert(app.processIdentifier).inserted { matches.append(app) }
        }
        return matches
    }
}
