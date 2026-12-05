import SwiftUI
import AppKit
import DiskSizeCore

struct DiffTreeView: View {
    let root: DiffNode?

    var body: some View {
        if let children = root?.children, !children.isEmpty {
            List(children, children: \.children) { node in
                DiffRow(item: node.item, showFullPath: false)
            }
            .listStyle(.plain)
        } else {
            Text("표시할 폴더가 없습니다")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct DiffRow: View {
    @Environment(AppState.self) private var state
    let item: DiffItem
    let showFullPath: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: item.kind == .removed ? "folder.badge.minus" : "folder")
                .foregroundStyle(item.kind == .removed ? Color.secondary : Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .strikethrough(item.kind == .removed)
                if showFullPath {
                    Text(Fmt.path(item.path))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            .help(item.path)
            KindBadge(kind: item.kind)
            Spacer(minLength: 4)
            Text(Fmt.bytes(item.displaySize))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            deltaView
                .frame(width: 84, alignment: .trailing)
        }
        .font(.callout)
        .contextMenu {
            if item.kind != .removed {
                Button("이 폴더만 스캔") { state.scanFolder(item.path) }
                    .disabled(state.isScanning)
                Divider()
                Button("Finder에서 보기") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
                }
            }
            Button("경로 복사") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.path, forType: .string)
            }
        }
    }

    @ViewBuilder
    private var deltaView: some View {
        switch item.kind {
        case .changed, .added, .removed:
            DeltaText(delta: item.delta)
        case .unchanged, .appeared:
            Text("")
        }
    }
}

struct DeltaText: View {
    let delta: Int64
    var body: some View {
        Text(Fmt.delta(delta))
            .monospacedDigit()
            // 디스크 사용량 증가는 경고(빨강), 감소는 확보(초록)
            .foregroundStyle(delta > 0 ? Color.red : delta < 0 ? Color.green : Color.secondary)
    }
}

struct KindBadge: View {
    let kind: ChangeKind
    var body: some View {
        switch kind {
        case .added: badge("신규", .blue)
        case .removed: badge("삭제", .gray)
        case .appeared: badge("새로 집계", .purple)
        case .changed, .unchanged: EmptyView()
        }
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.caption2.bold())
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }
}
