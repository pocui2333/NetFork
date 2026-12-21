import Cocoa
import SwiftUI

final class WindowCoordinator: NSObject, NSWindowDelegate {
    private enum WindowKind: Hashable { case routes, proxySettings, proxyOnly, log }
    private var windows: [WindowKind: NSWindow] = [:]
    private let controller: SplitController
    private let routeModel = RouteListEditorModel()
    private let proxySettingsModel = ProxySettingsEditorModel()
    private let proxyModel = ProxyOnlyEditorModel()
    private let logModel = LogViewerModel()
    private var logTimer: Timer?
    private var logRequest = 0
    private var logSignature = ""

    init(controller: SplitController) {
        self.controller = controller
    }

    static func activate() {
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func show<Content: View>(_ kind: WindowKind, title: String, width: CGFloat, height: CGFloat,
                                     content: () -> Content) {
        let window: NSWindow
        if let existing = windows[kind] {
            window = existing
        } else {
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
            window.contentViewController = NSHostingController(rootView: content())
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            windows[kind] = window
        }
        window.title = title
        Self.activate()
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
    }

    func synchronize() {
        let model = controller.model
        routeModel.isBusy = model.isBusy
        routeModel.splitActive = model.splitActive
        routeModel.primaryPort = model.primaryPort
        routeModel.proxyPort = model.proxyPort
        routeModel.protectedNetworks = controller.monitor.protectedNetworks
        proxySettingsModel.isBusy = model.isBusy
        proxySettingsModel.splitActive = model.splitActive
        proxySettingsModel.nodeRoutesCount = model.nodeRoutesCount
        proxyModel.isBusy = model.isBusy
        proxyModel.proxyRunning = model.proxyRunning
        logModel.canClear = !model.isBusy
        logModel.nativeUSB = model.usbInterface != Config.tetherInterface && !model.usbIp.isEmpty
            ? model.usbInterface : ""
    }

    func openRoutes(for target: RouteListTarget) {
        guard !controller.model.isBusy else { return }
        synchronize()
        routeModel.target = target
        routeModel.filePath = RouteRuleList.listPath(for: target, in: Config.stateDirectory)
        routeModel.newEntry = ""
        routeModel.feedback = nil
        do {
            try RouteRuleList.ensureInitialized(in: Config.stateDirectory)
            routeModel.entries = try RouteRuleList.loadEntries(for: target, in: Config.stateDirectory)
        } catch {
            routeModel.entries = []
            routeModel.feedback = error.localizedDescription
            routeModel.feedbackIsError = true
        }
        show(.routes, title: "NetFork · \(target.listTitle)", width: 540, height: 460) {
            RouteListWindowView(model: routeModel, onSaveAndApply: { [weak self] in self?.saveRoutes($0) },
                                onRevealInFinder: { [weak self] in self?.reveal(self?.routeModel.filePath) })
        }
    }

    private func saveRoutes(_ entries: [String]) {
        let target = routeModel.target
        let oldEntries = routeModel.entries
        if let invalid = entries.first(where: { !oldEntries.contains($0) &&
            RouteRuleList.classify($0, protecting: routeModel.protectedNetworks) == nil }) {
            routeModel.feedback = "无效或受保护的路由目标：\(invalid)"
            routeModel.feedbackIsError = true
            return
        }
        guard entries.count <= 256,
              entries.filter({ RouteRuleList.classify($0) == .domain }).count <= 64 else {
            routeModel.feedback = "每份名单最多支持 256 条规则和 64 个域名"
            routeModel.feedbackIsError = true
            return
        }
        controller.saveRoutes(entries, target: target) { result in
            guard self.routeModel.target == target else { return }
            switch result {
            case .success:
                self.routeModel.entries = entries
                self.routeModel.newEntry = ""
                self.routeModel.feedback = "名单已保存"
                self.routeModel.feedbackIsError = false
            case .failure(let error):
                self.routeModel.feedback = error.localizedDescription
                self.routeModel.feedbackIsError = true
            }
        }
    }

    func openProxySettings() {
        guard !controller.model.isBusy else { return }
        synchronize()
        proxySettingsModel.feedback = nil
        do {
            try RouteRuleList.ensureInitialized(in: Config.stateDirectory)
            proxySettingsModel.load(from: try ProxySettings.load(in: Config.stateDirectory))
        } catch {
            proxySettingsModel.load(from: controller.proxySettings)
            proxySettingsModel.feedback = error.localizedDescription
            proxySettingsModel.feedbackIsError = true
        }
        show(.proxySettings, title: "NetFork · 代理设置", width: 540, height: 540) {
            ProxySettingsWindowView(
                model: proxySettingsModel,
                onSave: { [weak self] in self?.saveProxySettings($0) },
                onOpenNodeList: { [weak self] in self?.openRoutes(for: .node) }
            )
        }
    }

    private func saveProxySettings(_ settings: ProxySettings) {
        controller.saveProxySettings(settings) { result in
            switch result {
            case .success:
                self.proxySettingsModel.feedback = self.controller.model.splitActive ? "设置已保存并应用" : "设置已保存"
                self.proxySettingsModel.feedbackIsError = false
            case .failure(let error):
                self.proxySettingsModel.feedback = error.localizedDescription
                self.proxySettingsModel.feedbackIsError = true
            }
        }
    }

    func openProxyOnly() {
        guard !controller.model.isBusy else { return }
        synchronize()
        proxyModel.filePath = Config.proxyOnlyListPath
        proxyModel.feedback = nil
        do {
            let text = try SplitController.proxyListPath.flatMap {
                try UserConfiguration.read(URL(fileURLWithPath: $0))
            } ?? ""
            proxyModel.groups = ProxyOnlyList.parse(text)
            if !proxyModel.groups.contains(where: { $0.title == proxyModel.targetGroup }) {
                proxyModel.targetGroup = proxyModel.groups.first?.title ?? ProxyOnlyList.ungroupedTitle
            }
        } catch {
            proxyModel.groups = []
            proxyModel.feedback = error.localizedDescription
            proxyModel.feedbackIsError = true
        }
        show(.proxyOnly, title: "NetFork · SSH 防直连名单", width: 560, height: 620) {
            ProxyOnlyWindowView(model: proxyModel, onChange: { [weak self] in self?.saveProxyOnly($0) ?? false },
                                onRevealInFinder: { [weak self] in self?.reveal(Config.proxyOnlyListPath) })
        }
    }

    private func saveProxyOnly(_ groups: [ProxyOnlyGroup]) -> Bool {
        guard !controller.model.isBusy else { return false }
        do {
            try ProxyOnlyList.save(groups, to: Config.proxyOnlyListPath)
            controller.refreshConfiguration()
            return true
        } catch {
            proxyModel.feedback = error.localizedDescription
            proxyModel.feedbackIsError = true
            return false
        }
    }

    private func reveal(_ path: String?) {
        guard let path, !path.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func openLog() {
        show(.log, title: "NetFork · 运行日志", width: 680, height: 440) {
            LogWindowView(model: logModel, onReload: { [weak self] in self?.reloadLog() },
                          onClearTetherLog: { [weak self] in self?.clearLog() },
                          onRevealInFinder: { [weak self] in self?.reveal(self?.logModel.currentFilePath) })
        }
        reloadLog()
        logTimer?.invalidate()
        logTimer = Timer.scheduledTimer(withTimeInterval: Config.logRefreshInterval, repeats: true) { [weak self] _ in
            guard let self, self.windows[.log]?.isVisible == true, self.logModel.autoRefresh else { return }
            self.reloadLog()
        }
    }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) == windows[.log] {
            logTimer?.invalidate()
            logTimer = nil
            logRequest += 1
        }
    }

