import SwiftUI

/// Rounded translucent section used across every tab.
struct Card<Content: View>: View {
    var title: String?
    var systemImage: String?
    @ViewBuilder var content: Content
    @AppStorage(Pref.density) private var density = Density.comfortable.rawValue

    var body: some View {
        VStack(alignment: .leading, spacing: density == Density.compact.rawValue ? 6 : 10) {
            if let title {
                Label(title, systemImage: systemImage ?? "circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
            }
            content
        }
        .padding(density == Density.compact.rawValue ? 10 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Circular gauge, `fraction` 0...1.
struct StatRing: View {
    var fraction: Double
    var label: String
    var value: String
    var systemImage: String
    var color: Color = .accentColor

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(color.opacity(0.15), lineWidth: 6)
                Circle()
                    .trim(from: 0, to: max(0.001, min(1, fraction)))
                    .stroke(color.gradient, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.smooth, value: fraction)
                Image(systemName: systemImage).font(.system(size: 14, weight: .semibold)).foregroundStyle(color)
            }
            .frame(width: 52, height: 52)
            Text(value).font(.callout.monospacedDigit().weight(.semibold)).contentTransition(.numericText())
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(value)")
    }
}

/// Lightweight path graph; also rendered into the menu bar image, so it avoids Swift Charts.
struct Sparkline: View {
    var values: [Double]
    var color: Color = .accentColor
    var style: GraphStyle = .line
    var fill = true

    var body: some View {
        GeometryReader { geo in
            let maxV = max(values.max() ?? 1, 1)
            let n = max(values.count - 1, 1)
            let pt = { (i: Int, v: Double) in CGPoint(x: geo.size.width * CGFloat(i) / CGFloat(n), y: geo.size.height * (1 - CGFloat(v / maxV))) }
            if style == .bars {
                let w = geo.size.width / CGFloat(max(values.count, 1))
                Path { p in
                    for (i, v) in values.enumerated() {
                        let h = geo.size.height * CGFloat(v / maxV)
                        p.addRoundedRect(in: CGRect(x: CGFloat(i) * w + w * 0.15, y: geo.size.height - h, width: w * 0.7, height: max(h, 0.5)), cornerSize: CGSize(width: 1, height: 1))
                    }
                }.fill(color)
            } else {
                let line = Path { p in
                    for (i, v) in values.enumerated() { i == 0 ? p.move(to: pt(i, v)) : p.addLine(to: pt(i, v)) }
                }
                if fill, values.count > 1 {
                    Path { p in
                        p.addPath(line)
                        p.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height))
                        p.addLine(to: CGPoint(x: 0, y: geo.size.height))
                    }.fill(LinearGradient(colors: [color.opacity(0.35), color.opacity(0)], startPoint: .top, endPoint: .bottom))
                }
                line.stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
        }
    }
}

/// Centered placeholder for lists that have nothing to show yet.
struct EmptyStateView: View {
    var title: String
    var systemImage: String
    var message: String = ""

    var body: some View {
        ContentUnavailableView(title, systemImage: systemImage, description: message.isEmpty ? nil : Text(message))
            .frame(maxWidth: .infinity, minHeight: 160)
    }
}

/// Label/value row with monospaced digits.
struct StatRow: View {
    var label: String
    var value: String
    var systemImage: String?

    var body: some View {
        HStack {
            if let systemImage { Image(systemName: systemImage).foregroundStyle(.secondary).frame(width: 18) }
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit().contentTransition(.numericText())
        }
        .font(.callout)
    }
}

/// Applies the chosen theme and accent color. Use on every window's root view.
struct ThemeModifier: ViewModifier {
    @AppStorage(Pref.theme) private var theme = Theme.system.rawValue
    @AppStorage(Pref.accent) private var accent = AccentPreset.blue.rawValue
    @AppStorage(Pref.customAccentHex) private var customHex = "#FF2D55"

    func body(content: Content) -> some View {
        content
            .tint(AccentPreset(rawValue: accent)?.color(customHex: customHex) ?? .blue)
            .onAppear { apply() }
            .onChange(of: theme) { apply() }
    }

    private func apply() {
        NSApp.appearance = switch Theme(rawValue: theme) {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        default: nil
        }
    }
}

extension View {
    func netcatTheme() -> some View { modifier(ThemeModifier()) }
}
