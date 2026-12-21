import Cocoa
import SwiftUI

struct MenuPopoverView: View {
    @ObservedObject var model: SplitStatusModel
    var onToggle: (Bool) -> Void
    var onReconnect: () -> Void
    var onChangePolicy: (NetworkPort, NetworkPort) -> Void
    var onEditRouteList: (RouteListTarget) -> Void
    var onEditProxySettings: () -> Void
    var onEditProxyOnly: () -> Void
    var onOpenLog: () -> Void
    var onQuit: () -> Void

    private var isBusy: Bool {
        if case .busy = model.state { return true }
        return false
    }

    private var switchBinding: Binding<Bool> {
        Binding(
            get: { model.splitActive },
            set: { newVal in
                guard !isBusy else { return }
                onToggle(newVal)
            }
        )
    }

    private var primaryBinding: Binding<NetworkPort> {
        Binding(
            get: { model.primaryPort },
            set: { newVal in
                guard !isBusy, newVal != model.primaryPort else { return }
                onChangePolicy(newVal, model.proxyPort)
            }
        )
    }

    private var proxyBinding: Binding<NetworkPort> {
        Binding(
            get: { model.proxyPort },
            set: { newVal in
                guard !isBusy, newVal != model.proxyPort else { return }
                onChangePolicy(model.primaryPort, newVal)
            }
        )
    }

    private var statusSubtitle: String {
        switch model.state {
        case .busy(let msg): return msg
        case .active:
            return "默认 \(model.primaryPort.shortLabel) · 代理 \(model.proxyPort.shortLabel)"
        case .routeWarning(let reason), .waiting(let reason):
            return reason
        case .idle: return "分流未开启"
        }
    }

