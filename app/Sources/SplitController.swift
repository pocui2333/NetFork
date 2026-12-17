import Cocoa

final class SplitController {
    let model = SplitStatusModel()
    let helper = HelperClient()
    private(set) lazy var monitor = StatusMonitor(model: model, helper: helper)
    private let directory = Config.stateDirectory
    private(set) var proxySettings = ProxyPreset.monocloud.defaults
    var onUpdate: (() -> Void)?

    func startMonitoring() {
        // 先迁移用户目录，再加载流量记录。
        do {
            try RouteRuleList.ensureInitialized(in: directory)
        } catch {
            feedback(error.localizedDescription, failed: true)
        }
        monitor.onUpdate = { [weak self] in self?.refreshConfiguration() }
        monitor.onNetworkChange = { [weak self] in
            self?.perform(.reroute, message: "网络已变化，正在刷新路由…", allowPrompt: false)
        }
        refreshConfiguration()
        monitor.start()
    }

    func refreshConfiguration() {
        do {
            if !model.splitActive && !model.isBusy {
                let policy = try RouteRuleList.loadPolicy(in: directory)
                model.primaryPort = policy.primaryPort
                model.proxyPort = policy.proxyPort
            }
            let loadedProxy = try ProxySettings.load(in: directory)
            proxySettings = loadedProxy
            monitor.proxySettings = loadedProxy
            model.proxyName = loadedProxy.proxyName.isEmpty ? "SOCKS5" : loadedProxy.proxyName
            model.socksPort = loadedProxy.socksPort
            model.wifiRoutesCount = try RouteRuleList.loadEntries(for: .wifi, in: directory).count
            model.usbRoutesCount = try RouteRuleList.loadEntries(for: .usb, in: directory).count
            model.nodeRoutesCount = try RouteRuleList.loadEntries(for: .node, in: directory).count
            let path = Self.proxyListPath
            model.proxyOnlyCount = try path.flatMap { try UserConfiguration.read(URL(fileURLWithPath: $0)) }
                .map { ProxyOnlyList.count(ProxyOnlyList.parse($0)) } ?? 0
        } catch {
            feedback(error.localizedDescription, failed: true)
        }
        onUpdate?()
    }

    static var proxyListPath: String? {
        FileManager.default.fileExists(atPath: Config.proxyOnlyListPath) ? Config.proxyOnlyListPath :
            Bundle.main.path(forResource: Config.bundledProxyOnlyList, ofType: "txt")
    }

    func setEnabled(_ enabled: Bool) {
        if enabled {
            perform(.start, message: "正在配置网卡与路由…", quiesceProxy: proxySettings.restartMode == .app)
        } else {
            perform(.stop, message: "正在停止分流…")
        }
    }

    func refreshRoutes() {
        perform(.reroute, message: "正在刷新路由…")
    }

    func updatePolicy(primary: NetworkPort, proxy: NetworkPort) {
        guard !model.isBusy else { return }
        let proxyChanged = (proxy != model.proxyPort)
        let policy = RoutingPolicy(primaryPort: primary, proxyPort: proxy)
        let url = URL(fileURLWithPath: RouteRuleList.policyPath(in: directory))
        updateFile(at: url, data: RouteRuleList.policyData(policy), apply: model.splitActive,
                   quiesceProxy: model.splitActive && proxyChanged && proxySettings.restartMode == .app) { result in
            switch result {
            case .success:
                self.model.primaryPort = primary
                self.model.proxyPort = proxy
                self.feedback("策略已保存", failed: false)
            case .failure(let error):
                self.feedback(error.localizedDescription, failed: true)
            }
            self.onUpdate?()
        }
    }

    func saveProxySettings(_ settings: ProxySettings, completion: @escaping (Result<Void, Error>) -> Void) {
        guard !model.isBusy else {
            completion(.failure(HelperError(message: "分流操作正在进行")))
            return
        }
        let url = URL(fileURLWithPath: ProxySettings.configPath(in: directory))
        let apply = model.splitActive && (settings.dnsPort != proxySettings.dnsPort ||
            (settings.restartMode == .app && settings != proxySettings))
        updateFile(at: url, data: ProxySettings.serialize(settings), apply: apply,
                   quiesceProxy: apply && settings.restartMode == .app,
                   proxyOverride: settings) { result in
            if case .success = result {
                self.proxySettings = settings
                self.monitor.proxySettings = settings
            }
            completion(result)
        }
    }

