import SwiftUI

enum TrafficMode: String, CaseIterable, Identifiable {
    case domains = "Domains", apps = "Apps"
    var id: String { rawValue }
}

enum TrafficSort: String, CaseIterable, Identifiable {
    case total = "Total", download = "Download", upload = "Upload", recent = "Recent"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .total: "sum"
        case .download: "arrow.down"
        case .upload: "arrow.up"
        case .recent: "clock"
        }
    }
}

/// One list row, built from either a host or an app.
struct TrafficItem: Identifiable, Equatable {
    var id: String
    var isApp: Bool
    var title: String
    var subtitle: String
    var searchText: String
    var bytesIn: UInt64
    var bytesOut: UInt64
    var rateIn: Double
    var rateOut: Double
    var lastSeen: Date
    var bundlePath: String?
    /// Host IPs when this row is a company/site group.
    var members: [String] = []

    var total: UInt64 { bytesIn + bytesOut }
    var isLive: Bool { rateIn + rateOut > 0 }

    init(_ h: HostStat) {
        let apps = h.processes.sorted().joined(separator: ", ")
        let subtitle = [h.owner, apps.isEmpty ? nil : apps].compactMap { $0 }.joined(separator: " · ")
        self.init(id: h.ip, isApp: false, title: h.displayName, subtitle: subtitle,
                  searchText: [h.ip, h.name ?? "", h.domain ?? "", h.owner ?? "", apps].joined(separator: " "),
                  bytesIn: h.bytesIn, bytesOut: h.bytesOut, rateIn: h.rateIn, rateOut: h.rateOut, lastSeen: h.lastSeen)
    }

    /// One row per company or site, summing its hosts. Hosts without a company stay as their own rows.
    static func grouped(_ hosts: [HostStat], by grouping: TrafficGrouping) -> [TrafficItem] {
        guard grouping != .none else { return hosts.map(TrafficItem.init) }
        var groups: [String: [HostStat]] = [:]
        var loose: [TrafficItem] = []
        for h in hosts {
            let key: String? = switch grouping {
            case .company: h.owner
            case .site: (h.domain ?? h.name).map(HistoryText.domain(of:))
            case .none: nil
            }
            if let key { groups[key, default: []].append(h) } else { loose.append(TrafficItem(h)) }
        }
        return loose + groups.map { key, members in
            let owners = Set(members.compactMap(\.owner)).sorted()
            let subtitle = (members.count == 1 ? "1 host" : "\(members.count) hosts")
                + (grouping == .site && !owners.isEmpty ? " · " + owners.joined(separator: ", ") : "")
            return TrafficItem(id: "group:" + key, isApp: false, title: key, subtitle: subtitle,
                               searchText: ([key] + members.flatMap { [$0.ip, $0.displayName, $0.owner ?? ""] }).joined(separator: " "),
                               bytesIn: members.reduce(0) { $0 + $1.bytesIn }, bytesOut: members.reduce(0) { $0 + $1.bytesOut },
                               rateIn: members.reduce(0) { $0 + $1.rateIn }, rateOut: members.reduce(0) { $0 + $1.rateOut },
                               lastSeen: members.map(\.lastSeen).max() ?? .distantPast, members: members.map(\.ip))
        }
    }

    init(_ a: AppStat) {
        self.init(id: a.name, isApp: true, title: a.name, subtitle: a.hosts.count == 1 ? "1 host" : "\(a.hosts.count) hosts", searchText: a.name,
                  bytesIn: a.bytesIn, bytesOut: a.bytesOut, rateIn: a.rateIn, rateOut: a.rateOut, lastSeen: a.lastSeen, bundlePath: a.bundlePath)
    }

    init(id: String, isApp: Bool, title: String, subtitle: String, searchText: String, bytesIn: UInt64, bytesOut: UInt64,
         rateIn: Double, rateOut: Double, lastSeen: Date, bundlePath: String? = nil, members: [String] = []) {
        (self.id, self.isApp, self.title, self.subtitle, self.searchText) = (id, isApp, title, subtitle, searchText)
        (self.bytesIn, self.bytesOut, self.rateIn, self.rateOut, self.lastSeen, self.bundlePath) = (bytesIn, bytesOut, rateIn, rateOut, lastSeen, bundlePath)
        self.members = members
    }

