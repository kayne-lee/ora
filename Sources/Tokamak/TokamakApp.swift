import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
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
                        NSApplication.shared.terminate(nil)
                    }
                    .keyboardShortcut("q")
                }
            }
            .padding(16)
            .frame(width: 340)
        } label: {
            Image(systemName: "circle.circle")
                .accessibilityLabel("Tokamak")
        }
        .menuBarExtraStyle(.window)
    }
}
