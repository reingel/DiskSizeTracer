import Foundation
import DiskSizeCore

enum ScanInterval: Int, CaseIterable, Identifiable {
    case hour1 = 1, hour6 = 6, hour12 = 12, day1 = 24, day2 = 48, week1 = 168

    var id: Int { rawValue }
    var seconds: TimeInterval { TimeInterval(rawValue) * 3600 }
    var label: String {
        switch self {
        case .hour1: "1시간"
        case .hour6: "6시간"
        case .hour12: "12시간"
        case .day1: "1일"
        case .day2: "2일"
        case .week1: "1주일"
        }
    }
}

/// UserDefaults 키와 기본값. 뷰에서는 같은 키로 @AppStorage를 쓴다.
enum SettingsKey {
    static let intervalHours = "intervalHours"
    static let maxDepth = "maxDepth"
    static let minSizeMB = "minSizeMB"
    static let keepCount = "keepCount"
    static let excludedPaths = "excludedPaths"

    static let defaultIntervalHours = ScanInterval.day1.rawValue
    static let defaultMaxDepth = 6
    static let defaultMinSizeMB = 10
    static let defaultKeepCount = 30
    static let defaultExcluded = ScanOptions.defaultExcluded.joined(separator: "\n")
}

struct AppSettings {
    var interval: ScanInterval
    var maxDepth: Int
    var minSizeMB: Int
    var keepCount: Int
    var excludedPaths: [String]

    static func load(_ d: UserDefaults = .standard) -> AppSettings {
        func int(_ key: String, _ def: Int) -> Int { d.object(forKey: key) == nil ? def : d.integer(forKey: key) }
        let excluded = (d.string(forKey: SettingsKey.excludedPaths) ?? SettingsKey.defaultExcluded)
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return AppSettings(
            interval: ScanInterval(rawValue: int(SettingsKey.intervalHours, SettingsKey.defaultIntervalHours)) ?? .day1,
            maxDepth: int(SettingsKey.maxDepth, SettingsKey.defaultMaxDepth),
            minSizeMB: int(SettingsKey.minSizeMB, SettingsKey.defaultMinSizeMB),
            keepCount: int(SettingsKey.keepCount, SettingsKey.defaultKeepCount),
            excludedPaths: excluded)
    }
}
