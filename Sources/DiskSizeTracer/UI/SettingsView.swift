import SwiftUI
import DiskSizeCore

struct SettingsView: View {
    var onClose: () -> Void

    @AppStorage(SettingsKey.intervalHours) private var intervalHours = SettingsKey.defaultIntervalHours
    @AppStorage(SettingsKey.maxDepth) private var maxDepth = SettingsKey.defaultMaxDepth
    @AppStorage(SettingsKey.minSizeMB) private var minSizeMB = SettingsKey.defaultMinSizeMB
    @AppStorage(SettingsKey.keepCount) private var keepCount = SettingsKey.defaultKeepCount
    @AppStorage(SettingsKey.excludedPaths) private var excludedText = SettingsKey.defaultExcluded

    @State private var newPath = ""
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var loginError: String?

    private let minSizeOptions = [1, 10, 50, 100, 500, 1024]

    private var excluded: [String] {
        excludedText.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    onClose()
                } label: {
                    Label("뒤로", systemImage: "chevron.left")
                }
                .buttonStyle(.borderless)
                Spacer()
                Text("설정").font(.headline)
                Spacer()
                Color.clear.frame(width: 50, height: 1)
            }
            .padding(12)
            Divider()

            Form {
                Section("스캔") {
                    Picker("확인 주기", selection: $intervalHours) {
                        ForEach(ScanInterval.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    Stepper("기록 깊이: \(maxDepth)단계", value: $maxDepth, in: 1...12)
                    Picker("최소 기록 크기", selection: $minSizeMB) {
                        ForEach(minSizeOptions, id: \.self) { mb in
                            Text(Fmt.bytes(Int64(mb) * 1024 * 1024)).tag(mb)
                        }
                    }
                    Stepper("스냅샷 보관: \(keepCount)개", value: $keepCount, in: 2...200)
                    Text("크기는 항상 하위 전체를 합산하며, 깊이·최소 크기는 저장되는 폴더만 제한합니다.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section("제외 경로") {
                    ForEach(excluded, id: \.self) { path in
                        HStack {
                            Text(path).font(.callout.monospaced())
                            Spacer()
                            Button {
                                excludedText = excluded.filter { $0 != path }.joined(separator: "\n")
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    HStack {
                        TextField("/경로/추가", text: $newPath)
                            .onSubmit(addPath)
                        Button("추가", action: addPath)
                            .disabled(!newPath.hasPrefix("/"))
                    }
                    Button("기본값으로 재설정") { excludedText = SettingsKey.defaultExcluded }
                        .buttonStyle(.link)
                }

                Section("일반") {
                    Toggle("로그인 시 자동 실행", isOn: $launchAtLogin)
                        .onChange(of: launchAtLogin) { _, on in
                            do {
                                try LaunchAtLogin.set(on)
                                loginError = nil
                            } catch {
                                loginError = "설정 실패: \(error.localizedDescription) (앱을 /Applications에 설치했는지 확인)"
                                launchAtLogin = LaunchAtLogin.isEnabled
                            }
                        }
                    if let loginError {
                        Text(loginError).font(.caption).foregroundStyle(.red)
                    }
                    Button("전체 디스크 접근 권한 설정 열기") { FullDiskAccess.openSettings() }
                }
            }
            .formStyle(.grouped)
        }
    }

    private func addPath() {
        var p = newPath.trimmingCharacters(in: .whitespaces)
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        guard p.hasPrefix("/"), !excluded.contains(p) else { return }
        excludedText = (excluded + [p]).joined(separator: "\n")
        newPath = ""
    }
}
