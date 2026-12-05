import Foundation

public enum ChangeKind: String, Sendable {
    /// 양쪽에 존재, 크기 변화 있음
    case changed
    /// 양쪽에 존재, 변화가 임계값 미만
    case unchanged
    /// 직전 스냅샷 이후 새로 생성된 폴더
    case added
    /// 디스크에서 사라진 폴더
    case removed
    /// 기존 폴더가 최소 크기를 넘어 처음 기록됨(이전 크기 모름)
    case appeared
}

public struct DiffItem: Sendable, Identifiable, Hashable {
    public var id: String { path }
    public var path: String
    public var oldSize: Int64?
    public var newSize: Int64?
    public var kind: ChangeKind

    public var name: String { Paths.name(of: path) }
    public var delta: Int64 { (newSize ?? 0) - (oldSize ?? 0) }
    /// 정렬/표시용 현재 크기(삭제된 경우 이전 크기)
    public var displaySize: Int64 { newSize ?? oldSize ?? 0 }
}

public struct DiffNode: Sendable, Identifiable, Hashable {
    public var id: String { item.path }
    public var item: DiffItem
    public var children: [DiffNode]?
}

public struct DiffResult: Sendable {
    public var root: DiffNode?
    public var items: [DiffItem]
    public var totalDelta: Int64
    public var hasBaseline: Bool

    /// 목록 뷰용(루트 제외 — 루트 변화는 totalDelta로 보여준다)
    private var listItems: [DiffItem] { items.filter { $0.path != root?.id } }

    public var changed: [DiffItem] {
        listItems.filter { $0.kind == .changed }.sorted { abs($0.delta) > abs($1.delta) }
    }
    public var added: [DiffItem] {
        listItems.filter { $0.kind == .added }.sorted { $0.displaySize > $1.displaySize }
    }
    public var removed: [DiffItem] {
        listItems.filter { $0.kind == .removed }.sorted { $0.displaySize > $1.displaySize }
    }

    public static let empty = DiffResult(root: nil, items: [], totalDelta: 0, hasBaseline: false)
}

public enum DiffEngine {
    /// - Parameters:
    ///   - old: 비교 기준(직전) 스냅샷. nil이면 첫 스캔으로 보고 모두 unchanged.
    ///   - threshold: 이 값 미만의 크기 변화는 unchanged로 본다.
    ///   - exists: 경로가 실제로 존재하는지 확인(테스트에서 주입).
    public static func diff(old: Snapshot?, oldEntries: [FolderEntry],
                            new: Snapshot, newEntries: [FolderEntry],
                            rootPath: String = "/",
                            threshold: Int64 = 1024 * 1024,
                            exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> DiffResult {
        let oldMap = Dictionary(oldEntries.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        var items: [String: DiffItem] = [:]
        items.reserveCapacity(newEntries.count)

        for e in newEntries {
            guard let old else {
                items[e.path] = DiffItem(path: e.path, oldSize: e.size, newSize: e.size, kind: .unchanged)
                continue
            }
            if let o = oldMap[e.path] {
                let kind: ChangeKind = abs(e.size - o.size) >= threshold ? .changed : .unchanged
                items[e.path] = DiffItem(path: e.path, oldSize: o.size, newSize: e.size, kind: kind)
            } else if e.birthtime > old.takenAt.timeIntervalSince1970 {
                items[e.path] = DiffItem(path: e.path, oldSize: nil, newSize: e.size, kind: .added)
            } else {
                items[e.path] = DiffItem(path: e.path, oldSize: nil, newSize: e.size, kind: .appeared)
            }
        }

        if old != nil {
            for o in oldEntries where items[o.path] == nil {
                // 깊이 설정 변경/제외/권한 문제로 빠진 경우는 삭제가 아니다.
                if !exists(o.path) {
                    items[o.path] = DiffItem(path: o.path, oldSize: o.size, newSize: nil, kind: .removed)
                }
            }
        }

        let root = buildTree(items, rootPath: rootPath)
        let totalDelta: Int64 = old.map { new.totalSize - $0.totalSize } ?? 0
        return DiffResult(root: root, items: Array(items.values), totalDelta: totalDelta,
                          hasBaseline: old != nil)
    }

    static func buildTree(_ items: [String: DiffItem], rootPath: String) -> DiffNode? {
        guard !items.isEmpty else { return nil }
        var childrenOf: [String: [String]] = [:]
        for path in items.keys where path != rootPath {
            // 가장 가까운 기록된 조상에 붙인다.
            var p = Paths.parent(of: path)
            while let cur = p, items[cur] == nil, cur != rootPath { p = Paths.parent(of: cur) }
            childrenOf[p ?? rootPath, default: []].append(path)
        }

        let rootItem = items[rootPath] ?? DiffItem(path: rootPath, oldSize: nil, newSize: nil, kind: .unchanged)

        func build(_ item: DiffItem) -> DiffNode {
            let kids = (childrenOf[item.path] ?? [])
                .compactMap { items[$0] }
                .map(build)
                .sorted { a, b in
                    let da = abs(a.item.delta), db = abs(b.item.delta)
                    if da != db { return da > db }
                    return a.item.displaySize > b.item.displaySize
                }
            return DiffNode(item: item, children: kids.isEmpty ? nil : kids)
        }
        return build(rootItem)
    }
}
