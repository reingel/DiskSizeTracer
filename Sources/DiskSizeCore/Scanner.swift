import Foundation
import Darwin

public struct ScanOptions: Sendable {
    public var root: String
    public var maxDepth: Int
    public var minSize: Int64
    public var excludedPaths: [String]
    /// 직전 스냅샷에 있던 경로. 크기와 무관하게 기록해서 "작아짐"이 "삭제"로 보이지 않게 한다.
    public var stickyPaths: Set<String>
    /// root 자체의 깊이. 하위 폴더만 다시 스캔할 때 전체 트리 기준 깊이를 유지한다.
    public var rootDepth: Int

    public static let defaultExcluded = [
        "/System/Volumes", "/Volumes", "/dev", "/home", "/net",
        "/private/var/vm", "/.Spotlight-V100", "/.fseventsd",
        // macOS 가상 경로(루트를 다시 가리킴)
        "/.nofollow", "/.resolve", "/.vol",
    ]

    public init(root: String = "/",
                maxDepth: Int = 6,
                minSize: Int64 = 10 * 1024 * 1024,
                excludedPaths: [String] = ScanOptions.defaultExcluded,
                stickyPaths: Set<String> = [],
                rootDepth: Int = 0) {
        self.root = root
        self.maxDepth = maxDepth
        self.minSize = minSize
        self.excludedPaths = excludedPaths
        self.stickyPaths = stickyPaths
        self.rootDepth = rootDepth
    }
}

public struct ScanResult: Sendable {
    public var entries: [FolderEntry]
    public var totalSize: Int64
    public var fileCount: Int64
    public var skipped: Int
    public var duration: TimeInterval

    public init(entries: [FolderEntry], totalSize: Int64, fileCount: Int64, skipped: Int, duration: TimeInterval) {
        self.entries = entries
        self.totalSize = totalSize
        self.fileCount = fileCount
        self.skipped = skipped
        self.duration = duration
    }
}

/// 스캔한 항목 수를 여러 태스크에서 누적한다.
public final class ScanProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var _count: Int64 = 0
    public init() {}
    public var count: Int64 { lock.withLock { _count } }
    func add(_ n: Int64) { lock.withLock { _count += n } }
}

public enum ScanError: Error {
    case cannotOpenRoot(String)
}

/// 블로킹 파일시스템 작업을 GCD 스레드에서 돌리고, 태스크가 취소되면 작업이 끝나길 기다리지 않고 즉시 반환한다.
/// (클라우드 폴더처럼 시스템 콜 안에서 멈춘 경우에도 취소가 바로 반영되도록)
final class BlockingWork<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var _cancelled = false
    private var finished = false

    var isCancelled: Bool { lock.withLock { _cancelled } }

    func cancel() {
        let c: CheckedContinuation<T, Error>? = lock.withLock {
            _cancelled = true
            guard !finished else { return nil }
            finished = true
            defer { continuation = nil }
            return continuation
        }
        c?.resume(throwing: CancellationError())
    }

    func start(_ c: CheckedContinuation<T, Error>, _ work: @escaping @Sendable (BlockingWork<T>) throws -> T) {
        let alreadyCancelled: Bool = lock.withLock {
            if _cancelled { finished = true; return true }
            continuation = c
            return false
        }
        if alreadyCancelled { c.resume(throwing: CancellationError()); return }
        DispatchQueue.global(qos: .utility).async {
            let r = Result { try work(self) }
            let c: CheckedContinuation<T, Error>? = self.lock.withLock {
                guard !self.finished else { return nil }
                self.finished = true
                defer { self.continuation = nil }
                return self.continuation
            }
            c?.resume(with: r)
        }
    }

    static func run(_ work: @escaping @Sendable (BlockingWork<T>) throws -> T) async throws -> T {
        let box = BlockingWork<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in box.start(c, work) }
        } onCancel: {
            box.cancel()
        }
    }
}

