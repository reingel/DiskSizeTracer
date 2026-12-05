import AppKit
import Observation
import DiskSizeCore

@MainActor
@Observable
final class AppState {
    private(set) var snapshots: [Snapshot] = []
    private(set) var diff: DiffResult = .empty
    /// 비교 기준 스냅샷. nil이면 최신 직전 스냅샷.
    private(set) var baselineID: Int64?
    @ObservationIgnored private var diffGeneration = 0
    private(set) var isScanning = false
    private(set) var isDiffing = false
    private(set) var scannedCount: Int64 = 0
    /// 폴더 단위 스캔 중이면 그 경로
    private(set) var scanningFolder: String?
    private(set) var lastError: String?
    private(set) var hasFullDiskAccess = FullDiskAccess.isGranted

    @ObservationIgnored private var store: SnapshotStore?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var timer: Timer?

    init() {
        do {
            store = try SnapshotStore()
        } catch {
            lastError = "저장소를 열 수 없습니다: \(error)"
        }

        // 1분마다 다음 스캔 시각이 지났는지 확인한다. 앱이 꺼져 있었거나 잠자기 중 놓친 스캔도 실행된다.
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkDue() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.checkDue() }
        }

        Task {
            await reload()
            checkDue()
        }
    }

    var latest: Snapshot? { snapshots.first }

    var baseline: Snapshot? {
        guard let latest else { return nil }
        if let id = baselineID, id != latest.id, let s = snapshots.first(where: { $0.id == id }) { return s }
        return snapshots.dropFirst().first
    }

    /// 주기 스캔은 마지막 "전체" 스캔 기준 (폴더만 다시 스캔한 것은 미루지 않는다)
    var nextScanAt: Date? {
        snapshots.first { !$0.isPartial }
            .map { $0.takenAt.addingTimeInterval(AppSettings.load().interval.seconds) }
    }

    func selectBaseline(_ id: Int64?) {
        baselineID = id
        Task { await recomputeDiff() }
    }

    func refreshPermission() {
        hasFullDiskAccess = FullDiskAccess.isGranted
    }

    func checkDue() {
        guard !isScanning, store != nil else { return }
        if let next = nextScanAt, Date() < next { return }
        scanNow()
    }

    func scanNow() {
        guard !isScanning, let store else { return }
        refreshPermission()
        let settings = AppSettings.load()
        isScanning = true
        scannedCount = 0
        lastError = nil
        let progress = ScanProgress()
        let latestID = latest?.id

        scanTask = Task {
            let ticker = Task {
                while !Task.isCancelled {
                    self.scannedCount = progress.count
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
            defer {
                ticker.cancel()
                isScanning = false
                scanTask = nil
            }
            do {
                let sticky: Set<String>
                if let latestID {
                    sticky = Set(try await store.entries(of: latestID).map(\.path))
                } else {
                    sticky = []
                }
                let options = ScanOptions(root: "/",
                                          maxDepth: settings.maxDepth,
                                          minSize: Int64(settings.minSizeMB) * 1024 * 1024,
                                          excludedPaths: settings.excludedPaths,
                                          stickyPaths: sticky)
                let result = try await Scanner.scan(options, progress: progress)
                try await store.insert(result)
                try await store.prune(keep: settings.keepCount)
                baselineID = nil
                await reload()
            } catch is CancellationError {
                lastError = "스캔이 취소되었습니다."
            } catch {
                lastError = "스캔 실패: \(error)"
            }
        }
    }

    /// 최신 스냅샷에서 folder 하위만 다시 스캔해 부분 스냅샷으로 저장한다.
    func scanFolder(_ folder: String) {
        guard !isScanning, let store, let base = latest else { return }
        guard let baseEntry = diff.items.first(where: { $0.path == folder }),
              baseEntry.kind != .removed else { return }
        let settings = AppSettings.load()
        let depth = folder == "/" ? 0 : folder.split(separator: "/").count
        isScanning = true
        scanningFolder = folder
        scannedCount = 0
        lastError = nil
        let progress = ScanProgress()

        scanTask = Task {
            let ticker = Task {
                while !Task.isCancelled {
                    self.scannedCount = progress.count
                    try? await Task.sleep(for: .milliseconds(300))
                }
            }
            defer {
                ticker.cancel()
                isScanning = false
                scanningFolder = nil
                scanTask = nil
            }
            do {
                let sticky = Set(try await store.entries(of: base.id).map(\.path)
                                    .filter { Paths.isUnder($0, folder) })
                let options = ScanOptions(root: folder,
                                          maxDepth: settings.maxDepth,
                                          minSize: Int64(settings.minSizeMB) * 1024 * 1024,
                                          excludedPaths: settings.excludedPaths,
                                          stickyPaths: sticky,
                                          rootDepth: depth)
                let result = try await Scanner.scan(options, progress: progress)
                try await store.derive(from: base, folder: folder, result: result)
                try await store.prune(keep: settings.keepCount)
                // 방금 스캔 전 상태(base)와 비교해 이 폴더의 변화를 바로 보여준다.
                baselineID = base.id
                await reload()
            } catch is CancellationError {
                lastError = "스캔이 취소되었습니다."
            } catch {
                lastError = "폴더 스캔 실패: \(error)"
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
    }

    func reload() async {
        guard let store else { return }
        do {
            snapshots = try await store.snapshots()
        } catch {
            lastError = "스냅샷을 읽을 수 없습니다: \(error)"
        }
        await recomputeDiff()
    }

    private func recomputeDiff() async {
        guard let store, let latest else {
            diff = .empty
            return
        }
        let old = baseline
        diffGeneration += 1
        let generation = diffGeneration
        isDiffing = true
        defer { if generation == diffGeneration { isDiffing = false } }
        do {
            let newEntries = try await store.entries(of: latest.id)
            var oldEntries: [FolderEntry] = []
            if let old { oldEntries = try await store.entries(of: old.id) }
            // 존재 확인(fileExists)이 많을 수 있으므로 메인 스레드 밖에서 계산한다.
            let result = await Task.detached(priority: .userInitiated) {
                DiffEngine.diff(old: old, oldEntries: oldEntries, new: latest, newEntries: newEntries)
            }.value
            // 그 사이 더 새로운 계산이 시작됐으면 버린다.
            if generation == diffGeneration { diff = result }
        } catch {
            lastError = "비교 실패: \(error)"
        }
    }
}
