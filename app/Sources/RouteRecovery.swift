import Foundation

struct RouteLink: Equatable {
    let interface: String
    let ip: String
    let gateway: String
    var gatewayUnreachable = false

    var configured: Bool {
        IPv4Network.address(ip) != nil && IPv4Network.address(gateway) != nil &&
        !ip.hasPrefix("169.254.") && !ip.hasPrefix("0.") && !gateway.hasPrefix("0.") && ip != gateway
    }

    func problem(_ port: NetworkPort) -> String? {
        if !configured { return "等待\(port.shortLabel) 获取网络地址" }
        if gatewayUnreachable { return "\(port.shortLabel) 网关没有响应" }
        return nil
    }
}

struct NetworkObservation: Equatable {
    let wifi: RouteLink
    let usb: RouteLink
    let tetherDeviceAvailable: Bool

    subscript(_ port: NetworkPort) -> RouteLink { port == .wifi ? wifi : usb }
}

// 网络通知只触发采样。路由不符时，等待两个相同样本，避免应用中间状态。
struct RouteRecovery {
    enum Action: Equatable {
        case ready
        case waiting(String)
        case warning(String)
        case repair
    }

    private struct Change: Equatable {
        let policy: RoutingPolicy
        let primary: RouteLink
        let secondary: RouteLink?
        let driverAvailable: Bool
        let reason: String
    }

    private var pending: Change?
    private var firstSeen: TimeInterval = 0
    private var retryAfter: TimeInterval = 0
    private var attempts = 0

    mutating func observe(_ status: HelperStatus, _ links: NetworkObservation,
                          now: TimeInterval) -> Action {
        guard status.active, let policy = status.policy else {
            self = RouteRecovery()
            return status.active ? .warning("无法读取出口设置") : .ready
        }
        let primary = links[policy.primaryPort], proxy = links[policy.proxyPort]
        let other = links[policy.primaryPort == .wifi ? .usb : .wifi]
        let needsUSB = policy.primaryPort == .usb || policy.proxyPort == .usb
        let driver = needsUSB && !links.usb.configured && links.tetherDeviceAvailable
        let separate = policy.primaryPort != policy.proxyPort
        let primaryProblem = primary.problem(policy.primaryPort)
        let proxyProblem = proxy.problem(policy.proxyPort)
        let missingPrimary = !primary.configured && !(driver && policy.primaryPort == .usb)
        let primaryChanged = primary.interface != status.primaryInterface ||
            primary.gateway != status.primaryGateway || status.defaultInterface != primary.interface ||
            (!status.defaultGateway.isEmpty && status.defaultGateway != primary.gateway)
        let proxyChanged = separate && (proxy.configured
            ? status.proxyDown || proxy.interface != status.proxyInterface || proxy.gateway != status.proxyGateway
            : !status.proxyDown)
        // 同一出口也可能有另一张网卡的例外名单。
        let otherChanged = !separate && (other.configured ? other.gateway : "") !=
            (policy.primaryPort == .wifi ? status.usbGateway : status.wifiGateway)
        let nodeChanged = separate && !status.proxyDown && status.nodeInterface != status.proxyInterface
        let reason: String
        let canRepair: Bool
        if missingPrimary {
            reason = primaryProblem ?? "等待默认网络连接"
            canRepair = false
        } else if driver {
            reason = "正在识别 USB 共享"
            canRepair = true
        } else if primaryChanged || proxyChanged || otherChanged || status.routesMissing || nodeChanged {
            if primaryChanged { reason = "默认出口正在切换" }
            else if proxyChanged { reason = proxyProblem ?? "代理出口正在切换" }
            else if otherChanged { reason = "名单出口正在切换" }
            else if status.routesMissing { reason = "部分分流路由缺失" }
            else { reason = "代理节点出口已变化" }
            canRepair = true
        } else if let problem = primaryProblem ?? proxyProblem {
            reason = problem
            canRepair = false
        } else if status.dnsUnavailable {
            reason = "代理 DNS 未响应"
            canRepair = false
        } else if status.unresolved > 0 {
            reason = "\(status.unresolved) 个域名未解析"
            canRepair = true
        } else if status.health != "ok" {
            reason = "网络状态暂不可用"
            canRepair = false
        } else {
            self = RouteRecovery()
            return .ready
        }
        let change = Change(policy: policy, primary: primary, secondary: separate || otherChanged ? other : nil,
                            driverAvailable: driver, reason: reason)
        if change != pending {
            pending = change
            firstSeen = now
            attempts = 0
            retryAfter = 0
        }
        if now - firstSeen < 2 { return .waiting("正在确认网络状态…") }
        guard canRepair else {
            return now - firstSeen < 8 ? .waiting(reason) : .warning(reason)
        }
        guard now >= retryAfter else { return .warning(reason) }
        retryAfter = now + [15.0, 30.0, 60.0, 120.0][min(attempts, 3)]
        attempts += 1
        return .repair
    }
}
