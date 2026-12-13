import SwiftUI
import TokamakCore

struct AgentCard: View {
    let agent: AgentUsage
    let range: UsageRange
    var now: Date = Date()

    @State private var isExpanded: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var hasDetails: Bool {
        !agent.topProjects.isEmpty || !agent.topModels.isEmpty
    }

    private var highContrast: Bool {
        colorSchemeContrast == .increased
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            headerSection

            if !agent.rateLimits.isEmpty {
                rateLimitsSection
            }

            subtitleSection

            if let warning = agent.formatWarning {
                warningBadge(warning)
            }

            if isExpanded && hasDetails {
                detailsSection
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(highContrast ? 0.08 : 0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(highContrast ? 0.30 : 0.08), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilitySummary)
        .accessibilityHint(hasDetails ? (isExpanded ? "Double-click to collapse details" : "Double-click to expand top projects and models") : "")
        .accessibilityAction {
            if hasDetails {
                toggleExpanded()
            }
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private var headerSection: some View {
        if hasDetails {
            Button(action: toggleExpanded) {
                headerRowContent
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
        } else {
            headerRowContent
        }
    }

    private var headerRowContent: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusDotColor)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)

            Image(systemName: agent.agent.symbolName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 14)
                .accessibilityHidden(true)

            Text(agent.agent.displayName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 8)

            Text(tokenSummaryText)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(agent.tokens.totalTokens > 0 ? .primary : .secondary)

            if hasDetails {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 12)
                    .accessibilityHidden(true)
            }
        }
    }

    private var rateLimitsSection: some View {
        let labelWidth = labelColumnWidth

        return VStack(alignment: .leading, spacing: 6) {
            ForEach(agent.rateLimits) { window in
                HStack(spacing: 8) {
                    Text(window.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: labelWidth, alignment: .leading)
                        .lineLimit(1)

                    CapsuleProgressBar(
                        percent: window.usedPercent,
                        severity: window.severity,
                        highContrast: highContrast,
                        reduceMotion: reduceMotion
                    )

                    Text("\(Int(window.usedPercent.rounded()))%")
                        .font(.caption.monospacedDigit().weight(window.severity == .normal ? .regular : .semibold))
                        .foregroundStyle(percentColor(for: window.severity))
                        .frame(minWidth: 30, alignment: .trailing)

                    if let resetsAt = window.resetsAt {
                        Text(ResetTimeFormatter.short(for: resetsAt, relativeTo: now))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var subtitleSection: some View {
        if !agent.hasActivity {
            Text(range == .today ? "No activity today" : "No activity")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if !subtitleParts.isEmpty {
            Text(subtitleParts.joined(separator: " · "))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func warningBadge(_ warning: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption2)
                .foregroundStyle(.orange)
            Text(warning)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.orange.opacity(highContrast ? 0.18 : 0.10))
        )
        .help(warning)
    }

    private var detailsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
                .opacity(0.6)

            if !agent.topProjects.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Top Projects")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)

                    ForEach(Array(agent.topProjects.prefix(5))) { project in
                        HStack(spacing: 8) {
                            Text(project.name)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 8)
                            Text(TokenFormatter.compact(project.tokens.totalTokens))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if !agent.topModels.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Top Models")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)

                    ForEach(Array(agent.topModels.prefix(5))) { model in
                        HStack(spacing: 8) {
                            Text(model.model)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 8)
                            Text(TokenFormatter.compact(model.tokens.totalTokens))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .padding(.top, 2)
    }

    // MARK: - Helpers

    private func toggleExpanded() {
        if reduceMotion {
            isExpanded.toggle()
        } else {
            withAnimation(.spring(duration: 0.25, bounce: 0.15)) {
                isExpanded.toggle()
            }
        }
    }

    private var tokenSummaryText: String {
        guard agent.tokens.totalTokens > 0 else { return "—" }
        return "\(TokenFormatter.compact(agent.tokens.totalTokens)) tok"
    }

    private var labelColumnWidth: CGFloat {
        let maxLength = agent.rateLimits.map(\.label.count).max() ?? 2
        if maxLength <= 3 {
            return 26
        }
        return min(68, CGFloat(maxLength) * 6.8)
    }

    private var subtitleParts: [String] {
        var parts: [String] = []
        if let cost = agent.estimatedCostUSD {
            parts.append("\(TokenFormatter.currency(cost)) est")
        }
        if let primaryModel = agent.primaryModelName {
            parts.append(primaryModel)
        }
        if agent.sessionCount > 0 {
            let noun = agent.sessionCount == 1 ? "session" : "sessions"
            parts.append("\(agent.sessionCount) \(noun)")
        }
        return parts
    }

    private var statusDotColor: Color {
        guard agent.hasActivity else {
            return Color.secondary.opacity(0.4)
        }
        switch agent.severity {
        case .normal:
            return .accentColor
        case .warning:
            return .orange
        case .critical:
            return .red
        }
    }

    private func percentColor(for severity: LimitSeverity) -> Color {
        switch severity {
        case .normal:
            return .primary
        case .warning:
            return .orange
        case .critical:
            return .red
        }
    }

    private var accessibilitySummary: String {
        guard agent.hasActivity else {
            return "\(agent.agent.displayName), no activity"
        }

        var segments: [String] = [agent.agent.displayName]

        for window in agent.rateLimits {
            let percent = Int(window.usedPercent.rounded())
            let windowName = ResetTimeFormatter.spokenWindowName(for: window)
            var limitPhrase = "\(percent) percent of \(windowName)"
            if let resetsAt = window.resetsAt {
                limitPhrase += ", \(ResetTimeFormatter.spoken(for: resetsAt, relativeTo: now))"
            }
            segments.append(limitPhrase)
        }

        if agent.tokens.totalTokens > 0 {
            segments.append("\(TokenFormatter.compact(agent.tokens.totalTokens)) tokens")
        }

        if let cost = agent.estimatedCostUSD {
            segments.append("estimated \(TokenFormatter.currency(cost))")
        }

        if let warning = agent.formatWarning {
            segments.append("warning: \(warning)")
        }

        return segments.joined(separator: ", ")
    }
}

private struct CapsuleProgressBar: View {
    let percent: Double
    let severity: LimitSeverity
    let highContrast: Bool
    let reduceMotion: Bool

    private var clampedFraction: CGFloat {
        CGFloat(min(max(percent, 0.0), 100.0) / 100.0)
    }

    private var fillColor: Color {
        switch severity {
        case .normal:
            return .accentColor
        case .warning:
            return .orange
        case .critical:
            return .red
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let fillWidth = max(clampedFraction > 0 ? 4 : 0, geometry.size.width * clampedFraction)
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(highContrast ? 0.22 : 0.12))

                if clampedFraction > 0 {
                    Capsule(style: .continuous)
                        .fill(fillColor)
                        .frame(width: min(geometry.size.width, fillWidth))
                        .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.0), value: percent)
                }
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

enum ResetTimeFormatter {
    static func short(for date: Date, relativeTo now: Date) -> String {
        let interval = date.timeIntervalSince(now)
        if interval <= 24 * 3600 {
            let rawTime = date.formatted(date: .omitted, time: .shortened)
            let compact = rawTime
                .replacingOccurrences(of: " AM", with: "am")
                .replacingOccurrences(of: " PM", with: "pm")
                .replacingOccurrences(of: "\u{202F}AM", with: "am")
                .replacingOccurrences(of: "\u{202F}PM", with: "pm")
            return "resets \(compact)"
        } else if interval <= 7 * 24 * 3600 {
            let weekday = date.formatted(.dateTime.weekday(.abbreviated))
            return "resets \(weekday)"
        } else {
            let day = date.formatted(.dateTime.month(.abbreviated).day())
            return "resets \(day)"
        }
    }

    static func spoken(for date: Date, relativeTo now: Date) -> String {
        let interval = date.timeIntervalSince(now)
        if interval <= 24 * 3600 {
            let time = date.formatted(date: .omitted, time: .shortened)
            return "resets at \(time)"
        } else if interval <= 7 * 24 * 3600 {
            let weekday = date.formatted(.dateTime.weekday(.wide))
            return "resets on \(weekday)"
        } else {
            let day = date.formatted(.dateTime.month(.wide).day())
            return "resets on \(day)"
        }
    }

    static func spokenWindowName(for window: RateLimitWindow) -> String {
        switch window.windowMinutes {
        case 300:
            return "5-hour limit"
        case 10_080:
            return "weekly limit"
        default:
            return "\(window.label) limit"
        }
    }
}
