import SwiftUI
import Charts
import LoopTuneKit

/// Total daily insulin across the selected run's window: per-day basal and
/// bolus, and the averages across those days.
struct DailyInsulinView: View {
    let report: DailyInsulinReport?

    var body: some View {
        if let report {
            DailyInsulinReportView(report: report)
        } else {
            ContentUnavailableView {
                Label("No daily insulin in this analysis", systemImage: "syringe")
            } description: {
                Text("This analysis was saved before daily insulin was added. Run Analyze again to include it.")
            }
        }
    }
}

private struct DailyInsulinReportView: View {
    let report: DailyInsulinReport
    @State private var selection = Set<String>()

    /// Newest first, the analysis day on top.
    private var rows: [DailyInsulinTotal] {
        ([report.today].compactMap { $0 } + report.days.reversed())
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                averageTiles
                DailyInsulinChart(report: report)
                table
            }
            .padding(24)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Daily insulin")
                .font(.title2.weight(.semibold))
            Text("\(report.days.count) complete days before this analysis · \(report.timeZone.identifier)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var averageTiles: some View {
        let total = report.averageTotal
        let basal = report.averageBasal
        let bolus = report.averageBolus
        return HStack(spacing: 16) {
            InsulinStatTile(
                title: "Average per day",
                value: total,
                detail: "\(report.averagedDays.count) day\(report.averagedDays.count == 1 ? "" : "s") with data"
            )
            InsulinStatTile(title: "Average basal", value: basal, detail: share(basal, of: total))
            InsulinStatTile(title: "Average bolus", value: bolus, detail: share(bolus, of: total))
            InsulinStatTile(
                title: analysisDayTitle,
                value: report.today?.total,
                detail: report.today.map { "00:00–\(time(of: $0.end)) · \(Self.percent($0.basal, of: $0.total)) basal" } ?? "—"
            )
        }
    }

    /// "Today so far" for a run made today, otherwise the run's date.
    private var analysisDayTitle: String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = report.timeZone
        if calendar.isDate(report.generatedAt, inSameDayAs: Date()) { return "Today so far" }
        var style = Date.FormatStyle().month(.abbreviated).day()
        style.timeZone = report.timeZone
        return "\(report.generatedAt.formatted(style)) until analysis"
    }

    private func time(of date: Date) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = report.timeZone
        return date.formatted(style)
    }

    private func share(_ part: Double?, of total: Double?) -> String {
        guard let part, let total else { return "—" }
        return "\(Self.percent(part, of: total)) of total"
    }

    static func percent(_ part: Double, of total: Double) -> String {
        guard total > 0 else { return "—" }
        return String(format: "%.0f%%", part / total * 100)
    }

    private var footer: String {
        guard let total = report.averageTotal, let basal = report.averageBasal, let bolus = report.averageBolus else {
            return "No complete day with insulin data in this window."
        }
        return String(
            format: "%d-day average: total %.1f U · basal %.1f U · bolus %.1f U",
            report.averagedDays.count, total, basal, bolus
        )
    }

    private var table: some View {
        TableCard(
            title: "Per day (U)",
            subtitle: "Basal counts temp basals and suspends, and your scheduled rate whenever no temp basal was running. Many scheduled hours can also mean missing uploads.",
            footer: footer
        ) {
            Table(rows, selection: $selection) {
                TableColumn("Day") { day in
                    HStack(spacing: 6) {
                        Text(dayLabel(day))
                        if day.isPartial {
                            Text("until \(time(of: day.end))").font(.caption).foregroundStyle(.secondary)
                        } else if !day.hasDoseData {
                            Text("no data").font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                }
                .width(min: 120, ideal: 140)

                TableColumn("Total") { day in
                    Text(String(format: "%.1f", day.total))
                        .fontWeight(.semibold)
                        .foregroundStyle(day.hasDoseData ? .primary : .tertiary)
                        .numericCell()
                }
                .width(min: 56, ideal: 64)

                TableColumn("Basal") { day in
                    Text(String(format: "%.1f", day.basal))
                        .foregroundStyle(day.hasDoseData ? .primary : .tertiary)
                        .numericCell()
                }
                .width(min: 56, ideal: 64)

                TableColumn("Bolus") { day in
                    Text(String(format: "%.1f", day.bolus))
                        .foregroundStyle(day.hasDoseData ? .primary : .tertiary)
                        .numericCell()
                }
                .width(min: 56, ideal: 64)

                TableColumn("Auto bolus") { day in
                    Text(String(format: "%.1f", day.automaticBolus))
                        .foregroundStyle(.secondary)
                        .numericCell()
                }
                .width(min: 72, ideal: 80)

                TableColumn("Basal %") { day in
                    Text(Self.percent(day.basal, of: day.total))
                        .foregroundStyle(.secondary)
                        .numericCell()
                }
                .width(min: 56, ideal: 64)

                TableColumn("Scheduled basal") { day in
                    Text(String(format: "%.1f h", day.scheduledBasalHours))
                        .foregroundStyle(.secondary)
                        .numericCell()
                }
                .width(min: 96, ideal: 108)
            }
            .resultsTable(rowCount: rows.count)
        }
    }

    private func dayLabel(_ day: DailyInsulinTotal) -> String {
        var style = Date.FormatStyle().weekday(.abbreviated).month(.abbreviated).day()
        style.timeZone = report.timeZone
        return day.start.formatted(style)
    }
}

private struct InsulinStatTile: View {
    let title: String
    let value: Double?
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value.map { String(format: "%.1f", $0) } ?? "—")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("U")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.quinary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.quaternary, lineWidth: 1)
        )
    }
}

