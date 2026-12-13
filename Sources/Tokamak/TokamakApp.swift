import AppKit
import SwiftUI
import TokamakCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}

@main
struct TokamakApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Tokamak")
                        .font(.headline)
                    Spacer()
                    Text("Today")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Divider()

                Text("Token burn monitor ready.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Divider()

                HStack {
                    Spacer()
                    Button("Quit Tokamak") {
                        NSApp.terminate(nil)
                    }
                    .keyboardShortcut("q")
                }
            }
            .padding(14)
            .frame(width: 340)
        } label: {
            Image(systemName: "circle.circle")
                .accessibilityLabel("Tokamak")
        }
        .menuBarExtraStyle(.window)
    }
}
