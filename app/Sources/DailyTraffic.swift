import Foundation

struct DayTraffic: Codable, Equatable {
    var date: String
    var wifiDown: UInt64 = 0
    var wifiUp: UInt64 = 0
    var tetherDown: UInt64 = 0
    var tetherUp: UInt64 = 0

    var wifiTotal: UInt64 { wifiDown &+ wifiUp }
    var tetherTotal: UInt64 { tetherDown &+ tetherUp }
}

// 按日保存流量，仅统计应用运行期间的增量。
final class DailyTrafficStore {
    private(set) var today: DayTraffic
    private var previousDaysMonthWifi: UInt64 = 0
    private var previousDaysMonthTether: UInt64 = 0
    private let directory: URL
    private var dirty = false
    private var lastSave = Date.distantPast
    private let saveInterval: TimeInterval

    var monthWifiTotal: UInt64 { previousDaysMonthWifi &+ today.wifiTotal }
    var monthTetherTotal: UInt64 { previousDaysMonthTether &+ today.tetherTotal }

    init(directory: URL, saveInterval: TimeInterval = 30, now: Date = Date()) {
        self.directory = directory
        self.saveInterval = saveInterval
        let day = DailyTrafficStore.dayKey(now)
        self.today = DailyTrafficStore.load(directory: directory, date: day)
        let monthTotals = DailyTrafficStore.loadOtherDaysInMonth(directory: directory, excludingDay: day)
        self.previousDaysMonthWifi = monthTotals.wifi
        self.previousDaysMonthTether = monthTotals.tether
    }

    static func dayKey(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func fileURL(directory: URL, date: String) -> URL {
        directory.appendingPathComponent("\(date).json")
    }

    private static func load(directory: URL, date: String) -> DayTraffic {
        if let data = try? Data(contentsOf: fileURL(directory: directory, date: date)),
           let saved = try? JSONDecoder().decode(DayTraffic.self, from: data), saved.date == date {
            return saved
        }
        return DayTraffic(date: date)
    }

    private static func loadOtherDaysInMonth(directory: URL, excludingDay dayKey: String) -> (wifi: UInt64, tether: UInt64) {
        let monthPrefix = String(dayKey.prefix(7)) // yyyy-MM
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return (0, 0)
        }
        var wifi: UInt64 = 0
        var tether: UInt64 = 0
        for name in files where name.hasPrefix(monthPrefix) && name.hasSuffix(".json") {
            let date = String(name.dropLast(5))
            guard date != dayKey else { continue }
            let record = load(directory: directory, date: date)
            wifi &+= record.wifiTotal
            tether &+= record.tetherTotal
        }
        return (wifi, tether)
    }

    func add(wifiDown: UInt64, wifiUp: UInt64, tetherDown: UInt64, tetherUp: UInt64, now: Date = Date()) {
        let key = DailyTrafficStore.dayKey(now)
        if key != today.date {
            save()
            today = DailyTrafficStore.load(directory: directory, date: key)
            let monthTotals = DailyTrafficStore.loadOtherDaysInMonth(directory: directory, excludingDay: key)
            previousDaysMonthWifi = monthTotals.wifi
            previousDaysMonthTether = monthTotals.tether
        }
        if wifiDown | wifiUp | tetherDown | tetherUp != 0 {
            today.wifiDown &+= wifiDown
            today.wifiUp &+= wifiUp
            today.tetherDown &+= tetherDown
            today.tetherUp &+= tetherUp
            dirty = true
        }
        if dirty && now.timeIntervalSince(lastSave) >= saveInterval {
            save(now: now)
        }
    }

    func save(now: Date = Date()) {
        guard dirty else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(today)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: DailyTrafficStore.fileURL(directory: directory, date: today.date), options: .atomic)
            dirty = false
            lastSave = now
        } catch {
            NSLog("NetFork traffic save failed: %@", error.localizedDescription)
            lastSave = now
        }
    }
}
