import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // .app 번들 없이(swift run) 실행해도 Dock 아이콘이 생기지 않게 한다.
        NSApp.setActivationPolicy(.accessory)
    }
}

@main
struct DiskSizeTracerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var state = AppState()

    var body: some Scene {
        MenuBarExtra {
            MenuContentView()
                .environment(state)
        } label: {
            Image(systemName: state.isScanning ? "arrow.triangle.2.circlepath.circle" : "internaldrive")
        }
        .menuBarExtraStyle(.window)
    }
}
