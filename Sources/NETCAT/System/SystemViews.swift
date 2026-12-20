import AppKit
import SwiftUI

private extension UsageLevel {
    var color: Color {
        switch self {
        case .normal: .accentColor
        case .warning: .orange
        case .critical: .red
        }
    }
}

private extension MemoryPressure {
    var color: Color {
        switch self {
        case .normal: .green
        case .warning: .yellow
        case .critical: .red
        }
    }
}

private enum Thresholds {
    static func cpu(_ f: Double) -> Color { UsageLevel.of(f, warn: 0.7, critical: 0.9).color }
    static func memory(_ f: Double) -> Color { UsageLevel.of(f, warn: 0.8, critical: 0.92).color }
    static func disk(_ f: Double) -> Color { UsageLevel.of(f, warn: 0.85, critical: 0.95).color }
    static func temp(_ celsius: Double) -> Color { celsius >= 95 ? .red : celsius >= 80 ? .orange : .accentColor }
}

// MARK: - Overview rings

/// Overview row of CPU / RAM / Disk rings.
struct SystemRings: View {
    @ObservedObject private var monitor = AppModel.shared.system

    var body: some View {
        let cpu = monitor.cpu?.total, mem = monitor.memory, disk = monitor.disk
        Card(title: "System", systemImage: "cpu") {
            HStack(alignment: .top) {
                StatRing(fraction: cpu ?? 0, label: "CPU", value: cpu.map(Fmt.percent) ?? "–",
                         systemImage: "cpu", color: Thresholds.cpu(cpu ?? 0))
                StatRing(fraction: mem?.usedFraction ?? 0, label: "Memory", value: mem.map { SystemParse.memory($0.used) } ?? "–",
                         systemImage: "memorychip", color: Thresholds.memory(mem?.usedFraction ?? 0))
                StatRing(fraction: disk?.usedFraction ?? 0, label: "Disk", value: disk.map { "\(Fmt.bytes($0.available)) free" } ?? "–",
                         systemImage: "internaldrive", color: Thresholds.disk(disk?.usedFraction ?? 0))
                if let hot = monitor.temps?.cpuHot {
                    StatRing(fraction: hot / 110, label: "CPU temp", value: Fmt.temp(hot),
                             systemImage: "thermometer.medium", color: Thresholds.temp(hot))
                }
            }
            .animation(.smooth, value: monitor.cpu)
            .animation(.smooth, value: monitor.memory)
        }
    }
}

// MARK: - System tab

struct SystemView: View {
    @ObservedObject private var monitor = AppModel.shared.system

    var body: some View {
        VStack(spacing: 12) {
            CPUCard(monitor: monitor)
            TemperatureCard(monitor: monitor)
            MemoryCard(monitor: monitor)
            DiskCard(monitor: monitor)
            TopAppsCard(monitor: monitor)
            StorageCard(monitor: monitor)
        }
    }
}

private struct CPUCard: View {
    @ObservedObject var monitor: SystemMonitor

    var body: some View {
        let usage = monitor.cpu
        let color = Thresholds.cpu(usage?.total ?? 0)
        Card(title: "CPU", systemImage: "cpu") {
            HStack(alignment: .firstTextBaseline) {
                Text(usage.map { Fmt.percent($0.total) } ?? "–")
                    .font(.system(size: 34, weight: .semibold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText())
                    .foregroundStyle(color)
                Spacer()
                if let usage {
                    VStack(alignment: .trailing, spacing: 2) {
                        split("User", usage.user, "person.fill")
                        split("System", usage.system, "gearshape.fill")
                    }
                }
            }
            if monitor.cpuHistory.count > 1 {
                Sparkline(values: monitor.cpuHistory, color: color)
                    .frame(height: 44)
                    .accessibilityHidden(true)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 44)
            }
            if monitor.thermal != .nominal { ThermalChip(state: monitor.thermal) }
            StatRow(label: "Uptime", value: SystemParse.uptime(monitor.uptime), systemImage: "clock")
        }
        .animation(.smooth, value: usage)
        .accessibilityElement(children: .contain)
    }

