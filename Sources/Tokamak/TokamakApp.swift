import AppKit
import SwiftUI
import TokamakCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    func applicationWillTerminate(_ notification: Notification) {
        onTerminate?()
    }
}

@main
struct TokamakApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store: UsageStore

    init() {
        let store = UsageStore(sources: [
            ClaudeCodeSource(),
            CodexSource(),
            GeminiSource()
        ])
        store.start()
        _store = State(initialValue: store)
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView(store: store)
                .onAppear {
                    let activeStore = store
                    appDelegate.onTerminate = { [weak activeStore] in
                        activeStore?.stop()
                    }
                }
        } label: {
            MenuBarLabelView(
                snapshot: store.snapshot,
                showPercent: store.showPercentInMenuBar
            )
        }
        .menuBarExtraStyle(.window)
    }
}
