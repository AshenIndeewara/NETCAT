import AppKit
import SwiftUI

/// Overview cards: Wi-Fi health, ping monitor, and public IP / VPN.
struct HealthCards: View {
    @EnvironmentObject var health: NetworkHealthMonitor
    @AppStorage(Pref.graphStyle) private var graphStyle = GraphStyle.line.rawValue
    @State private var showWiFiDetails = false
    @State private var copiedIP = false

    var body: some View {
        VStack(spacing: 10) {
            wifiCard
            connectionCard
        }
    }

    // MARK: - Wi-Fi Card

    private var wifiCard: some View {
        Card(title: "Wi-Fi", systemImage: "wifi") {
            if let wifi = health.wifi, wifi.isConnected {
                connectedWiFiContent(wifi)
            } else if let wifi = health.wifi, !wifi.powerOn {
                HStack(spacing: 8) {
                    Image(systemName: "wifi.slash").foregroundStyle(.secondary)
                    Text("Wi-Fi is turned off").font(.callout).foregroundStyle(.secondary)
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "wifi.slash").foregroundStyle(.secondary)
                    Text("Not connected to Wi-Fi").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func connectedWiFiContent(_ wifi: WiFiSnapshot) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi", variableValue: wifi.signalFraction)
                .font(.title3.weight(.semibold))
                .foregroundStyle(signalColor(wifi.signalQuality))
                .frame(width: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                if let ssid = wifi.ssid {
                    Text(ssid)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Text("Grant Location to show the network name")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                HStack(spacing: 6) {
                    Text("Ch \(wifi.channelNumber) · \(wifi.channelBand.rawValue)")
                    if wifi.transmitRate > 0 {
                        Text("·")
                        Label("\(Int(wifi.transmitRate.rounded())) Mbps", systemImage: "antenna.radiowaves.left.and.right")
                            .labelStyle(.titleAndIcon)
                            .monospacedDigit()
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 1) {
                Text(wifi.signalQuality.rawValue)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(signalColor(wifi.signalQuality))
                Text("\(wifi.rssi) dBm")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(wifiAccessibilityLabel(wifi))

        Divider()

        Button {
            withAnimation(.smooth) { showWiFiDetails.toggle() }
        } label: {
            HStack {
                Text("Details & nearby networks")
                    .font(.caption.weight(.medium))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .rotationEffect(.degrees(showWiFiDetails ? 90 : 0))
            }
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(showWiFiDetails ? "Hide Wi-Fi details" : "Show Wi-Fi details")

        if showWiFiDetails {
            wifiDetailsContent(wifi)
                .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }

    @ViewBuilder
    private func wifiDetailsContent(_ wifi: WiFiSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                compactMetric("Noise", "\(wifi.noise) dBm")
                compactMetric("SNR", "\(wifi.snr) dB")
            }
            HStack(spacing: 12) {
                compactMetric("Width", wifi.channelWidth)
                compactMetric("Security", wifi.security)
            }
            compactMetric("Interface", wifi.interfaceName)

            Divider().padding(.vertical, 2)

            HStack {
                Label("Nearby networks", systemImage: "dot.radiowaves.left.and.right")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if health.isScanningNearby {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Scan") { health.scanNearbyNetworks() }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                }
            }

            if let advice = health.channelAdvice {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "lightbulb.fill")
                        .font(.caption)
                        .foregroundStyle(.yellow)
                    Text(advice)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if let error = health.nearbyScanError {
                Text(error).font(.caption2).foregroundStyle(.red)
            }

            if !health.nearbyNetworks.isEmpty {
                VStack(spacing: 4) {
                    ForEach(health.nearbyNetworks.prefix(8)) { net in
                        HStack(spacing: 6) {
                            Image(systemName: "wifi", variableValue: net.signalFraction)
                                .font(.caption)
                                .foregroundStyle(signalColor(HealthLogic.signalQuality(rssi: net.rssi)))
                                .frame(width: 16)
                            Text(net.ssid ?? "Hidden Network")
                                .font(.caption)
                                .foregroundStyle(net.ssid == nil ? .secondary : .primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer()
                            Text("Ch \(net.channel) · \(net.band.rawValue)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text("\(net.rssi) dBm")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 48, alignment: .trailing)
                        }
                    }
                    if health.nearbyNetworks.count > 8 {
                        Text("+\(health.nearbyNetworks.count - 8) more networks")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
            }
        }
        .padding(.top, 2)
    }

    private func compactMetric(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit().contentTransition(.numericText())
        }
        .font(.caption)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Connection Card

    private var connectionCard: some View {
        Card(title: "Connection", systemImage: "globe") {
            HStack(spacing: 10) {
                pingMetric(
                    label: "Gateway",
                    value: formatMs(health.latestGatewayMs, available: health.route.gateway != nil),
                    icon: "wifi.router",
                    color: .secondary
                )
                Divider().frame(height: 26)
                pingMetric(
                    label: health.latencyTarget,
                    value: formatMs(health.latestInternetMs, available: health.isOnline),
                    icon: "globe",
                    color: .accentColor
                )
                Spacer(minLength: 0)
                lossBadge
            }

            if !health.internetHistory.isEmpty {
                Sparkline(
                    values: health.internetSparkline,
                    color: .accentColor,
                    style: GraphStyle(rawValue: graphStyle) ?? .line,
                    fill: true
                )
                .frame(height: 30)
                .accessibilityHidden(true)
            }

            HStack(spacing: 6) {
                Image(systemName: diagnosisIcon(health.diagnosis.severity))
                    .font(.caption)
                    .foregroundStyle(diagnosisColor(health.diagnosis.severity))
                Text(health.diagnosis.message)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer()
            }
            .accessibilityElement(children: .combine)

            Divider()

            publicIPSection
        }
    }

    private func pingMetric(label: String, value: String, icon: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 0) {
                Text(value)
                    .font(.callout.monospacedDigit().weight(.semibold))
                    .contentTransition(.numericText())
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label) ping \(value)")
    }

    private var lossBadge: some View {
        let loss = health.combinedLoss
        let hasLoss = loss > 0
        return Text("\(Fmt.percent(loss)) loss")
            .font(.caption2.monospacedDigit().weight(.medium))
            .foregroundStyle(hasLoss ? .orange : .secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background((hasLoss ? Color.orange.opacity(0.14) : Color.secondary.opacity(0.1)), in: Capsule())
            .contentTransition(.numericText())
            .accessibilityLabel("Packet loss \(Fmt.percent(loss))")
    }

    @ViewBuilder
    private var publicIPSection: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: "globe")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let ip = health.publicIP?.ip {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(ip, forType: .string)
                        withAnimation(.snappy) { copiedIP = true }
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            withAnimation(.snappy) { copiedIP = false }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(ip).font(.callout.monospacedDigit().weight(.medium))
                            Image(systemName: copiedIP ? "checkmark" : "doc.on.doc")
                                .font(.caption2)
                                .foregroundStyle(copiedIP ? .green : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("Copy public IP")
                    .accessibilityLabel("Public IP \(ip), copy")
                } else if !health.isOnline {
                    Text("Offline").font(.callout).foregroundStyle(.secondary)
                } else if health.isFetchingPublicIP {
                    Text("Looking up IP…").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Unavailable").font(.caption).foregroundStyle(.secondary)
                }

                Spacer()

                if health.route.isVPN {
                    Label("VPN", systemImage: "lock.shield.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.15), in: Capsule())
                        .accessibilityLabel("VPN connected")
                }
            }

            if let info = health.publicIP {
                let subtitle = [info.isp, info.location].compactMap { $0 }.joined(separator: " · ")
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
    }

    // MARK: - Formatting & Colors

    private func formatMs(_ ms: Double?, available: Bool) -> String {
        guard available else { return "—" }
        guard let ms else { return "Timeout" }
        return ms >= 100 ? String(format: "%.0f ms", ms) : String(format: "%.1f ms", ms)
    }

    private func signalColor(_ quality: SignalQuality) -> Color {
        switch quality {
        case .excellent: .green
        case .good: .accentColor
        case .fair: .orange
        case .poor: .red
        }
    }

    private func diagnosisIcon(_ severity: DiagnosisSeverity) -> String {
        switch severity {
        case .healthy: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .poor: "xmark.circle.fill"
        case .pending: "ellipsis.circle"
        }
    }

    private func diagnosisColor(_ severity: DiagnosisSeverity) -> Color {
        switch severity {
        case .healthy: .green
        case .warning: .orange
        case .poor: .red
        case .pending: .secondary
        }
    }

    private func wifiAccessibilityLabel(_ wifi: WiFiSnapshot) -> String {
        let name = wifi.ssid ?? "Network name hidden"
        return "Wi-Fi \(name), \(wifi.signalQuality.rawValue) signal, \(wifi.rssi) dBm, channel \(wifi.channelNumber) \(wifi.channelBand.rawValue)"
    }
}
