import Cocoa
import SystemConfiguration

final class StatusMonitor {
    private let model: SplitStatusModel
    private let helper: HelperClient
    private let queue = DispatchQueue(label: "netfork.status", qos: .utility)
    private let dailyTraffic = DailyTrafficStore(
        directory: URL(fileURLWithPath: Config.stateDirectory).appendingPathComponent("traffic"),
        saveInterval: Config.trafficSaveInterval
    )
    private var wifiMeter = TrafficMeter()
    private var usbMeter = TrafficMeter()
    private var lastTrafficInterfaces: [String] = []
    private var lastSample: Date?
    private var lastSlowProbe = Date.distantPast
    private var timer: Timer?
    private var dynamicStore: SCDynamicStore?
    private var wakeObserver: NSObjectProtocol?
    private var debounce: DispatchWorkItem?
    private var generation = 0
    private var probing = false
    private var refreshPending = false
    private var recovery = RouteRecovery()
    private var confirming = false
    private var repairError: String?
    private(set) var protectedNetworks: [IPv4Network] = []

    var onUpdate: (() -> Void)?
    var onNetworkChange: (() -> Void)?
    var proxySettings = ProxyPreset.monocloud.defaults

    init(model: SplitStatusModel, helper: HelperClient) {
        self.model = model
        self.helper = helper
    }