public enum Scanner {
    public static func scan(_ options: ScanOptions, progress: ScanProgress? = nil) async throws -> ScanResult {
        let start = Date()
        let root = options.root
        let excluded = options.excludedPaths.filter { !$0.isEmpty }

        var rootStat = stat()
        guard lstat(root, &rootStat) == 0 else { throw ScanError.cannotOpenRoot(root) }
        if isDataless(rootStat) {
            // 내려받지 않은 클라우드 폴더: 열면 서버 응답을 기다리며 멈출 수 있으므로 열지 않는다.
            let own = Int64(rootStat.st_blocks) * 512
            return ScanResult(entries: [FolderEntry(path: root, size: own, fileCount: 0, depth: options.rootDepth,
                                                    birthtime: birthtime(rootStat))],
                              totalSize: own, fileCount: 0, skipped: 0, duration: Date().timeIntervalSince(start))
        }
        let names: [String] = try await BlockingWork.run { _ in
            do {
                return try FileManager.default.contentsOfDirectory(atPath: root)
            } catch {
                throw ScanError.cannotOpenRoot(root)
            }
        }

        // 루트 바로 아래 파일은 여기서 합산하고, 디렉토리는 각각 병렬로 스캔한다.
        var rootOwn = Int64(rootStat.st_blocks) * 512
        var rootFiles: Int64 = 0
        var dirs: [String] = []
        for name in names {
            let path = Paths.join(root, name)
            if isExcluded(path, excluded) { continue }
            var st = stat()
            guard lstat(path, &st) == 0 else { continue }
            if (st.st_mode & S_IFMT) == S_IFDIR {
                dirs.append(path)
            } else {
                rootOwn += Int64(st.st_blocks) * 512
                rootFiles += 1
            }
        }

        let subResults = try await withThrowingTaskGroup(of: SubtreeResult.self) { group in
            for dir in dirs {
                group.addTask {
                    try await BlockingWork<SubtreeResult>.run { work in
                        try scanSubtree(dir, baseDepth: options.rootDepth + 1, options: options,
                                        excluded: excluded, progress: progress, isCancelled: { work.isCancelled })
                    }
                }
            }
            var all: [SubtreeResult] = []
            for try await r in group { all.append(r) }
            return all
        }

        var entries: [FolderEntry] = []
        var total = rootOwn
        var files = rootFiles
        var skipped = 0
        for r in subResults {
            entries.append(contentsOf: r.entries)
            total += r.size
            files += r.fileCount
            skipped += r.skipped
        }
        entries.append(FolderEntry(path: root, size: total, fileCount: files, depth: options.rootDepth,
                                   birthtime: birthtime(rootStat)))
        entries.sort { $0.path < $1.path }

        return ScanResult(entries: entries, totalSize: total, fileCount: files,
                          skipped: skipped, duration: Date().timeIntervalSince(start))
    }

    /// SF_DATALESS: 내용이 아직 로컬에 없는 File Provider(클라우드) 항목
    private static let SF_DATALESS: UInt32 = 0x40000000

    static func isDataless(_ st: stat) -> Bool { st.st_flags & SF_DATALESS != 0 }

    static func isExcluded(_ path: String, _ excluded: [String]) -> Bool {
        excluded.contains { Paths.isUnder(path, $0) }
    }

    private static func birthtime(_ st: stat) -> Double {
        Double(st.st_birthtimespec.tv_sec) + Double(st.st_birthtimespec.tv_nsec) / 1e9
    }

    private struct SubtreeResult: Sendable {
        var entries: [FolderEntry] = []
        var size: Int64 = 0
        var fileCount: Int64 = 0
        var skipped = 0
    }

    private struct InodeKey: Hashable {
        let dev: Int32
        let ino: UInt64
    }

    private struct Frame {
        var path: String
        var depth: Int
        var birthtime: Double
        var size: Int64
        var files: Int64
    }