    func saveRoutes(_ entries: [String], target: RouteListTarget,
                    completion: @escaping (Result<Void, Error>) -> Void) {
        let url = URL(fileURLWithPath: RouteRuleList.listPath(for: target, in: directory))
        let apply: Bool
        switch target {
        case .wifi: apply = model.splitActive && model.primaryPort != .wifi
        case .usb: apply = model.splitActive && model.primaryPort != .usb
        case .node: apply = model.splitActive && model.primaryPort != model.proxyPort
        }
        updateFile(at: url, data: RouteRuleList.listData(entries, for: target),
                   apply: apply, completion: completion)
    }

    private func updateFile(at url: URL, data: Data, apply: Bool,
                            quiesceProxy: Bool = false, proxyOverride: ProxySettings? = nil,
                            completion: @escaping (Result<Void, Error>) -> Void) {
        guard !model.isBusy else {
            completion(.failure(HelperError(message: "分流操作正在进行")))
            return
        }
        do {
            let original = try UserConfiguration.data(at: url)
            try UserConfiguration.write(data, to: url)
            guard apply else {
                refreshConfiguration()
                completion(.success(()))
                return
            }
            perform(.reroute, message: "正在应用路由变更…", reportFeedback: false,
                    quiesceProxy: quiesceProxy, proxyOverride: proxyOverride) { result in
                switch result {
                case .success:
                    completion(.success(()))
                case .failure(let error):
                    do {
                        try UserConfiguration.restore(original, replacing: data, at: url)
                        completion(.failure(error))
                    } catch let rollbackError {
                        completion(.failure(HelperError(message: "\(error.message)\n恢复配置失败：\(rollbackError.localizedDescription)")))
                    }
                }
            }
        } catch {
            completion(.failure(error))
        }
    }

    func perform(_ action: HelperAction, message: String, allowPrompt: Bool = true, reportFeedback: Bool = true,
                 quiesceProxy: Bool = false, proxyOverride: ProxySettings? = nil,
                 completion: ((Result<String, HelperError>) -> Void)? = nil) {
        guard !model.isBusy else { return }
        let priorState = model.state
        let activeProxySettings = proxyOverride ?? proxySettings
        model.state = .busy(message)
        model.inlineFeedback = nil
        monitor.invalidate()
        onUpdate?()

        let executeHelper = {
            self.helper.run(action, allowPrompt: allowPrompt) { result in
                let finish = { (finalResult: Result<String, HelperError>) in
                    self.model.state = priorState
                    switch finalResult {
                    case .success(let output):
                        if let status = HelperStatus(output) {
                            self.monitor.accept(status)
                        } else if action == .stop {
                            self.model.splitActive = false
                            self.model.state = .idle
                        }
                    case .failure(let error):
                        if reportFeedback { self.feedback(error.message, failed: true) }
                    }
                    completion?(finalResult)
                    self.refreshConfiguration()
                    self.monitor.refresh()
                }

                if quiesceProxy {
                    if case .success = result {
                        self.model.state = .busy("正在重启代理…")
                        self.onUpdate?()
                        ProxyManager.launch(activeProxySettings) { launchResult in
                            switch launchResult {
                            case .success:
                                DispatchQueue.global(qos: .userInitiated).async {
                                    let refreshed = self.helper.status()
                                    DispatchQueue.main.async {
                                        self.model.state = priorState
                                        if case .success(let freshStatus) = refreshed {
                                            self.monitor.accept(freshStatus)
                                        } else if case .success(let output) = result, let status = HelperStatus(output) {
                                            self.monitor.accept(status)
                                        }
                                        completion?(result)
                                        self.refreshConfiguration()
                                        self.monitor.refresh()
                                    }
                                }
                            case .failure(let launchError):
                                if reportFeedback { self.feedback(launchError.message, failed: true) }
                                finish(result)
                            }
                        }
                        return
                    }
                }
                finish(result)
            }
        }

        if quiesceProxy {
            // 切换路由前暂停代理，避免连接走错出口。
            ProxyManager.stop(activeProxySettings) { stopResult in
                switch stopResult {
                case .success:
                    executeHelper()
                case .failure(let stopError):
                    self.model.state = priorState
                    if reportFeedback { self.feedback(stopError.message, failed: true) }
                    completion?(.failure(stopError))
                    self.refreshConfiguration()
                }
            }
        } else {
            executeHelper()
        }
    }

    func quit() {
        guard !model.isBusy else { return }
        guard model.splitActive else { NSApp.terminate(nil); return }
        let alert = NSAlert()
        alert.messageText = "退出 NetFork？"
        alert.informativeText = "退出时将自动停止双网分流并恢复默认网络路由。"
        alert.addButton(withTitle: "退出")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            perform(.stop, message: "正在停止分流…") { result in
                if case .success = result { NSApp.terminate(nil) }
            }
        }
    }

    private func feedback(_ text: String, failed: Bool) {
        model.inlineFeedback = text
        model.inlineFeedbackIsError = failed
    }
}