    func start() {
        var context = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                            retain: nil, release: nil, copyDescription: nil)
        dynamicStore = SCDynamicStoreCreate(nil, "NetFork" as CFString, { _, _, info in
            guard let info else { return }
            let monitor = Unmanaged<StatusMonitor>.fromOpaque(info).takeUnretainedValue()
            monitor.scheduleRefresh()
        }, &context)
        if let dynamicStore {
            let patterns = [
                "State:/Network/Service/[^/]+/(IPv4|DHCP)",
                "State:/Network/Interface/[^/]+/(IPv4|Link|AirPort)"
            ]
            SCDynamicStoreSetNotificationKeys(dynamicStore, ["State:/Network/Global/IPv4"] as CFArray, patterns as CFArray)
            SCDynamicStoreSetDispatchQueue(dynamicStore, .main)
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.scheduleRefresh() }
        timer = Timer.scheduledTimer(withTimeInterval: Config.fastPollInterval, repeats: true) { [weak self] _ in
            self?.poll()
        }
        model.wifiTodayBytes = dailyTraffic.today.wifiTotal
        model.wifiMonthBytes = dailyTraffic.monthWifiTotal
        model.usbTodayBytes = dailyTraffic.today.tetherTotal
        model.usbMonthBytes = dailyTraffic.monthTetherTotal
        refresh()
    }

    func stop() {
        timer?.invalidate()
        debounce?.cancel()
        if let dynamicStore { SCDynamicStoreSetDispatchQueue(dynamicStore, nil) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        dailyTraffic.save()
    }

    func invalidate() {
        generation += 1
    }

    func refresh() {
        refreshPending = true
        runSlowProbeIfNeeded()
    }

    func reportRepairFailure(_ error: HelperError) {
        let reason = error.message.contains("sudo:") ? "请点刷新路由进行授权" : "刷新失败，稍后重试"
        repairError = reason
        model.state = .routeWarning(reason)
    }

    func accept(_ status: HelperStatus) {
        repairError = nil
        updatePorts(status)
        model.state = status.active ? (status.health == "ok" ? .active : .waiting("正在确认网络状态…")) : .idle
        if !status.active { recovery = RouteRecovery() }
    }

    private func updatePorts(_ status: HelperStatus) {
        model.splitActive = status.active
        model.defaultIf = status.defaultInterface
        model.nodeIf = status.nodeInterface
        if let policy = status.policy {
            model.primaryPort = policy.primaryPort
            model.proxyPort = policy.proxyPort
        }
    }

    private func scheduleRefresh() {
        // 合并 DHCP、地址和全局路由通知，废弃切换前发出的读请求。
        generation += 1
        debounce?.cancel()
        let request = DispatchWorkItem { [weak self] in self?.refresh() }
        debounce = request
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: request)
    }

    private func poll() {
        let names = [model.wifiInterface, model.usbInterface]
        let statuses = NetworkProbe.interfaces(names)
        let wifi = statuses[model.wifiInterface] ?? InterfaceStatus()
        let usb = statuses[model.usbInterface] ?? InterfaceStatus()
        if lastTrafficInterfaces != names {
            if lastTrafficInterfaces.first != names.first { wifiMeter.reset() }
            if lastTrafficInterfaces.last != names.last { usbMeter.reset() }
            lastTrafficInterfaces = names
        }
        let now = Date()
        let interval = lastSample.map { max(0.2, now.timeIntervalSince($0)) } ?? 0
        lastSample = now
        let wifiTraffic = wifiMeter.update(wifi, connected: !wifi.ipv4.isEmpty, interval: interval)
        let usbTraffic = usbMeter.update(usb, connected: !usb.ipv4.isEmpty, interval: interval)
        dailyTraffic.add(wifiDown: wifiTraffic.down, wifiUp: wifiTraffic.up,
                         tetherDown: usbTraffic.down, tetherUp: usbTraffic.up, now: now)
        model.wifiIp = wifi.ipv4
        model.usbIp = usb.ipv4
        model.wifiTodayBytes = dailyTraffic.today.wifiTotal
        model.wifiMonthBytes = dailyTraffic.monthWifiTotal
        model.usbTodayBytes = dailyTraffic.today.tetherTotal
        model.usbMonthBytes = dailyTraffic.monthTetherTotal
        model.wifiDownSpeed = wifiMeter.downSpeed
        model.wifiUpSpeed = wifiMeter.upSpeed
        model.usbDownSpeed = usbMeter.downSpeed
        model.usbUpSpeed = usbMeter.upSpeed
        runSlowProbeIfNeeded()
    }

    private func runSlowProbeIfNeeded() {
        guard !probing, !model.isBusy,
              refreshPending || Date().timeIntervalSince(lastSlowProbe) >= (confirming ? 2 : Config.slowProbeInterval) else { return }
        probing = true
        refreshPending = false
        lastSlowProbe = Date()
        let sampleGeneration = generation
        let currentProxySettings = self.proxySettings
        queue.async {
            let result = self.helper.status()
            let status = try? result.get()
            let ports = NetworkProbe.hardwarePorts()
            var wifi = ports["Wi-Fi"] ?? Config.wifiInterface
            if let applied = status?.wifiInterface, !applied.isEmpty, ports["Wi-Fi"] == nil { wifi = applied }
            let nativeCandidates = NetworkProbe.usbCandidates(from: ports, excludingWifi: wifi)
            let interfaces = NetworkProbe.interfaces([wifi, Config.tetherInterface] + nativeCandidates)
            func link(_ name: String) -> RouteLink {
                let ip = interfaces[name]?.ipv4 ?? ""
                return RouteLink(interface: name, ip: ip, gateway: ip.isEmpty ? "" : NetworkProbe.gateway(for: name))
            }
            let wifiLink = link(wifi)
            let candidates = nativeCandidates.filter { interfaces[$0]?.exists == true }.map(link)
            var usbLink = candidates.first(where: { $0.configured }) ?? candidates.first ?? link(Config.tetherInterface)
            let usb = usbLink.interface
            if usbLink.configured {
                usbLink.gatewayUnreachable = NetworkProbe.gatewayUnresolved(usbLink.gateway, on: usb)
            }
            let needsUSB = status?.policy.map { $0.primaryPort == .usb || $0.proxyPort == .usb } ?? false
            var tetherAvailable = false
            if status?.active == true, needsUSB, usb == Config.tetherInterface, !usbLink.configured,
               let driver = Bundle.main.path(forResource: "tetherkit-cli", ofType: nil, inDirectory: "bin") {
                let devices = Shell.exec(driver, ["--list", "--lang", "zh"], timeout: 3)
                tetherAvailable = devices.status == 0 && devices.output.contains("Bus ")
            }
            let current = NetworkObservation(wifi: wifiLink, usb: usbLink,
                                      tetherDeviceAvailable: tetherAvailable)
            let protected = NetworkProbe.localNetworks() + [wifiLink.gateway, usbLink.gateway].compactMap(IPv4Network.host)
            let proxyRunning = ProxyManager.isProxyRunning(currentProxySettings)
            DispatchQueue.main.async {
                self.probing = false
                if self.generation == sampleGeneration && !self.model.isBusy {
                    self.model.proxyRunning = proxyRunning
                    self.apply(result, observation: current, protecting: protected)
                }
                self.runSlowProbeIfNeeded()
            }
        }
    }

    private func apply(_ result: Result<HelperStatus, HelperError>, observation current: NetworkObservation,
                       protecting networks: [IPv4Network]) {
        confirming = false
        protectedNetworks = networks
        model.wifiInterface = current.wifi.interface
        model.usbInterface = current.usb.interface
        model.wifiIp = current.wifi.ip
        model.usbIp = current.usb.ip
        switch result {
        case .success(let status):
            updatePorts(status)
            let action = recovery.observe(status, current, now: ProcessInfo.processInfo.systemUptime)
            switch action {
            case .ready:
                repairError = nil
                if status.active && !model.proxyRunning {
                    model.state = .routeWarning("代理端口未响应，请检查开关")
                } else {
                    model.state = status.active ? .active : .idle
                }
            case .waiting(let message):
                repairError = nil
                model.state = .waiting(message)
                confirming = true
            case .warning(let reason):
                model.state = .routeWarning(repairError ?? reason)
            case .repair:
                repairError = nil
                model.state = .waiting("正在更新变化的路由…")
            }
            onUpdate?()
            if action == .repair { onNetworkChange?() }
        case .failure(let error):
            recovery = RouteRecovery()
            if model.splitActive { model.state = .routeWarning(error.message) }
            else if model.inlineFeedback == nil {
                model.inlineFeedback = error.message
                model.inlineFeedbackIsError = true
            }
            onUpdate?()
        }
    }
}
