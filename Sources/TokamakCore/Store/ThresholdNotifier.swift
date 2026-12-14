import Foundation
import UserNotifications

public struct ThresholdAlert: Sendable, Equatable {
    public let accountID: UUID
    public let severity: LimitSeverity
    public let usedPercent: Double
    public let windowLabel: String
    public let title: String
    public let body: String

    public init(
        accountID: UUID,
        severity: LimitSeverity,
        usedPercent: Double,
        windowLabel: String,
        title: String,
        body: String
    ) {
        self.accountID = accountID
        self.severity = severity
        self.usedPercent = usedPercent
        self.windowLabel = windowLabel
        self.title = title
        self.body = body
    }
}

public enum NotificationDelivery {
    public typealias Handler = @Sendable (ThresholdAlert) async -> Void

    public static let systemCenter: Handler = { alert in
        guard Bundle.main.bundleIdentifier != nil else { return }

        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            guard granted else { return }
        case .authorized, .provisional:
            break
        default:
            return
        }

        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = alert.severity == .critical ? .default : nil

        let identifier = "tokamak.threshold.\(alert.accountID.uuidString).\(alert.severity.rawValue)"
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        try? await center.add(request)
    }

    /// Non-prompting check for UI that wants to show whether alerts can arrive.
    public static func isAuthorized() async -> Bool {
        guard Bundle.main.bundleIdentifier != nil else { return false }

        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional:
            return true
        default:
            return false
        }
    }

    public static func requestAuthorizationIfNeeded() async -> Bool {
        guard Bundle.main.bundleIdentifier != nil else { return false }

        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional:
            return true
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        default:
            return false
        }
    }
}

public actor ThresholdNotifier {
    private let deliver: NotificationDelivery.Handler
    private var lastNotifiedSeverity: [UUID: LimitSeverity] = [:]

    public init(deliver: @escaping NotificationDelivery.Handler = NotificationDelivery.systemCenter) {
        self.deliver = deliver
    }

    @discardableResult
    public func evaluate(_ dashboard: UsageDashboard, enabled: Bool = true) async -> [ThresholdAlert] {
        guard enabled else { return [] }

        let present = Set(dashboard.accounts.map(\.id))
        for tracked in Array(lastNotifiedSeverity.keys) where !present.contains(tracked) {
            lastNotifiedSeverity.removeValue(forKey: tracked)
        }

        var emitted: [ThresholdAlert] = []
        for usage in dashboard.accounts {
            guard usage.status == .ok else { continue } // a failed fetch keeps the alert state
            guard let window = usage.windows.max(by: { $0.usedPercent < $1.usedPercent }) else {
                lastNotifiedSeverity.removeValue(forKey: usage.id)
                continue
            }

            let current = LimitSeverity.from(usedPercent: window.usedPercent)
            if current == .normal {
                lastNotifiedSeverity.removeValue(forKey: usage.id)
                continue
            }
            guard current > (lastNotifiedSeverity[usage.id] ?? .normal) else { continue }

            lastNotifiedSeverity[usage.id] = current
            let alert = makeAlert(usage: usage, window: window, severity: current)
            emitted.append(alert)
            await deliver(alert)
        }
        return emitted
    }

    public func reset() {
        lastNotifiedSeverity.removeAll()
    }

    private func makeAlert(usage: AccountUsage, window: RateLimitWindow, severity: LimitSeverity) -> ThresholdAlert {
        let service = usage.account.service.displayName
        let who = [usage.account.label, usage.email].lazy.compactMap { $0 }.first { !$0.isEmpty }
        let name = who.map { "\(service) · \($0)" } ?? service
        let left = Int((100 - window.usedPercent).rounded())
        return ThresholdAlert(
            accountID: usage.id,
            severity: severity,
            usedPercent: window.usedPercent,
            windowLabel: window.label,
            title: "\(name): \(left)% left",
            body: "\(name) has used \(Int(window.usedPercent.rounded()))% of its \(window.label) limit."
        )
    }
}
