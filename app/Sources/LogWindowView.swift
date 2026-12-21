import Cocoa
import SwiftUI

struct LogWindowView: View {
    @ObservedObject var model: LogViewerModel
    var onReload: () -> Void
    var onClearTetherLog: () -> Void
    var onRevealInFinder: () -> Void

    @State private var search = ""
    @State private var onlyProblems = false
    @State private var showTrafficStats = false

    private var visibleEntries: [LogEntry] {
        let keyword = search.trimmingCharacters(in: .whitespaces).lowercased()
        return model.entries.filter { entry in
            if onlyProblems && entry.level != .warning && entry.level != .error { return false }
            if !showTrafficStats && entry.isTrafficStat { return false }
            if keyword.isEmpty { return true }
            return entry.message.lowercased().contains(keyword) || entry.module.lowercased().contains(keyword)
        }
    }

    private var problemCount: Int {
        model.entries.filter { $0.level == .warning || $0.level == .error }.count
    }

    var body: some View {
        let entries = visibleEntries
        VStack(spacing: 0) {
            toolbar
            Divider()
            filterBar
            if model.source == .tetherkit && !model.nativeUSB.isEmpty {
                Label("USB 正在使用系统网卡 \(model.nativeUSB)，无需安卓驱动。下方是历史日志。", systemImage: "info.circle")
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
            }
            Divider()
            if entries.isEmpty {
                emptyState
            } else {
                logList(entries)
            }
            Divider()
            footer(shown: entries.count)
        }
        .frame(minWidth: 640, minHeight: 400)
        .background(Color(NSColor.windowBackgroundColor))
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Picker("", selection: $model.source) {
                ForEach(LogSource.allCases) { source in
                    Text(source.rawValue).tag(source)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 240)
            .onChange(of: model.source) { _ in
                model.entries = []
                model.currentFilePath = ""
                model.truncated = false
                onReload()
            }

            Spacer()

            Toggle("自动刷新", isOn: $model.autoRefresh)
                .toggleStyle(.checkbox)
                .controlSize(.small)

            Button(action: onReload) {
                Image(systemName: "arrow.clockwise")
            }
            .help("立即刷新")

            if model.source == .tetherkit {
                Button(action: onClearTetherLog) {
                    Image(systemName: "trash")
                }
                .disabled(!model.canClear)
                .help("清空手机驱动日志")
            }

            Button(action: onRevealInFinder) {
                Image(systemName: "folder")
            }
            .help("在访达中显示")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var filterBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(.secondary)
                    .font(.system(size: 11))
                TextField("搜索内容或模块", text: $search)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.secondary.opacity(0.12)))
            .frame(maxWidth: 260)

            Toggle("只看警告与错误", isOn: $onlyProblems)
                .toggleStyle(.checkbox)
                .controlSize(.small)

            if model.source == .tetherkit {
                Toggle("显示流量统计行", isOn: $showTrafficStats)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
            }

            Spacer()

            if problemCount > 0 && (model.source != .tetherkit || model.nativeUSB.isEmpty) {
                Label("\(problemCount) 条警告或错误", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundColor(.orange)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: model.entries.isEmpty ? "doc.text" : "line.3.horizontal.decrease.circle")
                .font(.system(size: 28))
                .foregroundColor(.secondary.opacity(0.6))
            Text(model.entries.isEmpty ? model.emptyHint : "没有符合筛选条件的日志")
                .font(.system(size: 12.5))
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(NSColor.textBackgroundColor))
    }

    private func logList(_ entries: [LogEntry]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(entries) { entry in
                        LogRow(entry: entry)
                            .id(entry.id)
                    }
                }
                .padding(.vertical, 6)
            }
            .background(Color(NSColor.textBackgroundColor))
            .onAppear {
                if let last = entries.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
            .onChange(of: model.entries.count) { _ in
                if model.autoRefresh, let last = entries.last {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
    }

    private func footer(shown: Int) -> some View {
        HStack {
            Text(model.currentFilePath.isEmpty ? "暂无日志文件" : model.currentFilePath)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Text(model.truncated ? "显示 \(shown) 行 · 仅载入最近一段" : "显示 \(shown) / \(model.entries.count) 行")
                .font(.system(size: 10.5))
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

private struct LogRow: View {
    let entry: LogEntry

    private var levelColor: Color {
        switch entry.level {
        case .error: return .red
        case .warning: return .orange
        case .debug: return .secondary
        case .info: return .accentColor
        }
    }

    private var isProblem: Bool {
        entry.level == .warning || entry.level == .error
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(entry.time)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.secondary)
                .frame(width: 62, alignment: .leading)

            Group {
                if isProblem {
                    Text(entry.level.label)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(levelColor))
                } else {
                    Circle()
                        .fill(levelColor.opacity(0.55))
                        .frame(width: 5, height: 5)
                }
            }
            .frame(width: 30, alignment: .center)

            if !entry.module.isEmpty {
                Text(entry.module)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(.secondary)
                    .frame(width: 70, alignment: .leading)
                    .lineLimit(1)
            }

            Text(entry.message)
                .font(.system(size: 12))
                .foregroundColor(entry.isTrafficStat ? .secondary : .primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 3)
        .background(isProblem ? levelColor.opacity(0.08) : Color.clear)
    }
}
