import SwiftUI
import DiskSizeCore

enum DiffTab: String, CaseIterable, Identifiable {
    case tree = "트리"
    case changed = "증감"
    case added = "신규"
    case removed = "삭제"
    var id: String { rawValue }
}

struct MenuContentView: View {
    @Environment(AppState.self) private var state
    @State private var tab: DiffTab = .tree
    @State private var showSettings = false

    var body: some View {
        VStack(spacing: 0) {
            if showSettings {
                SettingsView(onClose: { showSettings = false })
            } else {
                main
            }
        }
        .frame(width: 460, height: 600)
        .onAppear { state.refreshPermission() }
    }

    private var main: some View {
        VStack(spacing: 0) {
            if !state.hasFullDiskAccess { permissionBanner }
            header
                .padding(12)
            Divider()
            Picker("", selection: $tab) {
                ForEach(DiffTab.allCases) { t in Text(label(for: t)).tag(t) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            content
            Divider()
            footer
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
    }

    private func label(for t: DiffTab) -> String {
        switch t {
        case .tree: t.rawValue
        case .changed: "\(t.rawValue) \(state.diff.changed.count)"
        case .added: "\(t.rawValue) \(state.diff.added.count)"
        case .removed: "\(t.rawValue) \(state.diff.removed.count)"
        }
    }

    private var permissionBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.shield").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("전체 디스크 접근 권한이 필요합니다").font(.callout.bold())
                Text("권한이 없으면 일부 폴더를 건너뜁니다.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("설정 열기") { FullDiskAccess.openSettings() }
                .controlSize(.small)
        }
        .padding(10)
        .background(.orange.opacity(0.12))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                if let latest = state.latest {
                    Text(Fmt.bytes(latest.totalSize)).font(.title2.bold())
                    if state.diff.hasBaseline {
                        DeltaText(delta: state.diff.totalDelta).font(.title3)
                    }
                } else {
                    Text("아직 스캔 기록이 없습니다").font(.headline)
                }
                Spacer()
                scanButton
            }
            if state.isScanning {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(state.scanningFolder.map { "\(Fmt.path($0)) 스캔 중… " } ?? "스캔 중… ")
                        .lineLimit(1).truncationMode(.middle)
                        .font(.caption).foregroundStyle(.secondary)
                    Text("\(state.scannedCount.formatted()) 항목")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if let latest = state.latest {
                HStack(spacing: 4) {
                    Text(latest.scope.map { "\(Paths.name(of: $0)) 폴더 스캔 \(Fmt.relative(latest.takenAt))" }
                         ?? "마지막 스캔 \(Fmt.relative(latest.takenAt))")
                        .lineLimit(1).truncationMode(.middle)
                    Text("·")
                    Text("\(Int(latest.duration))초")
                    if latest.skipped > 0 {
                        Text("·")
                        Text("건너뜀 \(latest.skipped)")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                if state.snapshots.count > 1 { baselinePicker }
            }
            if let err = state.lastError {
                Text(err).font(.caption).foregroundStyle(.red)
            }
        }
    }

    private var scanButton: some View {
        Group {
            if state.isScanning {
                Button("취소") { state.cancelScan() }
            } else {
                Button {
                    state.scanNow()
                } label: {
                    Label("지금 스캔", systemImage: "arrow.clockwise")
                }
            }
        }
        .controlSize(.small)
    }

    private var baselinePicker: some View {
        let options = Array(state.snapshots.dropFirst())
        return Picker("비교 기준", selection: Binding(
            get: { state.baseline?.id ?? options.first?.id ?? 0 },
            set: { state.selectBaseline($0) }
        )) {
            ForEach(options) { s in
                Text(snapshotLabel(s)).tag(s.id)
            }
        }
        .font(.caption)
        .controlSize(.small)
    }

    private func snapshotLabel(_ s: Snapshot) -> String {
        let scope = s.scope.map { " · \(Paths.name(of: $0))만" } ?? ""
        return "\(Fmt.date(s.takenAt)) (\(Fmt.bytes(s.totalSize))\(scope))"
    }

    @ViewBuilder
    private var content: some View {
        if state.latest == nil {
            emptyState("첫 스캔을 시작하세요", "전체 디스크 스캔은 몇 분 정도 걸릴 수 있습니다.")
        } else if state.isDiffing && state.diff.root == nil {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch tab {
            case .tree:
                DiffTreeView(root: state.diff.root)
            case .changed:
                itemList(state.diff.changed, empty: state.diff.hasBaseline ? "변화가 없습니다" : "비교할 이전 스캔이 없습니다")
            case .added:
                itemList(state.diff.added, empty: "새로 생긴 폴더가 없습니다")
            case .removed:
                itemList(state.diff.removed, empty: "삭제된 폴더가 없습니다")
            }
        }
    }

    @ViewBuilder
    private func itemList(_ items: [DiffItem], empty: String) -> some View {
        if items.isEmpty {
            emptyState(empty, nil)
        } else {
            List(items) { item in
                DiffRow(item: item, showFullPath: true)
            }
            .listStyle(.plain)
        }
    }

    private func emptyState(_ title: String, _ subtitle: String?) -> some View {
        VStack(spacing: 6) {
            Text(title).foregroundStyle(.secondary)
            if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.tertiary) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack {
            if let next = state.nextScanAt, !state.isScanning {
                Text("다음 스캔 \(Fmt.relative(max(next, Date())))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
            .help("설정")
            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
            }
            .help("종료")
        }
        .buttonStyle(.borderless)
    }
}