    private static func logPath(for source: LogSource, proxySettings: ProxySettings) -> String {
        switch source {
        case .tetherkit:
            if FileManager.default.fileExists(atPath: Config.tetherLogPath) { return Config.tetherLogPath }
            return URL(fileURLWithPath: Config.stateDirectory).appendingPathComponent("tetherkit.log").path
        case .proxy:
            guard let directory = proxySettings.resolvedLogDirectory() else { return "" }
            let metadata = directory.appendingPathComponent("last-run.json")
            if let bytes = try? Data(contentsOf: metadata),
               let fields = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] {
                if let path = fields["log_path"] as? String, FileManager.default.fileExists(atPath: path) { return path }
                if let runID = fields["run_id"] as? String {
                    let runDirectory = directory.appendingPathComponent(runID)
                    if let names = try? FileManager.default.contentsOfDirectory(atPath: runDirectory.path),
                       let latest = names.filter({ $0.hasSuffix(".log") }).max() {
                        return runDirectory.appendingPathComponent(latest).path
                    }
                }
            }
            if let items = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]
            ) {
                let logs = items.filter { url in
                    let ext = url.pathExtension.lowercased()
                    return ext == "log" || ext == "txt"
                }
                if let latest = logs.max(by: { a, b in
                    let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    return da < db
                }) {
                    return latest.path
                }
            }
            return ""
        }
    }

    private func reloadLog() {
        logRequest += 1
        let request = logRequest
        let source = logModel.source
        let previousSignature = logSignature
        let activeProxySettings = controller.proxySettings
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let path = Self.logPath(for: source, proxySettings: activeProxySettings)
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            let size = (attributes?[.size] as? UInt64) ?? 0
            let signature = "\(source.rawValue)|\(path)|\(size)|\(attributes?[.modificationDate] ?? "-")"
            guard signature != previousSignature else { return }
            var truncated = false
            var entries: [LogEntry] = []
            var emptyHint = "暂无日志"
            if attributes?[.type] as? FileAttributeType == .typeRegular {
                do {
                    let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
                    defer { try? handle.close() }
                    truncated = size > Config.logTailBytes
                    if truncated { try handle.seek(toOffset: size - Config.logTailBytes) }
                    var text = String(decoding: try handle.read(upToCount: Int(Config.logTailBytes)) ?? Data(), as: UTF8.self)
                    if truncated, let newline = text.firstIndex(of: "\n") {
                        text = String(text[text.index(after: newline)...])
                    }
                    entries = LogParser.parse(text)
                } catch {
                    emptyHint = error.localizedDescription
                }
            }
            let snapshot = (entries: entries, truncated: truncated, emptyHint: emptyHint)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.logRequest == request, self.logModel.source == source else { return }
                self.logSignature = signature
                self.logModel.currentFilePath = path
                self.logModel.entries = snapshot.entries
                self.logModel.truncated = snapshot.truncated
                self.logModel.emptyHint = snapshot.emptyHint
            }
        }
    }

    private func clearLog() {
        guard !controller.model.isBusy else { return }
        let path = Self.logPath(for: .tetherkit, proxySettings: controller.proxySettings)
        if path == Config.tetherLogPath {
            controller.perform(.clearLog, message: "正在清空驱动日志…") { result in
                switch result {
                case .success: self.logSignature = ""; self.reloadLog()
                case .failure(let error): self.showLogError(error)
                }
            }
        } else {
            do {
                try "".write(toFile: path, atomically: true, encoding: .utf8)
                logSignature = ""
                reloadLog()
            } catch {
                showLogError(error)
            }
        }
    }

    private func showLogError(_ error: Error) {
        let alert = NSAlert(error: error)
        alert.runModal()
    }
}
