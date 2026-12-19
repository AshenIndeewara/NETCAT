import AppKit
import SwiftUI

struct DevicesView: View {
    @EnvironmentObject private var scanner: DeviceScanner
    @State private var expanded: String?

    private var online: [LANDevice] { scanner.devices.filter(\.isOnline) }
    private var recent: [LANDevice] { scanner.devices.filter { !$0.isOnline } }

    var body: some View {
        VStack(spacing: 12) {
            headerCard
            if scanner.looksPermissionDenied { permissionCard.transition(.opacity.combined(with: .move(edge: .top))) }
            if scanner.devices.isEmpty {
                emptyState.transition(.opacity)
            } else {
                if !online.isEmpty {
                    Card(title: "Online · \(online.count)", systemImage: "wifi") { rows(online) }
                        .transition(.opacity)
                }
                if !recent.isEmpty {
                    Card(title: "Recently seen", systemImage: "clock") { rows(recent) }
                        .transition(.opacity)
                }
            }
        }
        .animation(.smooth, value: scanner.looksPermissionDenied)
        .animation(.smooth, value: scanner.devices.isEmpty)
    }

    private func rows(_ list: [LANDevice]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(list) { d in
                if d.id != list.first?.id { Divider().padding(.vertical, 6) }
                DeviceRow(device: d, isExpanded: expanded == d.id) {
                    withAnimation(.smooth) { expanded = expanded == d.id ? nil : d.id }
                }
            }
        }
    }

    // MARK: Header

    private var headerCard: some View {
        Card(title: "Wi-Fi network", systemImage: "wifi") {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(scanner.network?.subnetLabel ?? (scanner.hasScanned ? "Not connected" : "Looking…"))
                        .font(.title3.weight(.semibold).monospacedDigit())
                    if let gw = scanner.network?.gateway {
                        Text("Gateway \(gw)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                Spacer()
                Button { scanner.scanNow() } label: {
                    Label {
                        Text(scanner.isScanning ? "Scanning…" : "Scan")
                    } icon: {
                        Image(systemName: "wifi").symbolEffect(.variableColor.iterative, isActive: scanner.isScanning)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(scanner.isScanning)
                .accessibilityLabel(scanner.isScanning ? "Scanning network" : "Scan network")
            }
            StatRow(label: "Online", value: scanner.hasScanned ? "\(online.count) device\(online.count == 1 ? "" : "s")" : "—", systemImage: "dot.radiowaves.left.and.right")
            TimelineView(.periodic(from: .now, by: 15)) { _ in
                StatRow(label: "Last scanned", value: Self.relative(scanner.lastScan), systemImage: "clock")
            }
        }
    }

    private static func relative(_ date: Date?) -> String {
        guard let date else { return "Never" }
        if Date().timeIntervalSince(date) < 10 { return "Just now" }
        return date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
    }

    // MARK: States

    @ViewBuilder private var emptyState: some View {
        if scanner.isScanning || !scanner.hasScanned {
            VStack(spacing: 10) {
                ProgressView().controlSize(.large)
                Text("Scanning your network…").font(.headline)
                Text("This takes a few seconds. Devices appear as they answer.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 160)
            .accessibilityElement(children: .combine)
        } else if scanner.network == nil {
            EmptyStateView(title: "Not connected", systemImage: "wifi.slash", message: "Join a Wi-Fi or Ethernet network to see who else is on it.")
        } else {
            EmptyStateView(title: "No devices found", systemImage: "questionmark.circle", message: "Try scanning again.")
        }
    }

    private var permissionCard: some View {
        Card(title: "Can't see other devices", systemImage: "lock.shield") {
            Text("Only your router and this Mac answered. If you expect more, allow NETCAT under Privacy & Security › Local Network, then scan again.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Open Local Network Settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") { NSWorkspace.shared.open(url) }
            }
            .controlSize(.small)
        }
    }
}

// MARK: - Row

private struct DeviceRow: View {
    let device: LANDevice
    let isExpanded: Bool
    let toggle: () -> Void

    @EnvironmentObject private var scanner: DeviceScanner
    @State private var draft = ""
    @State private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: toggle) { header }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityText)
                .accessibilityHint(isExpanded ? "Hides details" : "Shows details and options")
                .accessibilityAddTraits(.isButton)
            if isExpanded {
                details.transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .opacity(device.isOnline ? 1 : 0.6)
        .onChange(of: isExpanded) { _, open in
            if open { draft = device.customName ?? "" } else { commitName() }
        }
        .onDisappear { if isExpanded { commitName() } }
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: device.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(device.isOnline ? Color.accentColor : .secondary)
                    .frame(width: 34, height: 34)
                    .background((device.isOnline ? Color.accentColor : .gray).opacity(0.15), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                if device.isOnline {
                    Circle().fill(.green).frame(width: 8, height: 8)
                        .overlay(Circle().stroke(.background, lineWidth: 1.5))
                        .offset(x: 2, y: 2)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(device.displayName).font(.callout.weight(.medium)).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
                if !tags.isEmpty {
                    HStack(spacing: 4) { ForEach(tags, id: \.text) { TagView(tag: $0) } }.padding(.top, 1)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
        }
        .contentShape(Rectangle())
    }

    private var subtitle: String {
        device.isOnline ? "\(device.ip) · \(device.vendorLabel)" : "\(device.vendorLabel) · seen \(device.lastSeen.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))"
    }

    private var tags: [Tag] {
        var t: [Tag] = []
        if device.isSelf { t.append(Tag(text: "This Mac", color: .accentColor, symbol: nil)) }
        if device.isGateway { t.append(Tag(text: "Router", color: .secondary, symbol: nil)) }
        if device.isNew { t.append(Tag(text: "New", color: .orange, symbol: "sparkle")) }
        if device.trusted { t.append(Tag(text: "Trusted", color: .green, symbol: "checkmark.shield")) }
        return t
    }

    private var accessibilityText: String {
        ([device.displayName, device.ip, device.vendorLabel] + tags.map(\.text) + [device.isOnline ? "online" : "offline"]).joined(separator: ", ")
    }

    // MARK: Details

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Name", text: $draft, prompt: Text(device.name ?? device.vendor ?? "Custom name"))
                .textFieldStyle(.roundedBorder)
                .onSubmit(commitName)
                .accessibilityLabel("Custom name")
            Toggle(isOn: Binding(get: { device.trusted }, set: { scanner.setTrusted(device.id, $0) })) {
                Label("Trusted", systemImage: "checkmark.shield")
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            StatRow(label: "MAC", value: device.hasMAC ? device.mac : "Hidden by macOS")
            StatRow(label: "First seen", value: device.firstSeen.formatted(date: .abbreviated, time: .shortened))
            StatRow(label: "Last seen", value: device.isOnline ? "Now" : device.lastSeen.formatted(date: .abbreviated, time: .shortened))
            HStack(spacing: 8) {
                copyButton("Copy IP", value: device.ip, enabled: device.ip != "—")
                copyButton("Copy MAC", value: device.mac, enabled: device.hasMAC)
            }
        }
        .padding(.leading, 44)
    }

    private func copyButton(_ title: String, value: String, enabled: Bool) -> some View {
        let done = copied == title
        return Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            withAnimation(.snappy) { copied = title }
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                withAnimation(.snappy) { if copied == title { copied = nil } }
            }
        } label: {
            Label(done ? "Copied" : title, systemImage: done ? "checkmark" : "doc.on.doc")
                .contentTransition(.symbolEffect(.replace))
        }
        .controlSize(.small)
        .disabled(!enabled)
    }

    private func commitName() {
        let trimmed = draft.trimmingCharacters(in: .whitespaces)
        if trimmed != (device.customName ?? "") { scanner.rename(device.id, to: trimmed) }
    }
}

private struct Tag {
    var text: String
    var color: Color
    var symbol: String?
}

private struct TagView: View {
    let tag: Tag

    var body: some View {
        HStack(spacing: 2) {
            if let s = tag.symbol { Image(systemName: s).imageScale(.small) }
            Text(tag.text)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(tag.color)
        .padding(.horizontal, 6)
        .padding(.vertical, 1.5)
        .background(tag.color.opacity(0.15), in: Capsule())
    }
}