/// Stacked basal + bolus bars per day, with the average total as a rule.
private struct DailyInsulinChart: View {
    let report: DailyInsulinReport
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedKey: String?

    private var allDays: [DailyInsulinTotal] {
        report.days + [report.today].compactMap { $0 }
    }

    private var hovered: DailyInsulinTotal? {
        guard let selectedKey else { return nil }
        return allDays.first { $0.date == selectedKey }
    }

    private var basalColor: Color { ChartPalette.pump(colorScheme) }
    private var bolusColor: Color { ChartPalette.tuned(colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Insulin per day (U)")
                .font(.subheadline.weight(.semibold))
            Text("The dashed line is the average across complete days with data. The analysis day is shown faded because it is incomplete.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Chart {
                ForEach(allDays) { day in
                    BarMark(x: .value("Day", day.date), y: .value("Units", day.basal))
                        .foregroundStyle(by: .value("Type", "Basal"))
                        .opacity(day.isPartial ? 0.45 : 1)
                    BarMark(x: .value("Day", day.date), y: .value("Units", day.bolus))
                        .foregroundStyle(by: .value("Type", "Bolus"))
                        .opacity(day.isPartial ? 0.45 : 1)
                }
                if let average = report.averageTotal {
                    RuleMark(y: .value("Average", average))
                        .foregroundStyle(.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .annotation(position: .top, alignment: .leading, spacing: 2) {
                            Text(String(format: "avg %.1f U", average))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                }
                if let hovered {
                    RuleMark(x: .value("Day", hovered.date))
                        .foregroundStyle(.clear)
                        .annotation(
                            position: .top,
                            spacing: 4,
                            overflowResolution: .init(x: .fit(to: .chart), y: .disabled)
                        ) {
                            ChartTooltip(title: title(for: hovered)) {
                                TooltipRow(color: basalColor, label: "Basal", value: String(format: "%.1f U", hovered.basal))
                                TooltipRow(color: bolusColor, label: "Bolus", value: String(format: "%.1f U", hovered.bolus))
                                TooltipRow(color: nil, label: "Total", value: String(format: "%.1f U", hovered.total))
                            }
                        }
                }
            }
            .chartForegroundStyleScale(["Basal": basalColor, "Bolus": bolusColor])
            .chartXSelection(value: $selectedKey)
            .chartXAxis {
                AxisMarks { value in
                    AxisValueLabel {
                        if let key = value.as(String.self) {
                            Text(shortLabel(key))
                        }
                    }
                }
            }
            .frame(height: 220)
        }
    }

    private func title(for day: DailyInsulinTotal) -> String {
        var style = Date.FormatStyle().weekday(.wide).month(.abbreviated).day()
        style.timeZone = report.timeZone
        return day.start.formatted(style) + (day.isPartial ? " (incomplete)" : "")
    }

    /// "yyyy-MM-dd" → day of month, which is unique within the window.
    private func shortLabel(_ key: String) -> String {
        guard let day = key.split(separator: "-").last, let number = Int(day) else { return key }
        return String(number)
    }
}
