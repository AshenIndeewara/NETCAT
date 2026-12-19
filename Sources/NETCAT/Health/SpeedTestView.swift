import SwiftUI

/// Shown when the footer's Speed Test button is pressed.
struct SpeedTestView: View {
    @EnvironmentObject var health: NetworkHealthMonitor

    var body: some View {
        VStack(spacing: 14) {
            gaugeCard
            resultTiles
            actionButton
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Animated Gauge

    private var gaugeCard: some View {
        Card {
            VStack(spacing: 8) {
                ZStack {
                    SpeedArc(fraction: 1.0)
                        .stroke(Color.primary.opacity(0.1), style: StrokeStyle(lineWidth: 12, lineCap: .round))

                    SpeedArc(fraction: gaugeFraction)
                        .stroke(
                            gaugeColor.gradient,
                            style: StrokeStyle(lineWidth: 12, lineCap: .round)
                        )
                        .animation(.smooth(duration: 0.25), value: gaugeFraction)

                    VStack(spacing: 2) {
                        Text(gaugeNumberText)
                            .font(.system(size: 32, weight: .bold, design: .rounded).monospacedDigit())
                            .contentTransition(.numericText())
                        Text(gaugeUnitText)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        if let secondaryText = gaugeSecondaryText {
                            Text(secondaryText)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .contentTransition(.numericText())
                        }
                    }
                    .offset(y: 6)
                }
                .frame(width: 176, height: 140)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(health.speedTestPhase.label), \(gaugeNumberText) \(gaugeUnitText)")

                VStack(spacing: 6) {
                    Text(phaseSubtitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(isFailed ? .red : .secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)

                    if health.speedTestPhase.isRunning {
                        ProgressView(value: health.speedTestProgress)
                            .tint(gaugeColor)
                            .frame(maxWidth: 180)
                            .animation(.smooth(duration: 0.2), value: health.speedTestProgress)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
    }

    // MARK: - Result Tiles

    private var resultTiles: some View {
        HStack(spacing: 8) {
            resultTile(
                title: "Ping",
                systemImage: "waveform.path.ecg",
                color: .green,
                primary: displayPing.map { String(format: "%.0f ms", $0) } ?? "—",
                secondary: displayPing != nil ? "Median" : " "
            )
            resultTile(
                title: "Download",
                systemImage: "arrow.down.circle.fill",
                color: .accentColor,
                primary: displayDown.map(formatMbps) ?? "—",
                secondary: displayDown.map(formatMBps) ?? " "
            )
            resultTile(
                title: "Upload",
                systemImage: "arrow.up.circle.fill",
                color: .orange,
                primary: displayUp.map(formatMbps) ?? "—",
                secondary: displayUp.map(formatMBps) ?? " "
            )
        }
    }

    private func resultTile(
        title: String,
        systemImage: String,
        color: Color,
        primary: String,
        secondary: String
    ) -> some View {
        VStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.callout.weight(.semibold))
                .foregroundStyle(color)
            Text(primary)
                .font(.callout.monospacedDigit().weight(.semibold))
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(secondary)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
                .lineLimit(1)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(primary) \(secondary.trimmingCharacters(in: .whitespaces))")
    }

    // MARK: - Action Button

    private var actionButton: some View {
        Group {
            if health.speedTestPhase.isRunning {
                Button(role: .destructive) {
                    health.cancelSpeedTest()
                } label: {
                    Label("Cancel", systemImage: "xmark.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            } else {
                Button {
                    health.startSpeedTest()
                } label: {
                    Label(displayDown == nil ? "Start Speed Test" : "Run Again", systemImage: "speedometer")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
    }

    // MARK: - Display Values

    private var showingSavedResult: Bool {
        health.speedTestPhase == .idle && health.speedTestDownMbps == nil && health.lastSpeedTest != nil
    }

    private var displayPing: Double? {
        health.speedTestPingMs ?? (showingSavedResult ? health.lastSpeedTest?.pingMs : nil)
    }

    private var displayDown: Double? {
        health.speedTestDownMbps ?? (showingSavedResult ? health.lastSpeedTest?.downloadMbps : nil)
    }

    private var displayUp: Double? {
        health.speedTestUpMbps ?? (showingSavedResult ? health.lastSpeedTest?.uploadMbps : nil)
    }

    private var isFailed: Bool {
        if case .failed = health.speedTestPhase { return true }
        return false
    }

    private var activeNumericValue: Double {
        switch health.speedTestPhase {
        case .latency, .download, .upload:
            health.speedTestLiveValue
        case .done:
            health.speedTestDownMbps ?? 0
        case .idle:
            health.lastSpeedTest?.downloadMbps ?? 0
        case .failed:
            0
        }
    }

    private var gaugeFraction: Double {
        switch health.speedTestPhase {
        case .latency:
            // Lower latency fills less; map 0...200ms onto 0.08...1.0
            return min(1.0, max(0.08, activeNumericValue / 200.0))
        case .download, .upload, .done:
            return logSpeedFraction(mbps: activeNumericValue)
        case .idle:
            return activeNumericValue > 0 ? logSpeedFraction(mbps: activeNumericValue) : 0.001
        case .failed:
            return 0.001
        }
    }

    /// Log scale maps 0...1000+ Mbps smoothly so both 25 Mbps and 800 Mbps read clearly.
    private func logSpeedFraction(mbps: Double) -> Double {
        guard mbps > 0 else { return 0.001 }
        return min(1.0, max(0.04, log10(mbps + 1) / log10(1001)))
    }

    private var gaugeColor: Color {
        switch health.speedTestPhase {
        case .latency: .green
        case .download: .accentColor
        case .upload: .orange
        case .done: .accentColor
        case .idle: .accentColor.opacity(0.75)
        case .failed: .red
        }
    }

    private var gaugeNumberText: String {
        switch health.speedTestPhase {
        case .latency:
            String(format: "%.0f", activeNumericValue)
        case .download, .upload, .done:
            activeNumericValue >= 100 ? String(format: "%.0f", activeNumericValue) : String(format: "%.1f", activeNumericValue)
        case .idle:
            if activeNumericValue > 0 {
                activeNumericValue >= 100 ? String(format: "%.0f", activeNumericValue) : String(format: "%.1f", activeNumericValue)
            } else {
                "—"
            }
        case .failed:
            "—"
        }
    }

    private var gaugeUnitText: String {
        health.speedTestPhase == .latency ? "ms" : "Mbps"
    }

    private var gaugeSecondaryText: String? {
        guard health.speedTestPhase != .latency, activeNumericValue > 0 else { return nil }
        return formatMBps(activeNumericValue)
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    private var phaseSubtitle: String {
        if health.speedTestPhase == .idle, let last = health.lastSpeedTest {
            return "Last test · \(Self.relativeFormatter.localizedString(for: last.date, relativeTo: Date()))"
        }
        return health.speedTestPhase.label
    }

    private func formatMbps(_ mbps: Double) -> String {
        mbps >= 100 ? String(format: "%.0f Mbps", mbps) : String(format: "%.1f Mbps", mbps)
    }

    private func formatMBps(_ mbps: Double) -> String {
        let mbs = HealthLogic.mbPerSec(fromMbps: mbps)
        return mbs >= 100 ? String(format: "%.0f MB/s", mbs) : String(format: "%.1f MB/s", mbs)
    }
}

/// 240-degree open-bottom speedometer arc.
private struct SpeedArc: Shape {
    var fraction: Double

    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY + rect.height * 0.08)
        let radius = min(rect.width, rect.height) * 0.48
        let startAngle = Angle.degrees(150)
        let endAngle = Angle.degrees(150 + 240 * max(0.001, min(1.0, fraction)))
        var path = Path()
        path.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        return path
    }
}
