import Cocoa
import SwiftUI

final class ProxyOnlyEditorModel: ObservableObject {
    @Published var groups: [ProxyOnlyGroup] = []
    @Published var proxyRunning: Bool = false
    @Published var filePath: String = ""
    @Published var newEntry: String = ""
    @Published var includeSubdomains: Bool = true
    @Published var targetGroup: String = ""
    @Published var isBusy = false
    @Published var feedback: String?
    @Published var feedbackIsError: Bool = false
}

struct ProxyOnlyWindowView: View {
    @ObservedObject var model: ProxyOnlyEditorModel
    var onChange: ([ProxyOnlyGroup]) -> Bool
    var onRevealInFinder: () -> Void

    private var total: Int { ProxyOnlyList.count(model.groups) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.groups.isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(model.groups) { group in
                            groupCard(group)
                        }
                    }
                    .padding(14)
                }
                .background(Color(NSColor.windowBackgroundColor))
            }
            Divider()
            addBar
            Divider()
            footer
        }
        .disabled(model.isBusy)
        .frame(minWidth: 520, minHeight: 460)
        .background(Color(NSColor.windowBackgroundColor))
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.indigo)
                    .frame(width: 36, height: 36)
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.white)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("SSH 防直连名单")
                    .font(.system(size: 15, weight: .semibold))
                Text("代理离线时，NetFork 的 Git 和 SSH 脚本会拦截对名单内目标的直连请求。")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                statusChip
                Text("\(total) 个目标 · \(model.groups.count) 组")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
        }
        .padding(14)
    }

    private var statusChip: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(model.proxyRunning ? Color.green : Color.orange)
                .frame(width: 7, height: 7)
            Text(model.proxyRunning ? "代理端口可用" : "代理端口未响应")
                .font(.system(size: 11, weight: .medium))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill((model.proxyRunning ? Color.green : Color.orange).opacity(0.14)))
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "list.bullet.rectangle")
                .font(.system(size: 28))
                .foregroundColor(.secondary.opacity(0.6))
            Text("暂无目标")
                .font(.system(size: 12.5))
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func groupCard(_ group: ProxyOnlyGroup) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(group.title)
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("\(displayItems(group).count) 个域名")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            ForEach(displayItems(group), id: \.domain) { item in
                Divider()
                    .padding(.leading, 12)
                    .opacity(0.5)
                ProxyOnlyRow(item: item) {
                    remove(item, from: group)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.secondary.opacity(0.10))
        )
    }

    private var addBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("输入域名或网址，如 example.com", text: $model.newEntry)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .onSubmit(add)

                Picker("", selection: $model.targetGroup) {
                    ForEach(model.groups) { group in
                        Text(group.title).tag(group.title)
                    }
                    Text(ProxyOnlyList.ungroupedTitle).tag(ProxyOnlyList.ungroupedTitle)
                }
                .labelsHidden()
                .frame(width: 150)

                Button("添加", action: add)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.newEntry.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack(spacing: 10) {
                Toggle("同时包含它的全部子域", isOn: $model.includeSubdomains)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                if let feedback = model.feedback {
                    Label(feedback, systemImage: model.feedbackIsError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(model.feedbackIsError ? .orange : .green)
                        .lineLimit(1)
                }
                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var footer: some View {
        HStack {
            Text(model.filePath)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Text("保存后对新连接生效")
                .font(.system(size: 10.5))
                .foregroundColor(.secondary)
            Button(action: onRevealInFinder) {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            .help("在访达中显示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func add() {
        let entry = ProxyOnlyList.normalize(model.newEntry)
        guard ProxyOnlyList.isValidEntry(entry) else {
            model.feedback = "域名格式无效。示例：example.com 或 *.example.com"
            model.feedbackIsError = true
            return
        }
        var wanted = [entry]
        if model.includeSubdomains && !entry.contains("*") && HostTarget.isDomain(entry) {
            wanted.append("*.\(entry)")
        }
        let existing = Set(model.groups.flatMap { $0.entries })
        let fresh = wanted.filter { !existing.contains($0) }
        guard !fresh.isEmpty else {
            model.feedback = "\(entry) 已在名单中"
            model.feedbackIsError = true
            return
        }

        var groups = model.groups
        let title = model.targetGroup.isEmpty ? ProxyOnlyList.ungroupedTitle : model.targetGroup
        if let index = groups.firstIndex(where: { $0.title == title }) {
            groups[index].entries.append(contentsOf: fresh)
        } else {
            groups.append(ProxyOnlyGroup(title: title, entries: fresh))
        }
        guard onChange(groups) else { return }
        model.groups = groups
        model.newEntry = ""
        model.feedback = "已添加 \(fresh.joined(separator: "、"))"
        model.feedbackIsError = false
    }

    // 合并显示域名及其通配子域。
    private func displayItems(_ group: ProxyOnlyGroup) -> [ProxyOnlyItem] {
        var items: [ProxyOnlyItem] = []
        for entry in group.entries {
            let isWildcard = entry.hasPrefix("*.")
            let domain = isWildcard ? String(entry.dropFirst(2)) : entry
            if let index = items.firstIndex(where: { $0.domain == domain }) {
                items[index].entries.append(entry)
            } else {
                items.append(ProxyOnlyItem(domain: domain, entries: [entry]))
            }
        }
        return items
    }

    private func remove(_ item: ProxyOnlyItem, from group: ProxyOnlyGroup) {
        var groups = model.groups
        guard let index = groups.firstIndex(where: { $0.id == group.id }) else { return }
        groups[index].entries.removeAll { item.entries.contains($0) }
        groups.removeAll { $0.entries.isEmpty }
        guard onChange(groups) else { return }
        model.groups = groups
        model.feedback = "已移除 \(item.domain)"
        model.feedbackIsError = false
    }
}

struct ProxyOnlyItem {
    let domain: String
    var entries: [String]

    var coversDomain: Bool { entries.contains(domain) }
    var coversSubdomains: Bool { entries.contains("*.\(domain)") }
}

private struct ProxyOnlyRow: View {
    let item: ProxyOnlyItem
    var onRemove: () -> Void

    @State private var isHovered = false

    private var scope: String {
        if item.coversDomain && item.coversSubdomains { return "含全部子域" }
        return item.coversSubdomains ? "仅子域" : "仅本域名"
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "globe")
                .font(.system(size: 11.5))
                .foregroundColor(.secondary)
                .frame(width: 16)
            Text(item.domain)
                .font(.system(size: 12.5, design: .monospaced))
                .textSelection(.enabled)
            Text(scope)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(item.coversSubdomains ? .indigo : .secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill((item.coversSubdomains ? Color.indigo : Color.secondary).opacity(0.14))
                )
            Spacer()
            Button(action: onRemove) {
                Image(systemName: "minus.circle.fill")
                    .foregroundColor(.red.opacity(0.85))
            }
            .buttonStyle(.borderless)
            .opacity(isHovered ? 1 : 0)
            .help("从名单移除")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}
