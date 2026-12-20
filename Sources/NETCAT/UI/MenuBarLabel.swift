import SwiftUI

/// The status item. Text styles are rendered to a template image so the width stays fixed and the font is honored.
struct MenuBarLabel: View {
    @ObservedObject var speed: SpeedMonitor
    @ObservedObject var system: SystemMonitor
    @AppStorage(Pref.menuBarStyle) private var style = MenuBarStyle.full.rawValue
    @AppStorage(Pref.units) private var units = Units.bytes.rawValue
    @AppStorage(Pref.graphStyle) private var graphStyle = GraphStyle.line.rawValue
    @AppStorage(Pref.menuBarTemp) private var showTemp = false
    @AppStorage(Pref.fahrenheit) private var fahrenheit = false

    var body: some View {
        if style == MenuBarStyle.icon.rawValue {
            Image(systemName: "network")
        } else {
            Image(nsImage: render())
                .accessibilityLabel("Download \(Fmt.rate(speed.downRate)), upload \(Fmt.rate(speed.upRate))"
                    + (tempText.map { ", CPU \($0)" } ?? ""))
        }
    }

    /// Last rendered text label; the rate often reads the same second to second, so skip re-rendering.
    @MainActor private static var cache: (key: String, image: NSImage)?

    private var tempText: String? {
        showTemp ? system.temps?.cpuHot.map { Fmt.temp($0, unit: false) } : nil
    }

    @MainActor private func render() -> NSImage {
        let key = style == MenuBarStyle.graph.rawValue ? nil
            : "\(style)|\(Self.short(speed.downRate))|\(Self.short(speed.upRate))|\(Fmt.rate(speed.downRate))|\(Fmt.rate(speed.upRate))|\(tempText ?? "")"
        if let key, let cache = Self.cache, cache.key == key { return cache.image }
        let image = draw()
        if let key { Self.cache = (key, image) }
        return image
    }

    @MainActor private func draw() -> NSImage {
        let content: AnyView = switch MenuBarStyle(rawValue: style) {
        case .arrows:
            AnyView(Text("↓\(Self.short(speed.downRate)) ↑\(Self.short(speed.upRate))")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .frame(width: 86, height: 18))
        case .graph:
            AnyView(ZStack {
                Sparkline(values: Array(speed.downHistory.suffix(30)), color: .black, style: GraphStyle(rawValue: graphStyle) ?? .line)
                Sparkline(values: Array(speed.upHistory.suffix(30)), color: .black.opacity(0.5), style: .line, fill: false)
            }.frame(width: 40, height: 16))
        default:
            AnyView(VStack(alignment: .trailing, spacing: -1) {
                Text("↑ " + Fmt.rate(speed.upRate))
                Text("↓ " + Fmt.rate(speed.downRate))
            }
            .font(.system(size: 9, weight: .semibold).monospacedDigit())
            .frame(width: 68, height: 22, alignment: .trailing))
        }
        let label = HStack(spacing: 4) {
            content
            if let tempText {
                Text(tempText).font(.system(size: 11, weight: .semibold).monospacedDigit()).frame(minWidth: 26, alignment: .leading)
            }
        }
        let renderer = ImageRenderer(content: label.foregroundStyle(.black))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = true
        return image
    }

    /// "2.4M"-style rate for the compact label; follows the bytes/bits setting.
    static func short(_ bytesPerSecond: Double) -> String {
        let bits = UserDefaults.standard.string(forKey: Pref.units) == Units.bits.rawValue
        let v = bits ? bytesPerSecond * 8 : bytesPerSecond
        let (n, u) = v >= 1e9 ? (v / 1e9, "G") : v >= 1e6 ? (v / 1e6, "M") : v >= 1e3 ? (v / 1e3, "K") : (v, bits ? "b" : "B")
        return String(format: n >= 10 || u == "B" || u == "b" ? "%.0f%@" : "%.1f%@", n, u)
    }
}
