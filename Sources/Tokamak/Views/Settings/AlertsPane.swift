import AppKit
import SwiftUI
import TokamakCore

struct AlertsPane: View {
    let settings: TokamakSettings

    @State private var permissionDenied = false
    @State private var requestID = 0

    private var notificationsBinding: Binding<Bool> {
        Binding(
            get: { settings.preferences.notificationsEnabled },
            set: { enabled in
                settings.preferences.notificationsEnabled = enabled
                permissionDenied = false
                requestID += 1
                let id = requestID
                guard enabled else { return }
                Task {
                    let granted = await NotificationDelivery.requestAuthorizationIfNeeded()
                    guard id == requestID, !granted else { return }
                    settings.preferences.notificationsEnabled = false
                    permissionDenied = true
                }
            }
        )
    }

    var body: some View {
        Form {
            Section {
                Toggle("Notify when an account is running low", isOn: notificationsBinding)
            } footer: {
                Text("Tokamak alerts once when a limit drops to 20% left and again at 5% left.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if permissionDenied {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(Bundle.main.bundleIdentifier == nil
                            ? "Notifications aren't available in this build."
                            : "Allow Tokamak in System Settings > Notifications to get alerts.")
                        if Bundle.main.bundleIdentifier != nil {
                            Button("Open Settings", action: openNotificationSettings)
                                .buttonStyle(.link)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Alerts")
        .onAppear {
            guard settings.preferences.notificationsEnabled else {
                permissionDenied = false
                return
            }
            let id = requestID
            Task {
                let authorized = await NotificationDelivery.isAuthorized()
                guard id == requestID else { return }
                if !authorized {
                    settings.preferences.notificationsEnabled = false
                    permissionDenied = true
                }
            }
        }
    }

    private func openNotificationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }
}