    static func visible(_ items: [TrafficItem], query: String, sort: TrafficSort) -> [TrafficItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let filtered = q.isEmpty ? items : items.filter { $0.searchText.localizedCaseInsensitiveContains(q) }
        return filtered.sorted { a, b in
            let before: Bool? = switch sort {
            case .total: a.total == b.total ? nil : a.total > b.total
            case .download: a.bytesIn == b.bytesIn ? nil : a.bytesIn > b.bytesIn
            case .upload: a.bytesOut == b.bytesOut ? nil : a.bytesOut > b.bytesOut
            case .recent: a.lastSeen == b.lastSeen ? nil : a.lastSeen > b.lastSeen
            }
            return before ?? (a.title.localizedStandardCompare(b.title) == .orderedAscending)
        }
    }
}

struct TrafficView: View {
    @EnvironmentObject private var traffic: TrafficMonitor
    @State private var mode = TrafficMode.domains
    @State private var query = ""
    @State private var sort = TrafficSort.total
    @State private var expanded: String?
    @AppStorage(Pref.trafficGrouping) private var grouping = TrafficGrouping.none.rawValue

    var body: some View {
        VStack(spacing: 10) {
            header
            if traffic.hasBaseline {
                controls
                list
            } else {
                EmptyStateView(title: "Watching your traffic…", systemImage: "antenna.radiowaves.left.and.right",
                               message: "Taking a first snapshot of your connections. Sites and apps appear after the next sample.")
                    .transition(.opacity)
            }
        }
        .animation(.smooth, value: traffic.hasBaseline)
        .onChange(of: mode) { expanded = nil }
    }

    // MARK: Header