    private func split(_ label: String, _ value: Double, _ icon: String) -> some View {
        Label {
            Text("\(label) \(Fmt.percent(value))").monospacedDigit().contentTransition(.numericText())
        } icon: {
            Image(systemName: icon).foregroundStyle(.secondary)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityLabel("\(label) \(Fmt.percent(value))")
    }
}

private struct TemperatureCard: View {
    @ObservedObject var monitor: SystemMonitor
    @AppStorage(Pref.fahrenheit) private var fahrenheit = false // re-render on unit change
    @State private var showAll = false

    var body: some View {
        if let reading = monitor.temps, let hot = reading.cpuHot {
            Card(title: "Temperatures", systemImage: "thermometer.medium") {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(Fmt.temp(hot))
                            .font(.system(size: 34, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(Thresholds.temp(hot))
                        Text("Hottest CPU core").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    thermalState
                }
                if monitor.tempHistory.count > 1 {
                    Sparkline(values: monitor.tempHistory, color: Thresholds.temp(hot))
                        .frame(height: 36)
                        .accessibilityHidden(true)
                }
                VStack(spacing: 6) {
                    ForEach(reading.groups, id: \.group) { row in
                        HStack(spacing: 8) {
                            Image(systemName: row.group.icon).foregroundStyle(.secondary).frame(width: 18)
                            Text(row.group.label).foregroundStyle(.secondary)
                            Spacer()
                            Text("avg \(Fmt.temp(row.stat.average, unit: false))").foregroundStyle(.secondary).monospacedDigit()
                            Text(Fmt.temp(row.stat.max)).monospacedDigit().foregroundStyle(Thresholds.temp(row.stat.max))
                                .frame(minWidth: 46, alignment: .trailing)
                        }
                        .font(.callout)
                        .accessibilityElement(children: .combine)
                    }
                    ForEach(reading.fans) { fan in
                        StatRow(label: reading.fans.count > 1 ? "Fan \(fan.id + 1)" : "Fan",
                                value: String(format: "%.0f rpm", fan.rpm) + (fan.maxRPM.map { String(format: " / %.0f", $0) } ?? ""),
                                systemImage: "fan")
                    }
                }
                DisclosureGroup("All sensors (\(reading.sensors.count))", isExpanded: $showAll) {
                    VStack(spacing: 3) {
                        ForEach(reading.sensors) { s in
                            HStack {
                                Text(s.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(Fmt.temp(s.celsius)).monospacedDigit()
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 4)
                }
                .font(.caption)
            }
        }
    }

    @ViewBuilder private var thermalState: some View {
        if monitor.thermal == .nominal {
            Chip(text: "Thermal: Normal", systemImage: "checkmark.circle.fill", color: .green)
        } else {
            ThermalChip(state: monitor.thermal)
        }
    }
}

private struct ThermalChip: View {
    var state: ProcessInfo.ThermalState

    var body: some View {
        switch state {
        case .fair: Chip(text: "Thermal: Fair", systemImage: "thermometer.medium", color: .yellow)
        case .serious: Chip(text: "Thermal: Serious", systemImage: "thermometer.high", color: .orange)
        case .critical: Chip(text: "Thermal: Critical", systemImage: "flame.fill", color: .red)
        default: EmptyView()
        }
    }
}

private struct MemoryCard: View {
    @ObservedObject var monitor: SystemMonitor

    var body: some View {
        Card(title: "Memory", systemImage: "memorychip") {
            if let m = monitor.memory {
                let seg = m.segments
                HStack(alignment: .firstTextBaseline) {
                    Text(SystemParse.memory(m.used))
                        .font(.system(size: 24, weight: .semibold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText())
                        .foregroundStyle(Thresholds.memory(m.usedFraction))
                    Text("of \(SystemParse.memory(m.total))").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    if let p = monitor.pressure { Chip(text: "Pressure: \(p.label)", systemImage: "gauge.with.dots.needle.33percent", color: p.color) }
                }
                SegmentedBar(segments: [
                    .init(id: "app", fraction: seg.app, color: .accentColor),
                    .init(id: "wired", fraction: seg.wired, color: .orange),
                    .init(id: "compressed", fraction: seg.compressed, color: .purple),
                    .init(id: "free", fraction: seg.free, color: Color.secondary.opacity(0.2)),
                ])
                .accessibilityLabel("Memory breakdown")
                .accessibilityValue("App \(SystemParse.memory(m.app)), wired \(SystemParse.memory(m.wired)), compressed \(SystemParse.memory(m.compressed)), free \(SystemParse.memory(m.free))")
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 4) {
                    LegendItem(color: .accentColor, label: "App", value: SystemParse.memory(m.app))
                    LegendItem(color: .orange, label: "Wired", value: SystemParse.memory(m.wired))
                    LegendItem(color: .purple, label: "Compressed", value: SystemParse.memory(m.compressed))
                    LegendItem(color: Color.secondary.opacity(0.35), label: "Free", value: SystemParse.memory(m.free))
                }
                StatRow(label: "Swap used", value: m.swapTotal == 0 ? "None" : "\(SystemParse.memory(m.swapUsed)) of \(SystemParse.memory(m.swapTotal))", systemImage: "arrow.left.arrow.right")
            } else {
                SamplingPlaceholder()
            }
        }
        .animation(.smooth, value: monitor.memory)
    }
}

private struct DiskCard: View {
    @ObservedObject var monitor: SystemMonitor

    var body: some View {
        Card(title: "Disk", systemImage: "internaldrive") {
            if let d = monitor.disk {
                let color = Thresholds.disk(d.usedFraction)
                HStack(alignment: .firstTextBaseline) {
                    Text(Fmt.bytes(d.used))
                        .font(.system(size: 24, weight: .semibold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText())
                        .foregroundStyle(color)
                    Text("of \(Fmt.bytes(d.total))").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Fmt.bytes(d.available)) free").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
                SegmentedBar(segments: [
                    .init(id: "used", fraction: d.usedFraction, color: color),
                    .init(id: "free", fraction: 1 - d.usedFraction, color: Color.secondary.opacity(0.2)),
                ])
                .accessibilityLabel("Disk usage")
                .accessibilityValue("\(Fmt.bytes(d.used)) used of \(Fmt.bytes(d.total)), \(Fmt.bytes(d.available)) free")
            } else {
                SamplingPlaceholder()
            }
        }
        .animation(.smooth, value: monitor.disk)
    }
}

private struct TopAppsCard: View {
    enum Mode: String, CaseIterable { case cpu = "CPU", memory = "Memory" }
    @ObservedObject var monitor: SystemMonitor
    @State private var mode = Mode.cpu

    var body: some View {
        let apps = mode == .cpu ? monitor.topCPU : monitor.topMemory
        let value: (TopApp) -> Double = { mode == .cpu ? $0.cpu : Double($0.rssBytes) }
        let peak = max(apps.map(value).max() ?? 1, 1)
        Card(title: "Top apps", systemImage: "chart.bar.xaxis") {
            Picker("Sort by", selection: $mode.animation(.smooth)) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if apps.isEmpty {
                SamplingPlaceholder()
            } else {
                VStack(spacing: 8) {
                    ForEach(apps) { app in
                        TopAppRow(app: app,
                                  value: mode == .cpu ? String(format: "%.1f%%", app.cpu) : SystemParse.memory(app.rssBytes),
                                  fraction: value(app) / peak)
                    }
                }
                .animation(.smooth, value: apps.map(\.name))
            }
        }
    }
}

private struct TopAppRow: View {
    var app: TopApp
    var value: String
    var fraction: Double

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let icon = app.icon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: "gearshape.fill").foregroundStyle(.secondary).padding(3)
                }
            }
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(app.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text(value).monospacedDigit().contentTransition(.numericText()).foregroundStyle(.secondary)
                }
                .font(.callout)
                ProportionalBar(fraction: fraction)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(app.name), \(value)")
    }
}

private struct StorageCard: View {
    @ObservedObject var monitor: SystemMonitor
    @State private var showAll = false
    private let collapsedCount = 12

