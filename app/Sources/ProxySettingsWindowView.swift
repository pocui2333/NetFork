import Cocoa
import SwiftUI
import UniformTypeIdentifiers

final class ProxySettingsEditorModel: ObservableObject {
    @Published var restartMode: ProxyRestartMode = .none
    @Published var proxyAppPath: String = ""
    @Published var proxyBundleId: String = ""
    @Published var proxyName: String = ""
    @Published var socksHost: String = "127.0.0.1"
    @Published var socksPortText: String = "8119"
    @Published var dnsPortText: String = "1277"
    @Published var logDir: String = ""
    @Published var nodeRoutesCount: Int = 0
    @Published var splitActive: Bool = false
    @Published var isBusy: Bool = false
    @Published var feedback: String?
    @Published var feedbackIsError: Bool = false

    func load(from settings: ProxySettings) {
        restartMode = settings.restartMode
        proxyAppPath = settings.proxyAppPath
        proxyBundleId = settings.proxyBundleId
        proxyName = settings.proxyName
        socksHost = settings.socksHost
        socksPortText = String(settings.socksPort)
        dnsPortText = String(settings.dnsPort)
        logDir = settings.logDir
    }

    func applyPreset(_ preset: ProxyPreset) {
        load(from: preset.defaults)
        feedback = "已填入「\(preset.title)」默认配置，点击保存后生效"
        feedbackIsError = false
    }

    func buildSettings() -> Result<ProxySettings, HelperError> {
        let host = socksHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ProxySettings.isValidSocksHost(host) else {
            return .failure(HelperError(message: "SOCKS5 地址需为 localhost 或有效 IPv4 地址"))
        }
        guard let socks = Int(socksPortText.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...65535).contains(socks) else {
            return .failure(HelperError(message: "SOCKS5 端口需为 1–65535 之间的整数"))
        }
        let rawDns = dnsPortText.trimmingCharacters(in: .whitespacesAndNewlines)
        let dns: Int
        if rawDns.isEmpty {
            dns = 0
        } else if let parsedDns = Int(rawDns), (0...65535).contains(parsedDns) {
            dns = parsedDns
        } else {
            return .failure(HelperError(message: "代理 DNS 端口需为 0–65535（0 表示关闭探测）"))
        }
        let bundleId = ProxySettings.sanitizeSingleLine(proxyBundleId)
        let appPath = ProxySettings.sanitizeSingleLine(proxyAppPath)
        if restartMode == .app && bundleId.isEmpty && appPath.isEmpty {
            return .failure(HelperError(message: "请选择代理应用，或改为「保持运行」"))
        }
        let name = ProxySettings.sanitizeSingleLine(proxyName)
        return .success(ProxySettings(
            restartMode: restartMode,
            proxyAppPath: appPath,
            proxyBundleId: bundleId,
            proxyName: name.isEmpty ? "自定义代理" : name,
            socksHost: host,
            socksPort: socks,
            dnsPort: dns,
            logDir: ProxySettings.sanitizeSingleLine(logDir)
        ))
    }
}

struct ProxySettingsWindowView: View {
    @ObservedObject var model: ProxySettingsEditorModel
    var onSave: (ProxySettings) -> Void
    var onOpenNodeList: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    presetSection
                    clientSection
                    portsSection
                    nodesSection
                }
                .padding(16)
            }
            Divider()
            footer
        }
        .disabled(model.isBusy)
        .frame(minWidth: 520, minHeight: 500)
        .background(Color(NSColor.windowBackgroundColor))
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.indigo)
                    .frame(width: 36, height: 36)
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("代理设置")
                    .font(.system(size: 15, weight: .semibold))
                Text("选择代理客户端，设置本地端口和代理节点。")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(14)
    }

    private var presetSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("快速预设")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.secondary)
            HStack(spacing: 8) {
                ForEach(ProxyPreset.allCases) { preset in
                    Button(preset.title) {
                        model.applyPreset(preset)
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private var clientSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("代理客户端与重启策略")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                Picker("开启分流或切换代理出口时", selection: $model.restartMode) {
                    ForEach(ProxyRestartMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)
                .font(.system(size: 12))

                Text(model.restartMode == .none
                     ? "新连接按新路由走，已有连接可能沿用旧出口。"
                     : "重启可能使 MonoCloud 变为 OFF，需要手动开启。")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.restartMode == .app {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.proxyName.isEmpty ? "未选择代理应用" : model.proxyName)
                                .font(.system(size: 12.5, weight: .medium))
                            Text(model.proxyBundleId.isEmpty ? (model.proxyAppPath.isEmpty ? "请选择 .app 文件" : model.proxyAppPath) : model.proxyBundleId)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button("选择应用…") { pickProxyApp() }
                            .controlSize(.small)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(NSColor.controlBackgroundColor)))
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
        }
    }

    private var portsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("本地端口与日志")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.secondary)

            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    Text("SOCKS5 地址")
                        .font(.system(size: 12))
                        .frame(width: 96, alignment: .leading)
                    TextField("127.0.0.1", text: $model.socksHost)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                    Text("端口")
                        .font(.system(size: 12))
                    TextField("8119", text: $model.socksPortText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(width: 80)
                }
                HStack(spacing: 10) {
                    Text("代理 DNS 端口")
                        .font(.system(size: 12))
                        .frame(width: 96, alignment: .leading)
                    TextField("0 表示关闭（MonoCloud 默认 1277）", text: $model.dnsPortText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                }
                HStack(spacing: 10) {
                    Text("代理日志目录")
                        .font(.system(size: 12))
                        .frame(width: 96, alignment: .leading)
                    TextField("可选，如 ~/Library/Logs/MonoProxy", text: $model.logDir)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
        }
    }

    private var nodesSection: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("代理节点名单")
                    .font(.system(size: 12.5, weight: .medium))
                Text("共 \(model.nodeRoutesCount) 项。两个出口不同时，节点仅通过代理出口连接。")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button("编辑节点名单…") { onOpenNodeList() }
                .controlSize(.small)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if let feedback = model.feedback {
                Text(feedback)
                    .font(.system(size: 11))
                    .foregroundColor(model.feedbackIsError ? .red : .green)
                    .lineLimit(2)
            } else {
                Text("Git 和 SSH 脚本将在下次连接时读取新的 SOCKS5 设置。")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button(model.splitActive ? "保存并应用" : "保存设置") {
                save()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func pickProxyApp() {
        let panel = NSOpenPanel()
        panel.title = "选择代理软件 (.app)"
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let info = ProxyManager.inspectAppBundle(at: url) else {
            model.feedback = "无法读取所选应用的 Bundle ID"
            model.feedbackIsError = true
            return
        }
        model.proxyAppPath = info.path
        model.proxyBundleId = info.bundleId
        model.proxyName = info.name
        model.feedback = "已选择 \(info.name)（\(info.bundleId)），点击保存后生效"
        model.feedbackIsError = false
    }

    private func save() {
        switch model.buildSettings() {
        case .success(let settings):
            onSave(settings)
        case .failure(let error):
            model.feedback = error.message
            model.feedbackIsError = true
        }
    }
}