    private var header: some View {
        Card(title: "This Session", systemImage: "arrow.up.arrow.down") {
            HStack {
                figure(Fmt.bytes(traffic.session.totalIn), "Downloaded", "arrow.down.circle.fill", .accentColor)
                figure(Fmt.bytes(traffic.session.totalOut), "Uploaded", "arrow.up.circle.fill", .orange)
            }
            HStack(spacing: 6) {
                let active = traffic.activeHostCount
                Circle().fill(active > 0 ? Color.green : Color.secondary.opacity(0.5)).frame(width: 6, height: 6)
                Text("\(active) active · ^[\(traffic.session.hosts.count) host](inflect: true) · since \(traffic.session.startedAt, style: .time)")
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    withAnimation(.smooth) {
                        traffic.reset()
                        expanded = nil
                    }
                } label: {
                    Label("Reset", systemImage: "arrow.counterclockwise")
                }
                .controlSize(.small)
                .disabled(traffic.session.hosts.isEmpty)
                .help("Clear this session's totals")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .contain)
        }
    }

    private func figure(_ value: String, _ label: String, _ icon: String, _ color: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.title2).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 0) {
                Text(value)
                    .font(.title3.monospacedDigit().weight(.semibold))
                    .contentTransition(.numericText())
                    .animation(.smooth, value: value)
                Text(label).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(value)")
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: 8) {
            Picker("Group by", selection: $mode) {
                ForEach(TrafficMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField(mode == .domains ? "Search domains, IPs or apps" : "Search apps", text: $query)
                        .textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Clear search")
                    }
                }
                .font(.callout)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                Menu {
                    Picker("Sort by", selection: $sort) {
                        ForEach(TrafficSort.allCases) { Label($0.rawValue, systemImage: $0.icon).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label(sort.rawValue, systemImage: "arrow.up.arrow.down")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Sort by")
                .accessibilityLabel("Sort by \(sort.rawValue)")

                if mode == .domains {
                    Menu {
                        Picker("Group", selection: $grouping) {
                            Label("No grouping", systemImage: "list.bullet").tag(TrafficGrouping.none.rawValue)
                            Label("By company", systemImage: "building.2").tag(TrafficGrouping.company.rawValue)
                            Label("By site", systemImage: "globe").tag(TrafficGrouping.site.rawValue)
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Image(systemName: grouping == TrafficGrouping.none.rawValue ? "square.stack.3d.up" : "square.stack.3d.up.fill")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Group domains")
                    .accessibilityLabel("Group domains, \(TrafficGrouping(rawValue: grouping)?.label ?? "")")
                }
            }
        }
    }

    // MARK: List

    @ViewBuilder private var list: some View {
        let all = mode == .domains
            ? TrafficItem.grouped(Array(traffic.session.hosts.values), by: TrafficGrouping(rawValue: grouping) ?? .none)
            : traffic.session.apps.values.map(TrafficItem.init)
        let rows = TrafficItem.visible(all, query: query, sort: sort)
        if rows.isEmpty {
            if query.isEmpty {
                EmptyStateView(title: "No Traffic Yet", systemImage: "network",
                               message: "Sites and apps show up here as soon as they send or receive data.")
            } else {
                EmptyStateView(title: "No Results", systemImage: "magnifyingglass", message: "Nothing matches “\(query)”.")
            }
        } else {
            let maxTotal = rows.map(\.total).max() ?? 1
            LazyVStack(spacing: 2) {
                ForEach(rows) { item in
                    TrafficRow(item: item, maxTotal: maxTotal, isExpanded: expanded == item.id) {
                        withAnimation(.snappy) { expanded = expanded == item.id ? nil : item.id }
                    } icon: {
                        icon(for: item)
                    } details: {
                        details(for: item)
                    }
                }
            }
            .animation(.smooth, value: rows.map(\.id))
        }
    }

    @ViewBuilder private func icon(for item: TrafficItem) -> some View {
        if let path = item.bundlePath {
            Image(nsImage: traffic.icon(forBundle: path)).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
        } else {
            let tint = item.isApp ? Color.secondary : Color.accentColor
            let isCompany = !item.members.isEmpty && grouping == TrafficGrouping.company.rawValue
            Image(systemName: item.isApp ? "terminal" : isCompany ? "building.2" : "globe")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 26, height: 26)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }

    @ViewBuilder private func details(for item: TrafficItem) -> some View {
        if item.isApp, let app = traffic.session.apps[item.id] {
            AppDetails(app: app, hosts: traffic.session.hosts)
        } else if !item.members.isEmpty {
            HostList(title: "Hosts", hosts: item.members.compactMap { traffic.session.hosts[$0] })
        } else if let host = traffic.session.hosts[item.id] {
            HostDetails(host: host, apps: traffic.session.apps, icon: { traffic.icon(forBundle: $0) })
        }
    }
}

// MARK: - Row

private struct TrafficRow<Icon: View, Details: View>: View {
    var item: TrafficItem
    var maxTotal: UInt64
    var isExpanded: Bool
    var toggle: () -> Void
    @ViewBuilder var icon: Icon
    @ViewBuilder var details: Details
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: toggle) { summary }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(item.title), downloaded \(Fmt.bytes(item.bytesIn)), uploaded \(Fmt.bytes(item.bytesOut))")
                .accessibilityValue(item.isLive ? "Active, \(Fmt.rate(item.rateIn)) down, \(Fmt.rate(item.rateOut)) up" : "")
                .accessibilityHint(isExpanded ? "Hides details" : "Shows details")
            if isExpanded {
                details
                    .padding(.leading, 36)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(.quaternary.opacity(isExpanded ? 0.6 : hovering ? 0.3 : 0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                icon.frame(width: 26, height: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Group {
                        if item.isLive {
                            HStack(spacing: 4) {
                                Image(systemName: "circle.fill")
                                    .font(.system(size: 5))
                                    .foregroundStyle(.green)
                                    .symbolEffect(.pulse, options: .repeating)
                                Text("\(Image(systemName: "arrow.down")) \(Fmt.rate(item.rateIn))  \(Image(systemName: "arrow.up")) \(Fmt.rate(item.rateOut))")
                                    .monospacedDigit()
                                    .contentTransition(.numericText())
                            }
                        } else {
                            Text(item.subtitle).truncationMode(.tail)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 2) {
                    amount(item.bytesIn, "arrow.down", .accentColor)
                    amount(item.bytesOut, "arrow.up", .orange)
                }
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
            }
            UsageBar(bytesIn: item.bytesIn, bytesOut: item.bytesOut, maxTotal: maxTotal)
                .padding(.leading, 36)
        }
        .contentShape(Rectangle())
    }

    private func amount(_ bytes: UInt64, _ symbol: String, _ color: Color) -> some View {
        HStack(spacing: 3) {
            Text(Fmt.bytes(bytes))
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(.smooth, value: bytes)
            Image(systemName: symbol).font(.caption2.weight(.bold)).foregroundStyle(color)
        }
        .font(.caption)
    }
}

/// Thin bar scaled against the largest visible row: download then upload.
private struct UsageBar: View {
    var bytesIn: UInt64
    var bytesOut: UInt64
    var maxTotal: UInt64

    var body: some View {
        GeometryReader { geo in
            let scale = geo.size.width / Double(max(maxTotal, 1))
            HStack(spacing: 0) {
                Rectangle().fill(Color.accentColor).frame(width: Double(bytesIn) * scale)
                Rectangle().fill(Color.orange).frame(width: Double(bytesOut) * scale)
            }
            .clipShape(Capsule())
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Capsule().fill(.quaternary))
        }
        .frame(height: 3)
        .animation(.smooth, value: bytesIn + bytesOut)
        .animation(.smooth, value: maxTotal)
        .accessibilityHidden(true)
    }
}

// MARK: - Details

private struct HostDetails: View {
    var host: HostStat
    var apps: [String: AppStat]
    var icon: (String) -> NSImage

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            if let domain = host.domain { DetailRow(label: "Website", value: domain) }
            DetailRow(label: "Company", value: host.owner ?? "Unknown", dimmed: host.owner == nil)
            DetailRow(label: "IP address", value: host.ip)
            DetailRow(label: "Hostname", value: host.name ?? "Not resolved", dimmed: host.name == nil)
            VStack(alignment: .leading, spacing: 4) {
                Text("Apps").font(.caption).foregroundStyle(.secondary)
                ForEach(host.processes.sorted(), id: \.self) { name in
                    HStack(spacing: 6) {
                        if let path = apps[name]?.bundlePath {
                            Image(nsImage: icon(path)).resizable().frame(width: 14, height: 14)
                        } else {
                            Image(systemName: "terminal").font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 14, height: 14)
                        }
                        Text(name).font(.caption).lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            SeenRows(first: host.firstSeen, last: host.lastSeen)
            HStack {
                CopyButton(title: "Copy IP", value: host.ip)
                if let name = host.domain ?? host.name { CopyButton(title: "Copy Name", value: name) }
            }
            .padding(.top, 2)
        }
    }
}

/// Hosts sorted by total traffic, top few shown.
private struct HostList: View {
    var title: String
    var hosts: [HostStat]
    private let limit = 6

    var body: some View {
        let top = hosts.sorted { $0.bytesIn + $0.bytesOut > $1.bytesIn + $1.bytesOut }
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                ForEach(top.prefix(limit)) { h in
                    HStack {
                        Text(h.displayName).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(Fmt.bytes(h.bytesIn + h.bytesOut)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.caption)
                    .accessibilityElement(children: .combine)
                }
                if top.count > limit {
                    Text("and \(top.count - limit) more").font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
    }
}

private struct AppDetails: View {
    var app: AppStat
    var hosts: [String: HostStat]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HostList(title: "Top hosts", hosts: app.hosts.compactMap { hosts[$0] })
            SeenRows(first: app.firstSeen, last: app.lastSeen)
            if let path = app.bundlePath {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
                .controlSize(.small)
                .padding(.top, 2)
            }
        }
    }
}

private struct SeenRows: View {
    var first: Date
    var last: Date

    var body: some View {
        DetailRow(label: "First seen", value: first.formatted(date: .omitted, time: .standard))
        DetailRow(label: "Last seen", value: last.formatted(.relative(presentation: .named, unitsStyle: .wide)))
    }
}

private struct DetailRow: View {
    var label: String
    var value: String
    var dimmed = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .foregroundStyle(dimmed ? .tertiary : .primary)
                .monospacedDigit()
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
    }
}

private struct CopyButton: View {
    var title: String
    var value: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            withAnimation(.snappy) { copied = true }
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                withAnimation(.snappy) { copied = false }
            }
        } label: {
            Label(copied ? "Copied" : title, systemImage: copied ? "checkmark" : "doc.on.doc")
                .contentTransition(.symbolEffect(.replace))
        }
        .controlSize(.small)
        .accessibilityLabel(copied ? "Copied" : title)
    }
}
