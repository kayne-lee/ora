import Charts
import SwiftUI
import TokamakCore

struct SparklineView: View {
    let dailyTotals: [DailyUsage]
    var width: CGFloat = 76
    var height: CGFloat = 22

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    init(dailyTotals: [DailyUsage], width: CGFloat = 76, height: CGFloat = 22) {
        self.dailyTotals = dailyTotals
        self.width = width
        self.height = height
    }

    private struct BarPoint: Identifiable {
        let index: Int
        let tokens: Int
        let displayValue: Double
        let isToday: Bool

        var id: Int { index }
    }

    private var barPoints: [BarPoint] {
        let tokenCounts: [Int]
        if dailyTotals.isEmpty {
            tokenCounts = Array(repeating: 0, count: 7)
        } else {
            tokenCounts = dailyTotals.map(\.tokens.totalTokens)
        }

        let peak = tokenCounts.max() ?? 0
        let lastIndex = max(0, tokenCounts.count - 1)

        return tokenCounts.enumerated().map { index, count in
            let displayValue: Double
            if peak == 0 {
                displayValue = 1.0
            } else if count == 0 {
                displayValue = Double(peak) * 0.05
            } else {
                displayValue = max(Double(count), Double(peak) * 0.1)
            }
            return BarPoint(
                index: index,
                tokens: count,
                displayValue: displayValue,
                isToday: index == lastIndex
            )
        }
    }

    private var yDomainUpperBound: Double {
        let peak = dailyTotals.map(\.tokens.totalTokens).max() ?? 0
        return peak > 0 ? Double(peak) : 10.0
    }

    private var totalTokens: Int {
        dailyTotals.reduce(0) { $0 + $1.tokens.totalTokens }
    }

    private var dayCount: Int {
        dailyTotals.isEmpty ? 7 : dailyTotals.count
    }

    private var accessibilitySummary: String {
        if totalTokens == 0 {
            return "Last \(dayCount) days activity, no tokens recorded"
        }
        return "Last \(dayCount) days activity, \(TokenFormatter.compact(totalTokens)) total tokens"
    }

    var body: some View {
        let points = barPoints
        Chart(points) { point in
            BarMark(
                x: .value("Day", point.index),
                y: .value("Tokens", point.displayValue),
                width: .ratio(0.68)
            )
            .foregroundStyle(barStyle(for: point))
            .cornerRadius(1.5)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .chartYScale(domain: 0...yDomainUpperBound)
        .chartPlotStyle { plotArea in
            plotArea.background(.clear)
        }
        .frame(width: width, height: height)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: points.map(\.tokens))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    private func barStyle(for point: BarPoint) -> Color {
        let isHighContrast = contrast == .increased
        guard point.tokens > 0 else {
            return Color.secondary.opacity(isHighContrast ? 0.45 : 0.22)
        }
        if point.isToday {
            return Color.accentColor
        }
        return Color.accentColor.opacity(isHighContrast ? 0.8 : 0.55)
    }
}
