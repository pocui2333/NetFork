import Cocoa
import SwiftUI

final class RouteListEditorModel: ObservableObject {
    @Published var target: RouteListTarget = .usb
    @Published var primaryPort: NetworkPort = .wifi
    @Published var proxyPort: NetworkPort = .usb
    @Published var splitActive: Bool = false
    @Published var entries: [String] = []
    @Published var filePath: String = ""
    @Published var newEntry: String = ""
    @Published var isBusy = false
    var protectedNetworks: [IPv4Network] = []
    @Published var feedback: String?
    @Published var feedbackIsError: Bool = false
}

struct RouteListWindowView: View {
    @ObservedObject var model: RouteListEditorModel
    var onSaveAndApply: ([String]) -> Void
    var onRevealInFinder: () -> Void

    private var isActiveWhitelist: Bool {
        switch model.target {
        case .wifi: return model.primaryPort != .wifi
        case .usb: return model.primaryPort != .usb
        case .node: return model.primaryPort != model.proxyPort
        }
    }

    private var accentColor: Color {
        switch model.target {
        case .wifi: return .blue
        case .usb: return .green
        case .node: return .indigo
        }
    }

    private var headerIcon: String {
        switch model.target {
        case .wifi: return "wifi"
        case .usb: return "cable.connector"
        case .node: return "shield.lefthalf.filled"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.entries.isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(model.entries.enumerated()), id: \.offset) { idx, item in
                            if idx > 0 {
                                Divider().padding(.leading, 12).opacity(0.5)
                            }
                            entryRow(item)
                        }
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(NSColor.controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.primary.opacity(0.06), lineWidth: 1)
                    )
                    .padding(14)
                }
            }
            Divider()
            addBar
            Divider()
            footer
        }
        .disabled(model.isBusy)
        .frame(minWidth: 500, minHeight: 420)
        .background(Color(NSColor.windowBackgroundColor))
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(accentColor)
                    .frame(width: 36, height: 36)
                Image(systemName: headerIcon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(model.target.listTitle)
                    .font(.system(size: 15, weight: .semibold))
                Text(subtitleText)
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                statusBadge
                Text("\(model.entries.count) 项")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
        }
        .padding(14)
    }

    private var subtitleText: String {
        switch model.target {
        case .usb:
            return "默认出口为 Wi-Fi 时，名单中的目标通过 USB 访问。"
        case .wifi:
            return "默认出口为 USB 时，名单中的目标通过 Wi-Fi 访问。"
        case .node:
            return "两个出口不同时，名单中的节点只能通过代理出口（\(model.proxyPort.shortLabel)）连接。"
        }
    }

    private var statusBadge: some View {
        let active = model.splitActive && isActiveWhitelist
        let text: String
        let color: Color
        if !isActiveWhitelist {
            text = model.target == .node ? "两个出口相同，节点名单暂不生效" : "当前为默认出口，名单暂不生效"
            color = .secondary
        } else if active {
            text = "生效中"
            color = accentColor
        } else {
            text = "开启分流后生效"
            color = .orange
        }
        return HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.system(size: 11, weight: .medium))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(color.opacity(0.14)))
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "list.bullet")
                .font(.system(size: 26))
                .foregroundColor(.secondary.opacity(0.6))
            Text(model.target == .node
                 ? "添加代理服务器的 IPv4 地址、网段或域名"
                 : "添加需要通过 \(model.target.shortLabel) 访问的目标")
                .font(.system(size: 12.5))
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func entryRow(_ item: String) -> some View {
        let kind = RouteRuleList.classify(item)?.rawValue ?? "目标"
        return HStack(spacing: 8) {
            Text(item)
                .font(.system(size: 12.5, design: .monospaced))
            Text(kind)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(accentColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(Capsule().fill(accentColor.opacity(0.14)))
            Spacer()
            Button {
                removeEntry(item)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .help("从名单删除")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var addBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("IPv4 地址、网段或域名，如 192.0.2.0/24、example.com", text: $model.newEntry)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .onSubmit { addEntry() }
                Button("添加并应用") {
                    addEntry()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(model.newEntry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let feedback = model.feedback {
                Text(feedback)
                    .font(.system(size: 11))
                    .foregroundColor(model.feedbackIsError ? .red : .green)
            } else {
                Text("粘贴网址可自动提取域名。分流开启时，保存后会立即刷新路由。")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
        }
        .padding(12)
    }

    private var footer: some View {
        HStack {
            Text(model.filePath)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button("在访达中显示") {
                onRevealInFinder()
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func addEntry() {
        let rawTokens = model.newEntry
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;")))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !rawTokens.isEmpty else { return }

        var updated = model.entries
        var added = 0
        for token in rawTokens {
            let normalized = RouteRuleList.normalize(token)
            guard RouteRuleList.classify(normalized, protecting: model.protectedNetworks) != nil else {
                model.feedback = "无法添加「\(token)」。目标格式无效，或与网关、本机地址、直连网段重叠。"
                model.feedbackIsError = true
                return
            }
            if !updated.contains(normalized) {
                updated.append(normalized)
                added += 1
            }
        }
        guard added > 0 else {
            model.feedback = "目标已在名单中"
            model.feedbackIsError = true
            return
        }
        onSaveAndApply(updated)
    }

    private func removeEntry(_ target: String) {
        let updated = model.entries.filter { $0 != target }
        onSaveAndApply(updated)
    }
}
