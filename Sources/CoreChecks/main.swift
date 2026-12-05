// DiskSizeCore 검증 러너. Xcode 없이도 `swift run CoreChecks`로 실행한다.
import Foundation
@testable import DiskSizeCore

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passed = 0

func check(_ cond: @autoclosure () -> Bool, _ msg: String, line: Int = #line) {
    if cond() { passed += 1 } else { failures += 1; print("  ✗ line \(line): \(msg)") }
}

func run(_ name: String, _ body: () async throws -> Void) async {
    print("▶ \(name)")
    do { try await body() } catch { failures += 1; print("  ✗ threw: \(error)") }
}

func makeTempDir() throws -> String {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("dst-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.resolvingSymlinksInPath().path
}

func writeFile(_ path: String, bytes: Int) throws {
    try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                            withIntermediateDirectories: true)
    try Data(repeating: 0xAB, count: bytes).write(to: URL(fileURLWithPath: path))
}

let MB: Int64 = 1024 * 1024

// 취소 지연 측정: swift run CoreChecks cancel <경로> [초]
if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "cancel" {
    let root = CommandLine.arguments[2]
    let after = CommandLine.arguments.count >= 4 ? Double(CommandLine.arguments[3]) ?? 2 : 2
    let progress = ScanProgress()
    let task = Task { try await Scanner.scan(ScanOptions(root: root), progress: progress) }
    try await Task.sleep(for: .seconds(after))
    let t0 = Date()
    task.cancel()
    let outcome: String
    do { _ = try await task.value; outcome = "완료됨(취소 안 됨)" } catch { outcome = "\(type(of: error))" }
    print(String(format: "취소 후 반환까지 %.3fs, 결과 %@, 스캔 항목 %lld", Date().timeIntervalSince(t0), outcome, progress.count))
    exit(0)
}

// 수동 측정: swift run CoreChecks scan <경로> [깊이]
if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "scan" {
    let root = CommandLine.arguments[2]
    let depth = CommandLine.arguments.count >= 4 ? Int(CommandLine.arguments[3]) ?? 1 : 1
    let r = try await Scanner.scan(ScanOptions(root: root, maxDepth: depth, minSize: 0))
    for e in r.entries.sorted(by: { $0.size > $1.size }).prefix(30) {
        print(String(format: "%10.1f MB  d%d  %@", Double(e.size) / Double(MB), e.depth, e.path))
    }
    print("total \(r.totalSize / MB) MB, files \(r.fileCount), skipped \(r.skipped), \(String(format: "%.1f", r.duration))s")
    exit(0)
}

// MARK: - Scanner

await run("scanner: 크기·깊이·최소크기·제외") {
    let root = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: root) }
    try writeFile("\(root)/big/a.bin", bytes: 3_000_000)
    try writeFile("\(root)/big/sub/b.bin", bytes: 2_000_000)
    try writeFile("\(root)/big/sub/deep/c.bin", bytes: 2_000_000)
    try writeFile("\(root)/small/tiny.bin", bytes: 10_000)
    try writeFile("\(root)/excluded/x.bin", bytes: 5_000_000)
    try writeFile("\(root)/rootfile.bin", bytes: 1_000_000)

    let r = try await Scanner.scan(ScanOptions(root: root, maxDepth: 2, minSize: 1_000_000,
                                               excludedPaths: ["\(root)/excluded"]))
    let map = Dictionary(uniqueKeysWithValues: r.entries.map { ($0.path, $0) })
    check(map[root] != nil, "루트 기록")
    check(map["\(root)/big"] != nil, "big 기록")
    check(map["\(root)/big/sub"]?.depth == 2, "sub 깊이 2")
    check(map["\(root)/big/sub/deep"] == nil, "maxDepth 초과 미기록")
    check(map["\(root)/small"] == nil, "최소 크기 미만 미기록")
    check(map["\(root)/excluded"] == nil, "제외 경로 미기록")
    check((map["\(root)/big"]?.size ?? 0) >= 7_000_000, "big은 하위 전체 포함: \(map["\(root)/big"]?.size ?? -1)")
    check(map["\(root)/big"]?.fileCount == 3, "big 파일 수 3")
    check(r.totalSize >= 8_000_000 && r.totalSize < 13_000_000, "총합에 제외분 미포함: \(r.totalSize)")
}

