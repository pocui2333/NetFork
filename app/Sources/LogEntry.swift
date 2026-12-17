import Foundation

enum LogLevel: String {
    case debug, info, warning, error

    var label: String {
        switch self {
        case .debug: return "调试"
        case .info: return "信息"
        case .warning: return "警告"
        case .error: return "错误"
        }
    }
}

// 无法解析的日志保留原文。
struct LogEntry: Identifiable, Equatable {
    let id: Int
    var time: String = ""
    var level: LogLevel = .info
    var module: String = ""
    var message: String
    // 默认折叠周期性流量统计。
    var isTrafficStat = false
}

enum LogParser {
    private static let tether = try! NSRegularExpression(
        pattern: #"^(\w+)\s+(\d{2}:\d{2}:\d{2})\.\d+\s+\[([^\]]+)\]\s+\S+:\d+\s*(.*)$"#)
    private static let proxy = try! NSRegularExpression(
        pattern: #"^\[(\d+)\.\d+\]\[(\w+)\]\[([^\]]+)\](?:\[\d+\])?\s*(.*)$"#)

    static func parse(_ text: String) -> [LogEntry] {
        var entries: [LogEntry] = []
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let entry = parseLine(trimmed, id: entries.count)
            // 跳过仅含时间戳的分隔行。
            if !entry.message.isEmpty {
                entries.append(entry)
            }
        }
        return entries
    }

    static func parseLine(_ line: String, id: Int) -> LogEntry {
        let range = NSRange(line.startIndex..., in: line)
        if let match = tether.firstMatch(in: line, range: range) {
            let message = group(match, 4, in: line)
            return LogEntry(id: id, time: group(match, 2, in: line), level: level(group(match, 1, in: line)),
                            module: group(match, 3, in: line).trimmingCharacters(in: .whitespaces),
                            message: message, isTrafficStat: message.hasPrefix("RX ") && message.contains("pps"))
        }
        if let match = proxy.firstMatch(in: line, range: range) {
            return LogEntry(id: id, time: "+\(group(match, 1, in: line))s", level: level(group(match, 2, in: line)),
                            module: group(match, 3, in: line), message: group(match, 4, in: line))
        }
        return LogEntry(id: id, message: line)
    }

    private static func group(_ match: NSTextCheckingResult, _ index: Int, in line: String) -> String {
        guard let range = Range(match.range(at: index), in: line) else { return "" }
        return String(line[range])
    }

    private static func level(_ raw: String) -> LogLevel {
        switch raw.uppercased() {
        case "ERROR", "ERR", "FATAL", "CRIT": return .error
        case "WARN", "WARNING", "WRN": return .warning
        case "DEBUG", "DBG", "TRACE": return .debug
        default: return .info
        }
    }
}
