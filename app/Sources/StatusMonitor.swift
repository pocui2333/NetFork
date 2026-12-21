import Cocoa
import SystemConfiguration

final class StatusMonitor {
    private struct Link: Equatable {
        var interface: String
        var ip: String
        var gateway: String
    }

    private struct Observation: Equatable {
        var wifi: Link
        var usb: Link
        var defaultInterface: String
        var tetherDeviceAvailable: Bool
    }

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
    private var leaseChanged = false
    private var observation: Observation?
    private var lastRepair: (observation: Observation, time: Date)?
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
        dynamicStore = SCDynamicStoreCreate(nil, "NetFork" as CFString, { _, changedKeys, info in
            guard let info else { return }
            let monitor = Unmanaged<StatusMonitor>.fromOpaque(info).takeUnretainedValue()
            let keys = changedKeys as? [String] ?? []
            monitor.scheduleRefresh(leaseChanged: keys.contains { $0.hasSuffix("/DHCP") })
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
        ) { [weak self] _ in self?.scheduleRefresh(leaseChanged: true) }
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

    func accept(_ status: HelperStatus) {
        model.splitActive = status.active
        model.defaultIf = status.defaultInterface
        model.nodeIf = status.nodeInterface
        if let policy = status.policy {
            model.primaryPort = policy.primaryPort
            model.proxyPort = policy.proxyPort
        }
        model.state = status.active ? (status.health == "ok" ? .active : .routeWarning) : .idle
    }

    private func scheduleRefresh(leaseChanged: Bool) {
        self.leaseChanged = self.leaseChanged || leaseChanged
        debounce?.cancel()
        let request = DispatchWorkItem { [weak self] in self?.refresh() }
        debounce = request
        DispatchQueue.main.asyncAfter(deadline: .now() + (leaseChanged ? 0.3 : 1.2), execute: request)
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
              refreshPending || Date().timeIntervalSince(lastSlowProbe) >= Config.slowProbeInterval else { return }
        probing = true
        refreshPending = false
        lastSlowProbe = Date()
        let sampleGeneration = generation
        let leaseChanged = self.leaseChanged
        self.leaseChanged = false
        let currentProxySettings = self.proxySettings
        queue.async {
            let result = self.helper.status()
            let status = try? result.get()
            let ports = NetworkProbe.hardwarePorts()
            var wifi = ports["Wi-Fi"] ?? Config.wifiInterface
            if let applied = status?.wifiInterface, !applied.isEmpty, ports["Wi-Fi"] == nil { wifi = applied }
            let nativeCandidates = NetworkProbe.usbCandidates(from: ports, excludingWifi: wifi)
            let interfaces = NetworkProbe.interfaces([wifi, Config.tetherInterface] + nativeCandidates)
            let usb = nativeCandidates.first(where: { interfaces[$0]?.exists == true && !(interfaces[$0]?.ipv4.isEmpty ?? true) })
                ?? nativeCandidates.first(where: { interfaces[$0]?.exists == true })
                ?? Config.tetherInterface
            let wifiLink = Link(interface: wifi, ip: interfaces[wifi]?.ipv4 ?? "", gateway: NetworkProbe.gateway(for: wifi))
            let usbLink = Link(interface: usb, ip: interfaces[usb]?.ipv4 ?? "", gateway: NetworkProbe.gateway(for: usb))
            let needsUSB = status?.policy.map { $0.primaryPort == .usb || $0.proxyPort == .usb } ?? false
            var tetherAvailable = false
            if status?.active == true, needsUSB, usb == Config.tetherInterface, usbLink.ip.isEmpty,
               let driver = Bundle.main.path(forResource: "tetherkit-cli", ofType: nil, inDirectory: "bin") {
                let devices = Shell.exec(driver, ["--list", "--lang", "zh"], timeout: 3)
                tetherAvailable = devices.status == 0 && devices.output.contains("Bus ")
            }
            let current = Observation(wifi: wifiLink, usb: usbLink, defaultInterface: status?.defaultInterface ?? "",
                                      tetherDeviceAvailable: tetherAvailable)
            let protected = NetworkProbe.localNetworks() + [wifiLink.gateway, usbLink.gateway].compactMap(IPv4Network.host)
            let proxyRunning = ProxyManager.isProxyRunning(currentProxySettings)
            DispatchQueue.main.async {
                self.probing = false
                if self.generation == sampleGeneration && !self.model.isBusy {
                    self.model.proxyRunning = proxyRunning
                    self.apply(result, observation: current, protecting: protected, leaseChanged: leaseChanged)
                }
                self.runSlowProbeIfNeeded()
            }
        }
    }

    private func apply(_ result: Result<HelperStatus, HelperError>, observation current: Observation,
                       protecting networks: [IPv4Network], leaseChanged: Bool) {
        let previous = observation
        observation = current
        protectedNetworks = networks
        model.wifiInterface = current.wifi.interface
        model.usbInterface = current.usb.interface
        model.wifiIp = current.wifi.ip
        model.usbIp = current.usb.ip
        switch result {
        case .success(let status):
            accept(status)
            onUpdate?()
            guard status.active, let policy = status.policy else { return }
            let primary = policy.primaryPort == .wifi ? current.wifi : current.usb
            let proxy = policy.proxyPort == .wifi ? current.wifi : current.usb
            let linksChanged = previous.map { prior in
                prior.wifi != current.wifi || prior.usb != current.usb
            } ?? true
            let defaultChanged = current.defaultInterface != status.primaryInterface &&
                previous?.defaultInterface != current.defaultInterface
            let gatewayChanged = primary.interface != status.primaryInterface || primary.gateway != status.primaryGateway ||
                proxy.interface != status.proxyInterface || proxy.gateway != status.proxyGateway
            let tetherReappeared = current.tetherDeviceAvailable && previous?.tetherDeviceAvailable != true
            // 系统可能在地址不变时清掉路由，或在首次刷新后才完成 DHCP。
            let primaryReady = !primary.ip.isEmpty && !primary.gateway.isEmpty
            let proxyReady = !proxy.ip.isEmpty && !proxy.gateway.isEmpty
            let retryNeeded = primaryReady && (status.routesMissing ||
                current.defaultInterface != status.primaryInterface ||
                (proxyReady && gatewayChanged))
            let shouldRepair = (linksChanged && (previous != nil || gatewayChanged)) ||
                defaultChanged || leaseChanged || tetherReappeared || retryNeeded
            guard shouldRepair else { return }
            if let lastRepair, lastRepair.observation == current, Date().timeIntervalSince(lastRepair.time) < 30 {
                return
            }
            lastRepair = (current, Date())
            onNetworkChange?()
        case .failure(let error):
            if model.splitActive { model.state = .routeWarning }
            if model.inlineFeedback == nil {
                model.inlineFeedback = error.message
                model.inlineFeedbackIsError = true
            }
            onUpdate?()
        }
    }
}