await run("scanner: sticky 경로는 작아도 기록") {
    let root = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: root) }
    try writeFile("\(root)/small/tiny.bin", bytes: 10_000)
    let r = try await Scanner.scan(ScanOptions(root: root, maxDepth: 5, minSize: 1_000_000,
                                               excludedPaths: [], stickyPaths: ["\(root)/small"]))
    check(r.entries.contains { $0.path == "\(root)/small" }, "sticky 기록")
}

await run("scanner: 하드링크 1회만 집계") {
    let root = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: root) }
    try writeFile("\(root)/d/a.bin", bytes: 4_000_000)
    try FileManager.default.linkItem(atPath: "\(root)/d/a.bin", toPath: "\(root)/d/b.bin")
    let r = try await Scanner.scan(ScanOptions(root: root, maxDepth: 5, minSize: 0, excludedPaths: []))
    let d = r.entries.first { $0.path == "\(root)/d" }
    check((d?.size ?? .max) < 6_000_000, "하드링크 중복 제외: \(d?.size ?? -1)")
}

await run("scanner: 심볼릭 링크 따라가지 않음") {
    let root = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: root) }
    try writeFile("\(root)/real/a.bin", bytes: 4_000_000)
    try FileManager.default.createSymbolicLink(atPath: "\(root)/link", withDestinationPath: "\(root)/real")
    let r = try await Scanner.scan(ScanOptions(root: root, maxDepth: 5, minSize: 0, excludedPaths: []))
    check(!r.entries.contains { $0.path == "\(root)/link" }, "링크는 폴더로 기록되지 않음")
    check(r.totalSize < 6_000_000, "링크 대상 중복 집계 없음: \(r.totalSize)")
}

await run("scanner: 읽을 수 없는 폴더가 있어도 상위 합계 유지") {
    let root = try makeTempDir()
    defer {
        chmod("\(root)/top/locked", 0o755)
        try? FileManager.default.removeItem(atPath: root)
    }
    try writeFile("\(root)/top/a.bin", bytes: 3_000_000)
    try writeFile("\(root)/top/locked/b.bin", bytes: 1_000)
    try writeFile("\(root)/top/after/c.bin", bytes: 2_000_000)
    chmod("\(root)/top/locked", 0o000)
    let r = try await Scanner.scan(ScanOptions(root: root, maxDepth: 5, minSize: 0, excludedPaths: []))
    let map = Dictionary(uniqueKeysWithValues: r.entries.map { ($0.path, $0) })
    check(map["\(root)/top"] != nil, "top 기록됨")
    check((map["\(root)/top"]?.size ?? 0) >= 5_000_000, "top 합계: \(map["\(root)/top"]?.size ?? -1)")
    check(map["\(root)/top/locked"] != nil, "잠긴 폴더도 기록")
    check(r.skipped >= 1, "skipped 집계")
    check(r.totalSize >= 5_000_000, "총합: \(r.totalSize)")
}

await run("scanner: 시스템 콜에서 멈춘 작업도 취소는 즉시 반환") {
    let task = Task {
        try await BlockingWork<Int>.run { _ in
            sleep(10)   // 응답 없는 클라우드 폴더 opendir 흉내(취소 플래그를 보지 않음)
            return 1
        }
    }
    try await Task.sleep(for: .milliseconds(200))
    let t0 = Date()
    task.cancel()
    let result = try? await task.value
    let elapsed = Date().timeIntervalSince(t0)
    check(result == nil, "CancellationError로 끝남")
    check(elapsed < 0.5, "취소 반환 시간 \(String(format: "%.3f", elapsed))s")
}

// MARK: - Diff

func e(_ p: String, _ mb: Int64, born: Double = 0) -> FolderEntry {
    FolderEntry(path: p, size: mb * MB, fileCount: 1,
                depth: p == "/" ? 0 : p.split(separator: "/").count, birthtime: born)
}

