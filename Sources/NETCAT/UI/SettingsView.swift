import ServiceManagement
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            AppearanceSettings().tabItem { Label("Appearance", systemImage: "paintpalette") }
            NetworkSettings().tabItem { Label("Network", systemImage: "wifi") }
            AlertSettings().tabItem { Label("Alerts", systemImage: "bell.badge") }
            DataSettings().tabItem { Label("Data", systemImage: "cylinder.split.1x2") }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 460)
    }
}

private struct GeneralSettings: View {
    @AppStorage(Pref.refreshInterval) private var refresh = 2.0
    @AppStorage(Pref.units) private var units = Units.bytes.rawValue
    @AppStorage(Pref.menuBarStyle) private var menuBarStyle = MenuBarStyle.full.rawValue
    @AppStorage(Pref.menuBarTemp) private var menuBarTemp = false
    @AppStorage(Pref.fahrenheit) private var fahrenheit = false
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        do {
                            try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                            loginError = nil
                        } catch {
                            loginError = error.localizedDescription
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
            }
            Section("Updates") {
                Picker("Refresh every", selection: $refresh) {
                    Text("1 second").tag(1.0)
                    Text("2 seconds").tag(2.0)
                    Text("5 seconds").tag(5.0)
                }
                Text("Polls slower while the panel is closed to save battery.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Display") {
                Picker("Speed units", selection: $units) {
                    Text("Bytes (MB/s)").tag(Units.bytes.rawValue)
                    Text("Bits (Mbps)").tag(Units.bits.rawValue)
                }
                Picker("Menu bar shows", selection: $menuBarStyle) {
                    ForEach(MenuBarStyle.allCases) { Text($0.label).tag($0.rawValue) }
                }
                Toggle("Show CPU temperature in the menu bar", isOn: $menuBarTemp)
                    .disabled(menuBarStyle == MenuBarStyle.icon.rawValue)
                Picker("Temperature unit", selection: $fahrenheit) {
                    Text("Celsius (°C)").tag(false)
                    Text("Fahrenheit (°F)").tag(true)
                }
            }
        }
    }
}

private struct AppearanceSettings: View {
    @AppStorage(Pref.theme) private var theme = Theme.system.rawValue
    @AppStorage(Pref.accent) private var accent = AccentPreset.blue.rawValue
    @AppStorage(Pref.customAccentHex) private var customHex = "#FF2D55"
    @AppStorage(Pref.graphStyle) private var graphStyle = GraphStyle.line.rawValue
    @AppStorage(Pref.density) private var density = Density.comfortable.rawValue

    var body: some View {
        Form {
            Section("Theme") {
                Picker("Appearance", selection: $theme) {
                    Label("System", systemImage: "circle.lefthalf.filled").tag(Theme.system.rawValue)
                    Label("Light", systemImage: "sun.max").tag(Theme.light.rawValue)
                    Label("Dark", systemImage: "moon").tag(Theme.dark.rawValue)
                }
                .pickerStyle(.segmented)
                LabeledContent("Accent color") {
                    HStack(spacing: 8) {
                        ForEach(AccentPreset.allCases.filter { $0 != .custom }) { preset in
                            swatch(preset.color(customHex: customHex), selected: accent == preset.rawValue, name: preset.rawValue) {
                                accent = preset.rawValue
                            }
                        }
                        ColorPicker("Custom", selection: Binding(
                            get: { Color(hex: customHex) ?? .pink },
                            set: { customHex = $0.hexString; accent = AccentPreset.custom.rawValue }
                        ), supportsOpacity: false)
                        .labelsHidden()
                        .overlay {
                            if accent == AccentPreset.custom.rawValue {
                                Circle().strokeBorder(.primary, lineWidth: 2).allowsHitTesting(false)
                            }
                        }
                        .help("Custom color")
                    }
                }
            }
            Section("Layout") {
                Picker("Graph style", selection: $graphStyle) {
                    Label("Line", systemImage: "chart.xyaxis.line").tag(GraphStyle.line.rawValue)
                    Label("Bars", systemImage: "chart.bar.fill").tag(GraphStyle.bars.rawValue)
                }
                Picker("Density", selection: $density) {
                    Text("Comfortable").tag(Density.comfortable.rawValue)
                    Text("Compact").tag(Density.compact.rawValue)
                }
            }
        }
    }

