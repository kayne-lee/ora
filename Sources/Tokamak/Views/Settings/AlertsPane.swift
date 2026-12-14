import SwiftUI
import TokamakCore

struct AlertsPane: View {
    let settings: TokamakSettings

    private var notificationsBinding: Binding<Bool> {
        Binding(
            get: { settings.preferences.notificationsEnabled },
            set: { enabled in
                settings.preferences.notificationsEnabled = enabled
                if enabled {
                    Task { _ = await NotificationDelivery.requestAuthorizationIfNeeded() }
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
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Alerts")
    }
}