    /// fts로 한 서브트리를 후위 순회하며 폴더 크기를 합산한다. 심볼릭 링크는 따라가지 않고 볼륨 경계를 넘지 않는다.
    private static func scanSubtree(_ path: String, baseDepth: Int, options: ScanOptions,
                                    excluded: [String], progress: ScanProgress?,
                                    isCancelled: () -> Bool) throws -> SubtreeResult {
        var result = SubtreeResult()
        guard let cPath = strdup(path) else { return result }
        defer { free(cPath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cPath, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else {
            result.skipped = 1
            return result
        }
        defer { fts_close(fts) }

        var stack: [Frame] = []
        var seenLinks = Set<InodeKey>()
        var pending: Int64 = 0

        func emit(_ f: Frame) {
            if f.depth <= options.maxDepth,
               f.size >= options.minSize || options.stickyPaths.contains(f.path) {
                result.entries.append(FolderEntry(path: f.path, size: f.size, fileCount: f.files,
                                                  depth: f.depth, birthtime: f.birthtime))
            }
        }

        func finish(_ f: Frame) {
            emit(f)
            if stack.isEmpty {
                result.size += f.size
                result.fileCount += f.files
            } else {
                stack[stack.count - 1].size += f.size
                stack[stack.count - 1].files += f.files
            }
        }

        func fileSize(_ st: stat) -> Int64 {
            if st.st_nlink > 1 && (st.st_mode & S_IFMT) != S_IFDIR {
                let key = InodeKey(dev: st.st_dev, ino: st.st_ino)
                if !seenLinks.insert(key).inserted { return 0 }
            }
            return Int64(st.st_blocks) * 512
        }

        while let ent = fts_read(fts) {
            pending += 1
            if isCancelled() { throw CancellationError() }
            if pending >= 4096 {
                progress?.add(pending)
                pending = 0
            }

            let e = ent.pointee
            let info = Int32(e.fts_info)
            let depth = baseDepth + Int(e.fts_level)

            switch info {
            case FTS_D:
                let p = String(cString: e.fts_path)
                if e.fts_level > 0 && isExcluded(p, excluded) {
                    fts_set(fts, ent, FTS_SKIP)
                    // FTS_SKIP한 디렉토리는 FTS_DP가 오지 않으므로 push하지 않는다.
                    continue
                }
                let st = e.fts_statp.pointee
                let frame = Frame(path: p, depth: depth, birthtime: birthtime(st),
                                  size: Int64(st.st_blocks) * 512, files: 0)
                if isDataless(st) {
                    // 내려받지 않은 클라우드 폴더는 열지 않는다(서버 응답 대기로 멈춤 방지). 로컬 용량도 없다.
                    fts_set(fts, ent, FTS_SKIP)
                    finish(frame)
                    continue
                }
                stack.append(frame)
            case FTS_DP:
                if let f = stack.popLast() { finish(f) }
            case FTS_DNR, FTS_ERR:
                // 읽을 수 없는 디렉토리는 FTS_D로 먼저 나온 뒤 FTS_DP 대신 FTS_DNR/FTS_ERR로 다시 나온다.
                // 이미 push된 프레임이면 그것을 닫아야 스택이 어긋나지 않는다.
                result.skipped += 1
                let p = String(cString: e.fts_path)
                if let top = stack.last, top.depth == depth, top.path == p {
                    finish(stack.removeLast())
                } else if info == FTS_DNR {
                    let st = e.fts_statp.pointee
                    finish(Frame(path: p, depth: depth, birthtime: birthtime(st),
                                 size: Int64(st.st_blocks) * 512, files: 0))
                }
            case FTS_NS:
                result.skipped += 1
            case FTS_DC:
                break
            default:
                // FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT
                let s = fileSize(e.fts_statp.pointee)
                if stack.isEmpty {
                    result.size += s
                    result.fileCount += 1
                } else {
                    stack[stack.count - 1].size += s
                    stack[stack.count - 1].files += 1
                }
            }
        }
        progress?.add(pending)
        return result
    }
}