    private func swatch(_ color: Color, selected: Bool, name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle().fill(color.gradient)
                .frame(width: 20, height: 20)
                .overlay { if selected { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white) } }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name.capitalized)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct NetworkSettings: View {
    @EnvironmentObject private var devices: DeviceScanner
    @AppStorage(Pref.hideLocalTraffic) private var hideLocal = true
    @AppStorage(Pref.autoScanDevices) private var autoScan = true
    @AppStorage(Pref.deviceScanMinutes) private var scanMinutes = 10
    @AppStorage(Pref.newDeviceAlerts) private var newDeviceAlerts = true
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section("Traffic") {
                Toggle("Hide local and loopback traffic", isOn: $hideLocal)
            }
            DomainNameSettings()
            LatencyTargetSettings()
            Section("Wi-Fi devices") {
                Toggle("Scan automatically", isOn: $autoScan)
                Stepper("Every \(scanMinutes) minutes", value: $scanMinutes, in: 1...120)
                    .disabled(!autoScan)
                Toggle("Alert when a new device joins", isOn: $newDeviceAlerts)
                Button("Reset device names and trusted list…", role: .destructive) { confirmReset = true }
                    .confirmationDialog("Reset all device names?", isPresented: $confirmReset) {
                        Button("Reset", role: .destructive) { devices.resetLabels() }
                    } message: {
                        Text("Custom names, trusted marks and the known-device list will be cleared. Devices online right now are re-learned without alerts.")
                    }
            }
        }
    }
}

private struct LatencyTargetSettings: View {
    @AppStorage(Pref.latencyTarget) private var target = LatencyTarget.default
    @State private var draft = ""
    @State private var invalid = false

    var body: some View {
        Section {
            LabeledContent("Ping target") {
                HStack(spacing: 6) {
                    TextField("Domain or IP", text: $draft, prompt: Text(LatencyTarget.default))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 170)
                        .onSubmit(save)
                        .onChange(of: draft) { invalid = false }
                        .accessibilityLabel("Ping target, domain or IP address")
                    Button("Save", action: save)
                        .disabled(LatencyTarget.normalize(draft) == target)
                    Button("Reset") {
                        target = LatencyTarget.default
                        draft = target
                    }
                    .disabled(target == LatencyTarget.default)
                }
            }
            HStack(spacing: 6) {
                Text("Quick pick:").foregroundStyle(.secondary)
                ForEach(["1.1.1.1", "8.8.8.8", "google.com", "cloudflare.com"], id: \.self) { host in
                    Button(host) { draft = host; save() }
                        .buttonStyle(.link)
                }
            }
            .font(.caption)
            if invalid {
                Text("Enter a domain like google.com or an IP like 8.8.8.8.").font(.caption).foregroundStyle(.red)
            }
        } header: {
            Text("Latency check")
        } footer: {
            Text("Measured over HTTPS so it works through VPNs. If the target doesn't serve HTTPS, NETCAT falls back to ping, which some VPNs block. Websites add their own response time, so IP targets like 1.1.1.1 read lowest.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { draft = target }
    }

    private func save() {
        guard let host = LatencyTarget.normalize(draft) else { invalid = true; return }
        target = host
        draft = host
    }
}

private struct DomainNameSettings: View {
    @EnvironmentObject private var traffic: TrafficMonitor
    @AppStorage(Pref.lookupOwners) private var lookupOwners = true
    @AppStorage(Pref.sniffDomains) private var sniffDomains = false
    @AppStorage(Pref.trafficGrouping) private var grouping = TrafficGrouping.none.rawValue
    @State private var helperInstalled = BPFHelper.isInstalled
    @State private var helperError: String?
    @State private var working = false
    @State private var confirmRemove = false

    var body: some View {
        Section {
            Toggle(isOn: $lookupOwners) {
                Text("Show company names")
                Text("Looks up who owns each IP (Google, Amazon AWS…) over DNS, through your VPN when it's on.")
            }
            Toggle(isOn: $sniffDomains) {
                Text("Show real website names")
                Text("Reads the site name each HTTPS connection announces (e.g. www.youtube.com). Page contents are never read and nothing leaves your Mac.")
            }
            .onChange(of: sniffDomains) { traffic.refreshSniffer() }
            // Stays visible while installed so the helper can always be removed, even with the feature off.
            if sniffDomains || helperInstalled { helperRow }
            Picker("Group domains", selection: $grouping) {
                ForEach(TrafficGrouping.allCases) { Text($0.label).tag($0.rawValue) }
            }
        } header: {
            Text("Domain names")
        }
        .onAppear { helperInstalled = BPFHelper.isInstalled }
        .confirmationDialog("Remove the network helper?", isPresented: $confirmRemove) {
            Button("Remove Helper", role: .destructive) {
                run(BPFHelper.uninstall) { sniffDomains = false }
            }
        } message: {
            Text("NETCAT will stop showing website names and packet access goes back to macOS defaults. Company names keep working. You'll be asked for your password.")
        }
    }

