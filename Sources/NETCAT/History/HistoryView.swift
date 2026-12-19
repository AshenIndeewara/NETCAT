import Charts
import SwiftUI

struct HistoryView: View {
    @EnvironmentObject private var history: HistoryStore
    @AppStorage("history.range") private var range = HistoryRange.today
    @AppStorage(Pref.dataCapEnabled) private var capEnabled = false
    @AppStorage(Pref.dataCapGB) private var capGB = 100.0
    @AppStorage(Pref.dataCapResetDay) private var resetDay = 1
    @State private var summary: HistorySummary?

    private struct ReloadKey: Equatable {
        var range: HistoryRange, version: Int, capEnabled: Bool, capGB: Double, resetDay: Int
    }

    var body: some View {
        VStack(spacing: 10) {
            Picker("Range", selection: $range) {
                ForEach(HistoryRange.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if let summary {
                if summary.totals.total == 0 {
                    EmptyStateView(
                        title: "No History Yet",
                        systemImage: "chart.bar.xaxis",
                        message: "History builds up as you use the network — check back in a few minutes."
                    )
                    .transition(.opacity)
                } else {
                    HistoryUsageCard(summary: summary)
                }
                if let cap = summary.cap { HistoryCapCard(cap: cap).transition(.opacity) }
                if summary.totals.total > 0 {
                    HistoryTopList(title: "Top Apps", systemImage: "macwindow", rows: summary.apps,
                                   emptyText: "No per-app traffic recorded for this period.")
                    HistoryTopList(title: "Top Domains", systemImage: "globe", rows: summary.domains,
                                   emptyText: "No per-host traffic recorded for this period.")
                }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 160)
            }
        }
        .animation(.smooth, value: summary)
        .task(id: ReloadKey(range: range, version: history.dataVersion, capEnabled: capEnabled, capGB: capGB, resetDay: resetDay)) {
            while !Task.isCancelled {
                let next = await history.summary(for: range)
                guard !Task.isCancelled else { return }
                summary = next
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }
}

// MARK: - Totals + chart

private struct HistoryUsageCard: View {
    var summary: HistorySummary
    @State private var selected: Date?

    private var selectedBucket: HistoryBucket? { summary.buckets.first { $0.start == selected } }

    var body: some View {
        Card {
            header
            chart
        }
    }

    private var header: some View {
        let counts = selectedBucket?.counts ?? summary.totals
        return VStack(alignment: .leading, spacing: 4) {
            Text(selectedBucket.map(label) ?? summary.range.caption)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
            Text(Fmt.bytes(counts.total))
                .font(.title2.weight(.semibold).monospacedDigit())
                .contentTransition(.numericText())
            HStack(spacing: 14) {
                figure(counts.down, "arrow.down.circle.fill", .accentColor, "downloaded")
                figure(counts.up, "arrow.up.circle.fill", .orange, "uploaded")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func figure(_ bytes: Int64, _ icon: String, _ color: Color, _ verb: String) -> some View {
        Label {
            Text(Fmt.bytes(bytes)).monospacedDigit().contentTransition(.numericText())
        } icon: {
            Image(systemName: icon).foregroundStyle(color)
        }
        .font(.callout)
        .accessibilityLabel("\(Fmt.bytes(bytes)) \(verb)")
    }

    private var chart: some View {
        Chart {
            ForEach(summary.buckets) { b in
                bar(b, "Download", b.counts.down)
                bar(b, "Upload", b.counts.up)
            }
        }
        .chartForegroundStyleScale(["Download": Color.accentColor, "Upload": Color.orange])
        .chartLegend(.hidden)
        .chartXScale(domain: (summary.buckets.first?.start ?? .now)...(summary.buckets.last?.end ?? .now))
        .chartXAxis {
            AxisMarks(values: .stride(by: axisStride.unit, count: axisStride.count)) { _ in
                AxisGridLine()
                AxisValueLabel(format: axisStride.format, centered: axisStride.count == 1)
            }
        }
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let v = value.as(Double.self) { Text(Fmt.bytes(Int64(v))).monospacedDigit() }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard case .active(let point) = phase, let plot = proxy.plotFrame,
                              let date: Date = proxy.value(atX: point.x - geo[plot].origin.x)
                        else { selected = nil; return }
                        selected = summary.buckets.first { $0.start <= date && date < $0.end }?.start
                    }
            }
        }
        .animation(.easeOut(duration: 0.15), value: selected)
        .frame(height: 150)
    }

    private func bar(_ b: HistoryBucket, _ series: String, _ bytes: Int64) -> some ChartContent {
        BarMark(x: .value("Time", b.start, unit: summary.range.unit), y: .value("Bytes", Double(bytes)))
            .foregroundStyle(by: .value("Direction", series))
            .cornerRadius(2)
            .opacity(selected == nil || selected == b.start ? 1 : 0.35)
            .accessibilityLabel("\(label(b)), \(series)")
            .accessibilityValue(Fmt.bytes(bytes))
    }

    private var axisStride: (unit: Calendar.Component, count: Int, format: Date.FormatStyle) {
        switch summary.range {
        case .today: (.hour, 6, .dateTime.hour())
        case .week: (.day, 1, .dateTime.weekday(.abbreviated))
        case .month: (.day, 7, .dateTime.month(.abbreviated).day())
        case .year: (.month, 1, .dateTime.month(.narrow))
        }
    }

    private func label(_ b: HistoryBucket) -> String {
        switch summary.range {
        case .today: "\(b.start.formatted(.dateTime.hour().minute())) – \(b.end.formatted(.dateTime.hour().minute()))"
        case .week, .month: b.start.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
        case .year: b.start.formatted(.dateTime.month(.wide).year())
        }
    }
}

// MARK: - Data cap

private struct HistoryCapCard: View {
    var cap: HistoryDataCap
    @AppStorage(Pref.dataCapWarnPercent) private var warnPercent = 80.0

    private var color: Color {
        cap.fraction >= 1 ? .red : cap.fraction >= warnPercent / 100 ? .orange : .accentColor
    }

    private var resetText: String {
        switch cap.daysUntilReset() {
        case ...1: "Resets tomorrow"
        case let n: "Resets in \(n) days"
        }
    }

    private var remainingText: String {
        cap.used > cap.cap ? "\(Fmt.bytes(cap.used - cap.cap)) over" : "\(Fmt.bytes(cap.cap - cap.used)) left"
    }

    var body: some View {
        Card(title: "Data Cap", systemImage: "gauge.with.needle") {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(Fmt.bytes(cap.used)).font(.title3.weight(.semibold).monospacedDigit())
                    .contentTransition(.numericText())
                Text("of \(Fmt.bytes(cap.cap))").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Text(Fmt.percent(cap.fraction)).font(.callout.weight(.semibold).monospacedDigit())
                    .foregroundStyle(color)
                    .contentTransition(.numericText())
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(color.opacity(0.15))
                    Capsule().fill(color.gradient)
                        .frame(width: cap.fraction > 0 ? max(8, geo.size.width * min(1, cap.fraction)) : 0)
                    Rectangle().fill(.secondary.opacity(0.6))
                        .frame(width: 1.5, height: 12)
                        .offset(x: geo.size.width * min(1, warnPercent / 100) - 0.75)
                        .help("Warning at \(Int(warnPercent))%")
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 12)
            HStack {
                Label(resetText, systemImage: "calendar")
                Spacer()
                Text(remainingText).monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .animation(.smooth, value: cap)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Data cap")
        .accessibilityValue("\(Fmt.bytes(cap.used)) of \(Fmt.bytes(cap.cap)) used, \(Fmt.percent(cap.fraction)). \(remainingText). \(resetText).")
    }
}

// MARK: - Top lists

private struct HistoryTopList: View {
    var title: String
    var systemImage: String
    var rows: [HistoryUsageRow]
    var emptyText: String

    var body: some View {
        Card(title: title, systemImage: systemImage) {
            if rows.isEmpty {
                Text(emptyText).font(.callout).foregroundStyle(.secondary)
            } else {
                let maxTotal = Double(max(rows.map(\.counts.total).max() ?? 1, 1))
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(row.name).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 8)
                            Text(Fmt.bytes(row.counts.total)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(.callout)
                        GeometryReader { geo in
                            let width = geo.size.width * Double(row.counts.total) / maxTotal
                            let downShare = row.counts.total > 0 ? Double(row.counts.down) / Double(row.counts.total) : 0
                            ZStack(alignment: .leading) {
                                Capsule().fill(.quaternary)
                                HStack(spacing: 0) {
                                    Rectangle().fill(Color.accentColor).frame(width: width * downShare)
                                    Rectangle().fill(Color.orange).frame(width: width * (1 - downShare))
                                }
                                .clipShape(Capsule())
                            }
                        }
                        .frame(height: 5)
                    }
                    .help("↓ \(Fmt.bytes(row.counts.down))   ↑ \(Fmt.bytes(row.counts.up))")
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(row.name)
                    .accessibilityValue("\(Fmt.bytes(row.counts.down)) downloaded, \(Fmt.bytes(row.counts.up)) uploaded")
                }
            }
        }
    }
}