    var body: some View {
        let scan = monitor.scan
        let shown = showAll ? scan.items : Array(scan.items.prefix(collapsedCount))
        let peak = max(scan.items.first?.bytes ?? 1, 1)
        Card(title: "Storage", systemImage: "folder") {
            HStack {
                Button { monitor.scanFolders() } label: {
                    Label(scan.hasRun ? "Rescan folders" : "Scan folders", systemImage: "magnifyingglass")
                }
                .disabled(scan.isScanning)
                Spacer()
                if scan.isScanning {
                    Button { monitor.cancelScan() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.borderless)
                        .help("Cancel scan")
                        .accessibilityLabel("Cancel scan")
                }
            }
            if scan.isScanning {
                ProgressView(value: Double(scan.done), total: Double(max(scan.total, 1)))
                Text("Scanning \(min(scan.done + 1, scan.total)) of \(scan.total)…")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            if !scan.items.isEmpty {
                LazyVStack(spacing: 8) {
                    ForEach(shown) { item in
                        Button { NSWorkspace.shared.activateFileViewerSelecting([item.url]) } label: {
                            FolderRow(item: item, fraction: Double(item.bytes) / Double(peak))
                        }
                        .buttonStyle(.plain)
                        .help("Reveal in Finder")
                    }
                }
                .animation(.smooth, value: shown.map(\.id))
                if scan.items.count > collapsedCount {
                    Button(showAll ? "Show less" : "Show all \(scan.items.count)") { withAnimation(.smooth) { showAll.toggle() } }
                        .buttonStyle(.borderless).font(.caption)
                }
                if !scan.isScanning {
                    Text("\(scan.wasCancelled ? "Partial: " : "")\(Fmt.bytes(scan.totalBytes)) across \(scan.items.count) items")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            } else if !scan.isScanning {
                Label(scan.hasRun ? "Nothing found." : "See which items in your home folder use the most space.", systemImage: "folder.badge.questionmark")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Text("Scanning Desktop, Documents and Downloads may trigger macOS privacy prompts.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }
}

private struct FolderRow: View {
    var item: FolderSize
    var fraction: Double

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.isDirectory ? "folder.fill" : "doc.fill")
                .foregroundStyle(Color.accentColor).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text(Fmt.bytes(item.bytes)).monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.callout)
                ProportionalBar(fraction: fraction)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.name), \(Fmt.bytes(item.bytes)). Reveal in Finder")
    }
}

// MARK: - Building blocks

private struct Chip: View {
    var text: String
    var systemImage: String
    var color: Color

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
            .animation(.smooth, value: color)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
    }
}

private struct SamplingPlaceholder: View {
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Sampling…").font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 32)
    }
}

private struct LegendItem: View {
    var color: Color
    var label: String
    var value: String

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).foregroundStyle(.secondary)
            Text(value).monospacedDigit().contentTransition(.numericText())
        }
        .font(.caption)
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(value)")
    }
}

private struct SegmentedBar: View {
    struct Segment: Identifiable { var id: String; var fraction: Double; var color: Color }
    var segments: [Segment]
    var height: CGFloat = 10

    var body: some View {
        GeometryReader { geo in
            let visible = segments.filter { $0.fraction > 0.002 }
            let gaps = CGFloat(max(visible.count - 1, 0)) * 1.5
            HStack(spacing: 1.5) {
                ForEach(visible) { s in
                    s.color.frame(width: max(0, (geo.size.width - gaps) * CGFloat(min(s.fraction, 1))))
                }
            }
            .frame(width: geo.size.width, alignment: .leading)
        }
        .frame(height: height)
        .clipShape(Capsule())
        .animation(.smooth, value: segments.map(\.fraction))
    }
}

private struct ProportionalBar: View {
    var fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.accentColor.opacity(0.15))
                Capsule().fill(Color.accentColor.gradient)
                    .frame(width: max(3, geo.size.width * CGFloat(min(max(fraction, 0), 1))))
            }
        }
        .frame(height: 4)
        .animation(.smooth, value: fraction)
        .accessibilityHidden(true)
    }
}