    private func roleTag(for port: NetworkPort) -> (text: String?, warning: Bool) {
        let ip = port == .wifi ? model.wifiIp : model.usbIp
        if ip.hasPrefix("169.254.") { return ("等待分配 IP", false) }
        if case .waiting = model.state { return (nil, false) }
        let isIpEmpty = (port == .wifi) ? model.wifiIp.isEmpty : model.usbIp.isEmpty
        if isIpEmpty { return (nil, false) }
        if !model.splitActive {
            if port == .wifi, !model.defaultIf.isEmpty, model.defaultIf != model.wifiInterface {
                return ("默认：\(model.defaultIf)", true)
            }
            return (port == .usb ? "已连接" : nil, false)
        }

        let isPrimary = (model.primaryPort == port)
        let isProxy = (model.proxyPort == port)
        let iface = (port == .wifi) ? model.wifiInterface : model.usbInterface

        if isPrimary && !model.defaultIf.isEmpty && model.defaultIf != iface {
            return ("默认路由异常(\(model.defaultIf))", true)
        }
        if isProxy && !model.nodeIf.isEmpty && model.nodeIf != iface {
            return ("代理路由异常(\(model.nodeIf))", true)
        }

        switch (isPrimary, isProxy) {
        case (true, true):   return ("默认与代理", false)
        case (true, false):  return ("默认出口", false)
        case (false, true):  return ("代理出口", false)
        case (false, false): return ("名单出口", false)
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            NetForkCard(padding: 0) {
                HStack(spacing: 10) {
                    NetForkLogoBadge(size: 30)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("NetFork")
                                .font(.system(size: 13.5, weight: .semibold))
                            statusDot
                        }
                        HStack(spacing: 5) {
                            if isBusy {
                                ProgressView()
                                    .scaleEffect(0.55)
                                    .frame(width: 11, height: 11)
                            }
                            Text(statusSubtitle)
                                .font(.system(size: 11))
                                .foregroundColor(model.state.isWarning ? .orange : .secondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer()

                    CapsuleSwitch(
                        isOn: switchBinding,
                        onColor: Color(red: 0.14, green: 0.62, blue: 0.94),
                        disabled: isBusy
                    )
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
            }

            let wifiRole = roleTag(for: .wifi)
            let usbRole = roleTag(for: .usb)
            NetForkCard(padding: 4) {
                channelRow(
                    icon: "wifi",
                    active: !model.wifiIp.isEmpty,
                    accentColor: Color(red: 0.22, green: 0.68, blue: 0.96),
                    title: "Wi-Fi",
                    interfaceName: model.wifiInterface,
                    ip: model.wifiIp.isEmpty ? "未连接" : model.wifiIp,
                    trafficText: model.wifiIp.isEmpty
                        ? (model.wifiMonthBytes > 0 ? "今日 \(formatBytes(model.wifiTodayBytes)) · 本月 \(formatBytes(model.wifiMonthBytes))" : nil)
                        : "今日 \(formatBytes(model.wifiTodayBytes)) · ↓\(formatSpeed(model.wifiDownSpeed)) ↑\(formatSpeed(model.wifiUpSpeed))\n本月累计 \(formatBytes(model.wifiMonthBytes))",
                    roleTag: wifiRole.text,
                    warning: wifiRole.warning
                )

                Divider()
                    .padding(.leading, 44)
                    .opacity(0.45)

                channelRow(
                    icon: "cable.connector",
                    active: !model.usbIp.isEmpty,
                    accentColor: Color(red: 0.16, green: 0.76, blue: 0.54),
                    title: "USB",
                    interfaceName: model.usbInterface,
                    ip: model.usbIp.isEmpty ? "未连接" : model.usbIp,
                    trafficText: model.usbIp.isEmpty
                        ? (model.usbMonthBytes > 0 ? "今日 \(formatBytes(model.usbTodayBytes)) · 本月 \(formatBytes(model.usbMonthBytes))" : nil)
                        : "今日 \(formatBytes(model.usbTodayBytes)) · ↓\(formatSpeed(model.usbDownSpeed)) ↑\(formatSpeed(model.usbUpSpeed))\n本月累计 \(formatBytes(model.usbMonthBytes))",
                    roleTag: usbRole.text,
                    warning: usbRole.warning
                )
            }

            NetForkCard(padding: 0) {
                VStack(spacing: 7) {
                    HStack(spacing: 8) {
                        Text("默认出口")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.secondary)
                        Spacer()
                        Picker("", selection: primaryBinding) {
                            Text("Wi-Fi").tag(NetworkPort.wifi)
                            Text("USB").tag(NetworkPort.usb)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 168)
                        .disabled(isBusy)
                    }

                    Divider()
                        .opacity(0.4)

                    HStack(spacing: 8) {
                        Text("代理出口")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.secondary)
                        Spacer()
                        Picker("", selection: proxyBinding) {
                            Text("Wi-Fi").tag(NetworkPort.wifi)
                            Text("USB").tag(NetworkPort.usb)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 168)
                        .disabled(isBusy)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }

            if let msg = model.inlineFeedback {
                HStack(spacing: 6) {
                    Image(systemName: model.inlineFeedbackIsError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 11))
                    Text(msg)
                        .font(.system(size: 11))
                        .lineLimit(2)
                    Spacer()
                }
                .foregroundColor(model.inlineFeedbackIsError ? .orange : .green)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill((model.inlineFeedbackIsError ? Color.orange : Color.green).opacity(0.12))
                )
            }

            NetForkCard(padding: 4) {
                VStack(spacing: 1) {
                    if model.splitActive {
                        ControlCenterRow(disabled: isBusy, action: onReconnect) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 12))
                                .frame(width: 18)
                                .foregroundColor(.primary)
                            Text("刷新路由")
                                .font(.system(size: 12.5))
                            Spacer()
                        }
                    }

                    ControlCenterRow(disabled: isBusy, action: { onEditRouteList(.wifi) }) {
                        Image(systemName: "wifi")
                            .font(.system(size: 12))
                            .frame(width: 18)
                            .foregroundColor(Color(red: 0.22, green: 0.68, blue: 0.96))
                        Text("Wi-Fi 名单")
                            .font(.system(size: 12.5))
                        Spacer()
                        routeCountBadge(count: model.wifiRoutesCount, active: model.primaryPort == .usb)
                    }

                    ControlCenterRow(disabled: isBusy, action: { onEditRouteList(.usb) }) {
                        Image(systemName: "cable.connector")
                            .font(.system(size: 12))
                            .frame(width: 18)
                            .foregroundColor(Color(red: 0.16, green: 0.76, blue: 0.54))
                        Text("USB 名单")
                            .font(.system(size: 12.5))
                        Spacer()
                        routeCountBadge(count: model.usbRoutesCount, active: model.primaryPort == .wifi)
                    }

                    ControlCenterRow(disabled: isBusy, action: { onEditRouteList(.node) }) {
                        Image(systemName: "network")
                            .font(.system(size: 12))
                            .frame(width: 18)
                            .foregroundColor(.indigo)
                        Text("代理节点名单")
                            .font(.system(size: 12.5))
                        Spacer()
                        routeCountBadge(count: model.nodeRoutesCount, active: model.primaryPort != model.proxyPort)
                    }

                    Divider()
                        .padding(.vertical, 3)
                        .opacity(0.45)

                    ControlCenterRow(disabled: isBusy, action: onEditProxySettings) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 12))
                            .frame(width: 18)
                            .foregroundColor(.secondary)
                        Text("代理设置")
                            .font(.system(size: 12.5))
                        Spacer()
                        HStack(spacing: 4) {
                            Text(model.proxyName)
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(.secondary.opacity(0.7))
                        }
                    }

                    ControlCenterRow(disabled: isBusy, action: onEditProxyOnly) {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 12))
                            .frame(width: 18)
                            .foregroundColor(.secondary)
                        Text("SSH 防直连名单")
                            .font(.system(size: 12.5))
                        Spacer()
                        if model.proxyOnlyCount > 0 {
                            Text("\(model.proxyOnlyCount) 项")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                    }

                    ControlCenterRow(action: onOpenLog) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 12))
                            .frame(width: 18)
                            .foregroundColor(.secondary)
                        Text("查看运行日志")
                            .font(.system(size: 12.5))
                        Spacer()
                    }

                    Divider()
                        .padding(.vertical, 3)
                        .opacity(0.45)

                    ControlCenterRow(disabled: isBusy, action: onQuit) {
                        Image(systemName: "power")
                            .font(.system(size: 12))
                            .frame(width: 18)
                            .foregroundColor(.secondary)
                        Text("退出 NetFork")
                            .font(.system(size: 12.5))
                        Spacer()
                        Text("⌘Q")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
        .padding(10)
        .frame(width: 318)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var statusDot: some View {
        let color: Color
        switch model.state {
        case .active: color = Color(red: 0.16, green: 0.76, blue: 0.54)
        case .routeWarning: color = .orange
        case .busy, .waiting: color = Color(red: 0.22, green: 0.68, blue: 0.96)
        case .idle: color = Color.secondary.opacity(0.45)
        }
        return Circle()
            .fill(color)
            .frame(width: 6.5, height: 6.5)
    }

    private func routeCountBadge(count: Int, active: Bool) -> some View {
        let suffix = active && model.splitActive ? " · 生效" : " · 备用"
        return Text("\(count) 项\(suffix)")
            .font(.system(size: 11))
            .foregroundColor(active ? .primary : .secondary)
    }

    private func formatBytes(_ bytes: UInt64) -> String {
        let b = Double(bytes)
        if b < 1024 { return "\(bytes) B" }
        if b < 1024 * 1024 { return String(format: "%.1f KB", b / 1024) }
        if b < 1024 * 1024 * 1024 { return String(format: "%.1f MB", b / (1024 * 1024)) }
        return String(format: "%.2f GB", b / (1024 * 1024 * 1024))
    }

    private func formatSpeed(_ bytesPerSec: Double) -> String {
        if bytesPerSec < 1024 { return String(format: "%.0fB/s", bytesPerSec) }
        if bytesPerSec < 1024 * 1024 { return String(format: "%.0fK/s", bytesPerSec / 1024) }
        return String(format: "%.1fM/s", bytesPerSec / (1024 * 1024))
    }

    private func channelRow(
        icon: String,
        active: Bool,
        accentColor: Color,
        title: String,
        interfaceName: String,
        ip: String,
        trafficText: String?,
        roleTag: String?,
        warning: Bool
    ) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(active ? accentColor.opacity(0.16) : Color.secondary.opacity(0.12))
                    .frame(width: 28, height: 28)
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(active ? accentColor : .secondary)
            }

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(interfaceName)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                    Spacer()
                    if let roleTag = roleTag {
                        Text(roleTag)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(warning ? .orange : accentColor)
                    }
                }
                Text(ip)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                if let trafficText = trafficText {
                    Text(trafficText)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
    }
}
