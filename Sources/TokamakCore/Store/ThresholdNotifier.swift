import Foundation
import UserNotifications

public struct ThresholdAlert: Sendable, Equatable {
    public let agent: AgentKind
    public let severity: LimitSeverity
    public let usedPercent: Double
    public let windowLabel: String
    public let title: String
    public let body: String

    public init(
        agent: AgentKind,
        severity: LimitSeverity,
        usedPercent: Double,
        windowLabel: String,
        title: String,
        body: String
    ) {
        self.agent = agent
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

        let identifier = "tokamak.threshold.\(alert.agent.rawValue).\(alert.severity.rawValue)"
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        try? await center.add(request)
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
    private var lastNotifiedSeverity: [AgentKind: LimitSeverity] = [:]

    public init(deliver: @escaping NotificationDelivery.Handler = NotificationDelivery.systemCenter) {
        self.deliver = deliver
    }

    @discardableResult
    public func evaluate(_ snapshot: UsageSnapshot, enabled: Bool = true) async -> [ThresholdAlert] {
        guard enabled else { return [] }

        let visibleByAgent = Dictionary(
            uniqueKeysWithValues: snapshot.visibleAgents.map { ($0.agent, $0) }
        )

        // Reset any tracked agents no longer present among visible agents.
        for trackedAgent in Array(lastNotifiedSeverity.keys) where visibleByAgent[trackedAgent] == nil {
            lastNotifiedSeverity.removeValue(forKey: trackedAgent)
        }

        var emitted: [ThresholdAlert] = []

        for usage in snapshot.visibleAgents {
            guard let highestWindow = usage.rateLimits.max(by: { $0.usedPercent < $1.usedPercent }) else {
                lastNotifiedSeverity.removeValue(forKey: usage.agent)
                continue
            }

            let currentSeverity = LimitSeverity.from(usedPercent: highestWindow.usedPercent)
            let previousSeverity = lastNotifiedSeverity[usage.agent] ?? .normal

            if currentSeverity == .normal {
                lastNotifiedSeverity.removeValue(forKey: usage.agent)
                continue
            }

            guard currentSeverity > previousSeverity else {
                continue
            }

            lastNotifiedSeverity[usage.agent] = currentSeverity
            let alert = makeAlert(agent: usage.agent, window: highestWindow, severity: currentSeverity)
            emitted.append(alert)
            await deliver(alert)
        }

        return emitted
    }

    public func reset() {
        lastNotifiedSeverity.removeAll()
    }

    public func reset(agent: AgentKind) {
        lastNotifiedSeverity.removeValue(forKey: agent)
    }

    private func makeAlert(
        agent: AgentKind,
        window: RateLimitWindow,
        severity: LimitSeverity
    ) -> ThresholdAlert {
        let percentText = "\(Int(window.usedPercent.rounded()))%"
        let title: String
        switch severity {
        case .critical:
            title = "\(agent.displayName) rate limit critical"
        case .warning:
            title = "\(agent.displayName) approaching rate limit"
        case .normal:
            title = "\(agent.displayName) usage update"
        }

        let body = "\(agent.displayName) reached \(percentText) of its \(window.label) limit."
        return ThresholdAlert(
            agent: agent,
            severity: severity,
            usedPercent: window.usedPercent,
            windowLabel: window.label,
            title: title,
            body: body
        )
    }
}