await run("diff: 변경/신규/삭제/임계값 초과 분류") {
    let old = Snapshot(id: 1, takenAt: Date(timeIntervalSince1970: 1_000_000), duration: 1, totalSize: 300 * MB, skipped: 0)
    let new = Snapshot(id: 2, takenAt: Date(timeIntervalSince1970: 2_000_000), duration: 1, totalSize: 350 * MB, skipped: 0)
    let oldE = [e("/", 300), e("/a", 100), e("/b", 100), e("/gone", 50), e("/moved", 50)]
    let newE = [e("/", 350), e("/a", 150), e("/b", 100),
                e("/fresh", 20, born: 1_500_000), e("/c", 30, born: 10), e("/a/x", 40, born: 1_500_000)]
    let r = DiffEngine.diff(old: old, oldEntries: oldE, new: new, newEntries: newE, exists: { $0 == "/moved" })
    let kind = Dictionary(uniqueKeysWithValues: r.items.map { ($0.path, $0.kind) })
    check(kind["/a"] == .changed, "/a changed")
    check(kind["/b"] == .unchanged, "/b unchanged")
    check(kind["/fresh"] == .added, "/fresh added")
    check(kind["/c"] == .appeared, "/c appeared")
    check(kind["/gone"] == .removed, "/gone removed")
    check(kind["/moved"] == nil, "/moved는 존재하므로 삭제 아님")
    check(r.totalDelta == 50 * MB, "총 증감 50MB")
    check(r.changed.first?.path == "/a", "변경 Top은 /a")
    let a = r.root?.children?.first { $0.item.path == "/a" }
    check(a?.children?.map(\.item.path) == ["/a/x"], "/a/x는 /a 아래")
    check(r.root?.children?.first?.item.path == "/a", "자식은 |delta| 내림차순")
}

await run("diff: 첫 스냅샷은 기준 없음") {
    let new = Snapshot(id: 1, takenAt: Date(), duration: 1, totalSize: 10 * MB, skipped: 0)
    let r = DiffEngine.diff(old: nil, oldEntries: [], new: new, newEntries: [e("/", 10), e("/a", 10)])
    check(!r.hasBaseline, "hasBaseline false")
    check(r.items.allSatisfy { $0.kind == .unchanged }, "모두 unchanged")
}

// MARK: - Store

await run("store: 저장/조회/정리") {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let store = try SnapshotStore(url: URL(fileURLWithPath: "\(dir)/t.sqlite"))
    for i in 0..<4 {
        let res = ScanResult(entries: [FolderEntry(path: "/", size: Int64(i), fileCount: 1, depth: 0, birthtime: 0),
                                       FolderEntry(path: "/a", size: Int64(i), fileCount: 1, depth: 1, birthtime: 5)],
                             totalSize: Int64(i), fileCount: 1, skipped: 0, duration: 0.5)
        try await store.insert(res, takenAt: Date(timeIntervalSince1970: Double(1000 + i)))
    }
    var snaps = try await store.snapshots()
    check(snaps.count == 4, "4개 저장")
    check(snaps.first?.totalSize == 3, "최신순")
    let entries = try await store.entries(of: snaps[0].id)
    check(Set(entries.map(\.path)) == ["/", "/a"], "엔트리 조회")
    try await store.prune(keep: 2)
    snaps = try await store.snapshots()
    check(snaps.map(\.totalSize) == [3, 2], "최신 2개만 유지")
}

await run("store: 폴더만 다시 스캔한 부분 스냅샷") {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let store = try SnapshotStore(url: URL(fileURLWithPath: "\(dir)/t.sqlite"))
    let base = try await store.insert(ScanResult(
        entries: [e("/", 100), e("/u", 60), e("/u/a", 40), e("/u/a/x", 30), e("/u/b", 20), e("/c", 40)],
        totalSize: 100 * MB, fileCount: 10, skipped: 0, duration: 1),
        takenAt: Date(timeIntervalSince1970: 1000))
    let partial = ScanResult(entries: [e("/u/a", 55), e("/u/a/y", 25, born: 1500)],
                             totalSize: 55 * MB, fileCount: 4, skipped: 0, duration: 0.1)
    let snap = try await store.derive(from: base, folder: "/u/a", result: partial,
                                      takenAt: Date(timeIntervalSince1970: 2000))
    let map = Dictionary(uniqueKeysWithValues: try await store.entries(of: snap.id).map { ($0.path, $0.size) })
    check(snap.scope == "/u/a" && snap.isPartial, "scope 기록")
    check(snap.totalSize == 115 * MB, "전체 합계 +15MB: \(snap.totalSize / MB)")
    check(map["/"] == 115 * MB && map["/u"] == 75 * MB, "상위 폴더 조정")
    check(map["/u/a"] == 55 * MB && map["/u/a/y"] == 25 * MB, "하위 교체")
    check(map["/u/a/x"] == nil, "사라진 하위 제거")
    check(map["/u/b"] == 20 * MB && map["/c"] == 40 * MB, "형제·무관 폴더 유지")
    let reloaded = try await store.snapshots()
    check(reloaded.first?.scope == "/u/a" && reloaded.last?.scope == nil, "scope 조회")
}

print("\n\(passed) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
