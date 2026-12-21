import Foundation
import SwiftUI

enum NetworkPort: String, CaseIterable, Identifiable {
    case wifi
    case usb
    var id: String { rawValue }
    var shortLabel: String { self == .wifi ? "Wi-Fi" : "USB" }
}

struct RoutingPolicy: Equatable {
    var primaryPort: NetworkPort = .wifi
    var proxyPort: NetworkPort = .usb
}

enum SplitState: Equatable {
    case idle
    case busy(String)
    case active
    case waiting(String)
    case routeWarning(String)

    var isWarning: Bool {
        if case .routeWarning = self { return true }
        return false
    }
}

enum RouteListTarget: String, Hashable {
    case wifi
    case usb
    case node

    var shortLabel: String {
        switch self {
        case .wifi: return "Wi-Fi"
        case .usb: return "USB"
        case .node: return "代理节点"
        }
    }

    var listTitle: String {
        self == .node ? "代理节点名单" : "\(shortLabel) 名单"
    }

    var port: NetworkPort? {
        switch self {
        case .wifi: return .wifi
        case .usb: return .usb
        case .node: return nil
        }
    }
}

struct HelperError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum LogSource: String, CaseIterable, Identifiable {
    case tetherkit = "安卓驱动日志"
    case proxy = "代理日志"
    var id: String { rawValue }
}

final class SplitStatusModel: ObservableObject {
    @Published var state: SplitState = .idle
    var isBusy: Bool {
        if case .busy = state { return true }
        return false
    }

    @Published var wifiInterface = Config.wifiInterface
    @Published var wifiIp: String = ""
    @Published var usbIp: String = ""
    @Published var defaultIf: String = ""
    @Published var nodeIf: String = ""
    @Published var splitActive: Bool = false
    @Published var usbInterface: String = Config.tetherInterface
    @Published var primaryPort: NetworkPort = .wifi
    @Published var proxyPort: NetworkPort = .usb
    @Published var wifiRoutesCount: Int = 0
    @Published var usbRoutesCount: Int = 0
    @Published var nodeRoutesCount: Int = 0
    @Published var inlineFeedback: String? = nil
    @Published var inlineFeedbackIsError: Bool = false
    @Published var proxyRunning: Bool = false
    @Published var proxyName: String = "MonoProxyMac"
    @Published var socksPort: Int = 8119
    @Published var proxyOnlyCount: Int = 0
    @Published var wifiTodayBytes: UInt64 = 0
    @Published var wifiMonthBytes: UInt64 = 0
    @Published var wifiDownSpeed: Double = 0
    @Published var wifiUpSpeed: Double = 0
    @Published var usbTodayBytes: UInt64 = 0
    @Published var usbMonthBytes: UInt64 = 0
    @Published var usbDownSpeed: Double = 0
    @Published var usbUpSpeed: Double = 0
}

final class LogViewerModel: ObservableObject {
    @Published var source: LogSource = .tetherkit
    @Published var entries: [LogEntry] = []
    @Published var truncated: Bool = false
    @Published var emptyHint: String = "暂无日志"
    @Published var autoRefresh: Bool = true
    @Published var canClear = true
    @Published var nativeUSB = ""
    @Published var currentFilePath: String = ""
}
