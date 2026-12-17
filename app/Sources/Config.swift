import Foundation

// 路径与脚本中的配置保持一致。
enum Config {
    static let wifiInterface = "en0"
    static let tetherInterface = "feth0"

    static let systemHelperPath = "/usr/local/libexec/netfork-helper.sh"
    static let tetherLogPath = "/var/log/netfork/tetherkit.log"
    static var proxyOnlyListPath: String {
        (NSHomeDirectory() as NSString).appendingPathComponent(".config/netfork/proxy-only.txt")
    }
    static var legacyProxyOnlyListPath: String {
        (NSHomeDirectory() as NSString).appendingPathComponent(".config/monosplit/proxy-only.txt")
    }
    static let bundledProxyOnlyList = "proxy-only"

    static var stateDirectory: String {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/NetFork").path
    }
    static var legacyStateDirectory: String {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/MonoSplit").path
    }

    static let policyFileName = "policy.conf"
    static let proxyConfigFileName = "proxy.conf"
    static let wifiRoutesFileName = "wifi-routes.txt"
    static let usbRoutesFileName = "usb-routes.txt"
    static let nodeRoutesFileName = "node-routes.txt"
    static let legacyExtraIpsFileName = "extra-ips.txt"

    static let fastPollInterval: TimeInterval = 2
    // 菜单收起时降低进程和路由的检查频率。
    static let slowProbeInterval: TimeInterval = 10
    static let logRefreshInterval: TimeInterval = 1.5
    static let logTailBytes: UInt64 = 128 * 1024
    static let trafficSaveInterval: TimeInterval = 30
}
