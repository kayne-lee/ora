import SwiftUI
import TokamakCore

struct GeneralPane: View {
    @Bindable var settings: TokamakSettings

    private static let refreshOptions: [(seconds: Double, title: String)] = [
        (30, "30 seconds"), (60, "1 minute"), (120, "2 minutes"), (300, "5 minutes")
    ]

    private var refreshBinding: Binding<Double> {
        Binding(
            get: {
                let current = settings.preferences.refreshIntervalSeconds
                return Self.refreshOptions.min { abs($0.seconds - current) < abs($1.seconds - current) }!.seconds
            },
            set: { settings.preferences.refreshIntervalSeconds = $0 }
        )
    }

    var body: some View {
        Form {
            Section {
                Picker("Refresh every", selection: refreshBinding) {
                    ForEach(Self.refreshOptions, id: \.seconds) { Text($0.title).tag($0.seconds) }
                }
                Toggle("Show lowest % left in menu bar", isOn: $settings.preferences.showPercentInMenuBar)
                Toggle("Launch at login", isOn: $settings.launchAtLogin)
                if let error = settings.launchAtLoginError, !error.isEmpty {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("General")
        .onAppear { settings.refreshLaunchAtLoginStatus() }
    }
}