    @ViewBuilder private var helperRow: some View {
        LabeledContent {
            if working {
                ProgressView().controlSize(.small)
            } else if helperInstalled {
                Button("Remove Helper…", role: .destructive) { confirmRemove = true }
            } else {
                Button("Install Helper…") { run(BPFHelper.install) }
            }
        } label: {
            Label(statusText, systemImage: statusIcon)
                .foregroundStyle(statusColor)
        }
        if let helperError { Text(helperError).font(.caption).foregroundStyle(.red) }
        if !helperInstalled {
            Text("Needs your admin password once to install a small helper that lets NETCAT read network packets (read-only). You can remove it here anytime.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var statusText: String {
        switch traffic.sniffStatus {
        case .running(let iface): "Active on \(iface)"
        case .needsHelper: helperInstalled ? "Starting…" : "Helper not installed"
        case .failed(let reason): "Couldn't start: \(reason)"
        case .off: helperInstalled ? "Helper installed, not in use" : "Off"
        }
    }

    private var statusIcon: String {
        switch traffic.sniffStatus {
        case .running: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        default: "circle.dashed"
        }
    }

    private var statusColor: Color {
        switch traffic.sniffStatus {
        case .running: .green
        case .failed: .orange
        default: .secondary
        }
    }

    /// NSAppleScript is main-thread only; the next runloop pass lets the spinner draw before the password prompt.
    private func run(_ action: @escaping () throws -> Void, onSuccess: @escaping () -> Void = {}) {
        working = true
        helperError = nil
        DispatchQueue.main.async {
            let result = Result { try action() }
            working = false
            helperInstalled = BPFHelper.isInstalled
            switch result {
            case .success: onSuccess()
            case .failure(let error) where (error as NSError).code != -128: helperError = error.localizedDescription // -128: user cancelled
            case .failure: break
            }
            traffic.refreshSniffer()
        }
    }
}

private struct AlertSettings: View {
    @AppStorage(Pref.dataCapEnabled) private var capOn = false
    @AppStorage(Pref.dataCapGB) private var capGB = 100.0
    @AppStorage(Pref.dataCapResetDay) private var resetDay = 1
    @AppStorage(Pref.dataCapWarnPercent) private var warnPct = 80.0
    @AppStorage(Pref.uploadAlertEnabled) private var uploadOn = true
    @AppStorage(Pref.uploadAlertMBPerHour) private var uploadMB = 500.0
    @AppStorage(Pref.pingAlertEnabled) private var pingOn = false
    @AppStorage(Pref.pingAlertMs) private var pingMs = 150.0
    @AppStorage(Pref.tempAlertEnabled) private var tempOn = false
    @AppStorage(Pref.tempAlertC) private var tempC = 95.0
    @AppStorage(Pref.fahrenheit) private var fahrenheit = false

    var body: some View {
        Form {
            Section("Data cap") {
                Toggle("Track a monthly data cap", isOn: $capOn)
                Group {
                    LabeledContent("Cap") {
                        TextField("GB", value: $capGB, format: .number).frame(width: 70).multilineTextAlignment(.trailing)
                        Text("GB")
                    }
                    Picker("Resets on day", selection: $resetDay) {
                        ForEach(1...28, id: \.self) { Text("\($0)").tag($0) }
                    }
                    LabeledContent("Warn at \(Int(warnPct))%") {
                        Slider(value: $warnPct, in: 50...100, step: 5).frame(width: 180)
                    }
                }
                .disabled(!capOn)
            }
            Section("Uploads") {
                Toggle("Alert on large uploads by one app", isOn: $uploadOn)
                LabeledContent("More than") {
                    TextField("MB", value: $uploadMB, format: .number).frame(width: 70).multilineTextAlignment(.trailing)
                    Text("MB per hour")
                }
                .disabled(!uploadOn)
            }
            Section("Latency") {
                Toggle("Alert on high ping", isOn: $pingOn)
                LabeledContent("Above") {
                    TextField("ms", value: $pingMs, format: .number).frame(width: 70).multilineTextAlignment(.trailing)
                    Text("ms")
                }
                .disabled(!pingOn)
            }
            Section("Temperature") {
                Toggle("Alert when the CPU runs hot", isOn: $tempOn)
                LabeledContent("Above \(Fmt.temp(tempC)) for a minute") {
                    Slider(value: $tempC, in: 70...105, step: 5).frame(width: 180)
                }
                .disabled(!tempOn)
                .id(fahrenheit) // relabel when the unit changes
            }
        }
    }
}

private struct DataSettings: View {
    @EnvironmentObject private var history: HistoryStore
    @AppStorage(Pref.retentionDays) private var retention = 30
    @State private var confirmClear = false
    @State private var exportError: String?

    var body: some View {
        Form {
            Section("History") {
                Picker("Keep history for", selection: $retention) {
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                    Text("90 days").tag(90)
                    Text("Forever").tag(0)
                }
                LabeledContent("Database size", value: Fmt.bytes(history.databaseSizeBytes))
            }
            Section {
                Button("Export CSV…", systemImage: "square.and.arrow.up") { export() }
                Button("Show database in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([history.databaseURL])
                }
                Button("Clear all history…", systemImage: "trash", role: .destructive) { confirmClear = true }
                    .confirmationDialog("Clear all history?", isPresented: $confirmClear) {
                        Button("Clear History", role: .destructive) { history.clearHistory() }
                    } message: {
                        Text("All saved traffic and usage data will be deleted. This can't be undone.")
                    }
                if let exportError { Text(exportError).font(.caption).foregroundStyle(.red) }
            }
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "netcat-history.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try history.exportCSV(to: url); exportError = nil } catch { exportError = error.localizedDescription }
    }
}
