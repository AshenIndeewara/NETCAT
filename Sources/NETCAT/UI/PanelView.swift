import SwiftUI

enum PanelTab: String, CaseIterable, Identifiable {
    case overview, traffic, devices, system, history
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var icon: String {
        switch self {
        case .overview: "gauge.with.dots.needle.67percent"
        case .traffic: "arrow.up.arrow.down"
        case .devices: "wifi.router"
        case .system: "cpu"
        case .history: "chart.xyaxis.line"
        }
    }
}

struct PanelView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openSettings) private var openSettings
    @State private var tab: PanelTab = .overview
    @State private var showingSpeedTest = false
    @Namespace private var tabNS

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Divider()
            Group {
                if showingSpeedTest {
                    VStack(alignment: .leading, spacing: 8) {
                        Button { withAnimation(.smooth) { showingSpeedTest = false } } label: {
                            Label("Back", systemImage: "chevron.left")
                        }.buttonStyle(.borderless)
                        SpeedTestView()
                    }
                    .padding(12)
                    .frame(maxHeight: .infinity, alignment: .top)
                } else {
                    ScrollView {
                        content.padding(12)
                    }
                    .id(tab)
                    .transition(.opacity)
                }
            }
            .frame(maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(width: 380, height: 560)
        .background(.regularMaterial)
        .onAppear { model.isPanelVisible = true }
        .onDisappear { model.isPanelVisible = false }
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .overview: OverviewView()
        case .traffic: TrafficView()
        case .devices: DevicesView()
        case .system: SystemView()
        case .history: HistoryView()
        }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(Array(PanelTab.allCases.enumerated()), id: \.element) { index, t in
                Button {
                    withAnimation(.snappy) { tab = t; showingSpeedTest = false }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: t.icon).font(.system(size: 14, weight: .medium))
                            .symbolEffect(.bounce, value: tab == t)
                        Text(t.title).font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .foregroundStyle(tab == t ? Color.accentColor : .secondary)
                    .background {
                        if tab == t {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.accentColor.opacity(0.14))
                                .matchedGeometryEffect(id: "tab", in: tabNS)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                .help("\(t.title) (⌘\(index + 1))")
                .accessibilityLabel(t.title)
            }
        }
        .padding(8)
    }

    private var footer: some View {
        HStack {
            Button { withAnimation(.smooth) { showingSpeedTest = true } } label: {
                Label("Speed Test", systemImage: "speedometer")
            }
            Spacer()
            Button { SettingsWindow.show(openSettings) } label: { Image(systemName: "gearshape") }
                .keyboardShortcut(",", modifiers: .command)
                .help("Settings (⌘,)")
                .accessibilityLabel("Settings")
            Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                .keyboardShortcut("q", modifiers: .command)
                .help("Quit NETCAT (⌘Q)")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

struct OverviewView: View {
    @EnvironmentObject private var speed: SpeedMonitor
    @AppStorage(Pref.graphStyle) private var graphStyle = GraphStyle.line.rawValue

    var body: some View {
        VStack(spacing: 10) {
            Card(title: "Network", systemImage: "network") {
                HStack {
                    speedFigure("Download", Fmt.rate(speed.downRate), "arrow.down.circle.fill", .accentColor)
                    speedFigure("Upload", Fmt.rate(speed.upRate), "arrow.up.circle.fill", .orange)
                }
                ZStack {
                    Sparkline(values: speed.downHistory, color: .accentColor, style: GraphStyle(rawValue: graphStyle) ?? .line)
                    Sparkline(values: speed.upHistory, color: .orange, style: .line, fill: false)
                }
                .frame(height: 56)
                .accessibilityHidden(true)
                HStack {
                    StatRow(label: "Session ↓", value: Fmt.bytes(speed.sessionDown))
                    Divider().frame(height: 14)
                    StatRow(label: "Session ↑", value: Fmt.bytes(speed.sessionUp))
                }
            }
            HealthCards()
            SystemRings()
        }
    }

    private func speedFigure(_ label: String, _ value: String, _ icon: String, _ color: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.title2).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 0) {
                Text(value).font(.title3.monospacedDigit().weight(.semibold)).contentTransition(.numericText())
                Text(label).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
