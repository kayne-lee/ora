import Foundation

/// Isolated UserDefaults for one test; call `remove()` in a `defer`.
/// A plain suite name always leaves a plist in ~/Library/Preferences (even after removePersistentDomain),
/// so the suite is an absolute path in the temp directory instead.
struct TestDefaults {
    let defaults: UserDefaults
    private let path: String

    init() {
        path = FileManager.default.temporaryDirectory.appendingPathComponent("tokamak.tests.\(UUID().uuidString)").path
        defaults = UserDefaults(suiteName: path)!
    }

    func remove() {
        defaults.removePersistentDomain(forName: path)
        try? FileManager.default.removeItem(atPath: path + ".plist")
    }
}
