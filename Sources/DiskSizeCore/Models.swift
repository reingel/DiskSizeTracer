import Foundation

/// 스냅샷에 기록되는 폴더 하나.
public struct FolderEntry: Sendable, Hashable {
    public var path: String
    /// 하위 전체를 포함한 할당 크기(bytes)
    public var size: Int64
    /// 하위 전체 파일 수
    public var fileCount: Int64
    /// 스캔 루트 기준 깊이(루트 = 0)
    public var depth: Int
    /// 폴더 생성 시각(Unix time)
    public var birthtime: Double

    public init(path: String, size: Int64, fileCount: Int64, depth: Int, birthtime: Double) {
        self.path = path
        self.size = size
        self.fileCount = fileCount
        self.depth = depth
        self.birthtime = birthtime
    }
}

public struct Snapshot: Sendable, Hashable, Identifiable {
    public var id: Int64
    public var takenAt: Date
    public var duration: TimeInterval
    public var totalSize: Int64
    public var skipped: Int
    /// nil = 전체 스캔, 경로 = 그 폴더만 다시 스캔한 부분 스냅샷
    public var scope: String?

    public var isPartial: Bool { scope != nil }

    public init(id: Int64, takenAt: Date, duration: TimeInterval, totalSize: Int64, skipped: Int,
                scope: String? = nil) {
        self.id = id
        self.takenAt = takenAt
        self.duration = duration
        self.totalSize = totalSize
        self.skipped = skipped
        self.scope = scope
    }
}

public enum Paths {
    /// "/a/b" → "/a", "/a" → "/", "/" → nil
    public static func parent(of path: String) -> String? {
        guard path != "/" else { return nil }
        guard let idx = path.lastIndex(of: "/") else { return nil }
        if idx == path.startIndex { return "/" }
        return String(path[..<idx])
    }

    public static func join(_ base: String, _ name: String) -> String {
        base.hasSuffix("/") ? base + name : base + "/" + name
    }

    public static func name(of path: String) -> String {
        guard path != "/" else { return "/" }
        return String(path.split(separator: "/").last ?? Substring(path))
    }

    /// path가 prefix 자신이거나 그 하위인지
    public static func isUnder(_ path: String, _ prefix: String) -> Bool {
        if prefix == "/" { return true }
        return path == prefix || path.hasPrefix(prefix + "/")
    }
}
