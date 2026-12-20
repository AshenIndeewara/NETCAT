# NETCAT

A macOS menu bar app that shows your network at a glance: live upload/download speed in the menu bar, and a panel with traffic per website and app, devices on your Wi-Fi, connection health, system usage and history.

<img src="Resources/AppIcon.png" width="128" alt="NETCAT icon">

Requires macOS 14 (Sonoma) or newer on Apple Silicon.

## Features

**Menu bar**
- Live ↓/↑ speed, updated every second. Styles: speed text, compact, mini graph, or icon only.
- MB/s or Mbps, plus an optional CPU temperature (°C or °F).

**Overview tab**
- Live speed graph and session totals.
- Wi-Fi card: network name, signal strength, channel/band, link rate, nearby networks and channel advice.
- Connection card: router and internet latency, loss, diagnosis ("Your Wi-Fi is the bottleneck" / "Your ISP or VPN is slow"), public IP, ISP, location and a VPN badge.
- CPU, memory, disk and CPU temperature rings.

**Traffic tab**
- Every site and app your Mac talks to, with bytes in/out and live rates, since launch.
- Names, best available first: real website name (optional, see below) → hostname → IP, with the owning company underneath ("Google", "Amazon AWS", "Cloudflare").
- Group by company or by site, search, and sort by total, download, upload or recent.

**Devices tab**
- Devices on your Wi-Fi/LAN with names from your router and Bonjour, device-type icons, rename and "trusted" marks.
- Notification when a new device joins.
- Works when a VPN owns the default route and on macOS versions that hide the ARP table.

**System tab**
- CPU history, memory breakdown, swap and pressure, disk usage, top apps by CPU and memory.
- Temperatures: hottest CPU core with a 1-minute graph, macOS thermal state, average/max per group (CPU performance and efficiency cores, chip, GPU, Neural Engine, SSD, battery, board), fan speeds on Macs with fans, and an "All sensors" list. Read from the Apple Silicon sensors without admin rights.
- On-demand folder size scan of your home folder.

**History tab**
- Usage per hour, day or month (stored locally in SQLite), top apps and top sites.
- Monthly data cap tracking with alerts, and alerts for large uploads.

**Speed test**
- Latency, download and upload against Cloudflare.

**Settings**
- General: launch at login, refresh rate, units, menu bar style, menu bar temperature, °C/°F.
- Appearance: System/Light/Dark, accent colors (including custom), line or bar graphs, compact layout.
- Network: hide local traffic, company names, real website names (helper), grouping, latency target, device scanning and alerts.
- Alerts: data cap, large uploads, high ping, CPU temperature.
- Data: history retention, database size, export CSV, clear history.

## Build and run

```bash
./scripts/build-app.sh          # builds build/NETCAT.app (release, ad-hoc signed)
open build/NETCAT.app
```

To keep it, copy `build/NETCAT.app` to `/Applications` and turn on **Settings → General → Launch at login**.

Development:

```bash
swift build
swift test
```

Regenerate the app icon (needs Pillow in a local venv):

```bash
python3 -m venv .venv-icon && .venv-icon/bin/pip install Pillow   # first time
.venv-icon/bin/python scripts/make_icon.py
```

## Permissions and privacy

| Prompt | Used for |
|---|---|
| Notifications | New-device, data cap, upload and ping alerts |
| Local Network | Finding devices on your Wi-Fi |
| Location | Reading Wi-Fi network names (macOS requires it) |
| Files and Folders | Only when you scan folder sizes |

- Everything stays on your Mac. Internet requests (latency check, public IP, company lookup, speed test) use normal system routing, so they go through your VPN when it is on.
- Traffic that bypasses the VPN on purpose (device scan, router ping, router name lookups) only ever goes to private LAN addresses, so your real IP isn't exposed.

### Real website names (optional helper)

**Settings → Network → Show real website names** reads the site name each HTTPS connection announces in its first packet (TLS SNI). It needs read-only packet access, granted by a small helper installed with your admin password:

- It installs `/Library/LaunchDaemons/com.ashen.netcat.bpf.plist`, which gives the `admin` group read-only access to `/dev/bpf*` at boot. NETCAT can observe packets, never send them.
- A kernel filter passes only outgoing HTTPS packets, and only the handshake is parsed. Page contents are never read.
- Remove it anytime with **Settings → Network → Remove Helper…**. If NETCAT was already deleted:

```bash
sudo launchctl bootout system /Library/LaunchDaemons/com.ashen.netcat.bpf.plist
sudo rm -f /Library/LaunchDaemons/com.ashen.netcat.bpf.plist
sudo chgrp wheel /dev/bpf*; sudo chmod g-rw /dev/bpf*
```

Limits: QUIC/HTTP3 connections (common for YouTube/Google) and sites using Encrypted Client Hello don't expose a name; those fall back to the company name.

## Project layout

```
Sources/NETCAT/
  App/        app entry, AppModel (owns and wires all monitors)
  Shared/     preferences, formatting, shell runner, notifications, models
  UI/         panel, menu bar label, settings, settings window, shared components
  Speed/      interface byte counters → menu bar speed
  Traffic/    nettop sampling, company lookup (ASN DNS), SNI reader, BPF helper
  Devices/    LAN scan (router DNS, ping, ARP, Bonjour), vendor table
  Health/     Wi-Fi (CoreWLAN), latency, public IP, speed test
  History/    SQLite storage, charts, data cap and upload alerts
  System/     CPU, memory, disk, top apps, folder scan
Tests/NETCATTests/   unit tests (parsers, logic, formatting)
Resources/           Info.plist, app icon
scripts/             build-app.sh, make_icon.py
```

## Performance

Measured on an Apple Silicon Mac with the panel closed:

| | Before tuning | Now |
|---|---|---|
| Memory | 146 MB and climbing | 30–50 MB, flat |
| Memory growth while the panel draws (2 min) | +80 MB | +1 MB |
| CPU when idle | ~15% | ~2–4% |

## Known limitations

- Apple Silicon only (no universal build yet). Ad-hoc signed, so other Macs need right-click → Open.
- With a VPN on, the VPN app's own connection also appears in Traffic, so totals there count that traffic twice.
- Device makers can't be shown when macOS hides MAC addresses. Devices without a name are remembered by IP.
- Real website names only cover connections that start after the helper is running.

## Changelog

### 0.2.0 — 2026-12-20

**Added**
- Temperatures card on the System tab: hottest CPU core with history, thermal state, per-group average/max, fan RPM (Macs with fans), and all raw sensors.
- CPU temperature ring on the Overview tab.
- Optional CPU temperature in the menu bar (Settings → General).
- °C / °F setting.
- Alert when the CPU stays above a chosen temperature for a minute (Settings → Alerts, default 95 °C, off by default).

Sensors come from an undocumented Apple Silicon interface; unused channels (negative values, the 30 °C idle placeholder) are filtered out. A future macOS update could rename or hide them.

### 0.1.0 — 2026-12-20

**Added**
- Menu bar speed with four display styles. Panel with Overview, Traffic, Devices, System and History tabs, and a speed test.
- Settings window: General, Appearance (themes, accent colors), Network, Alerts, Data.
- Traffic per website and app from `nettop`, with reverse DNS names.
- Wi-Fi device discovery with Bonjour names, renaming, trusted marks and new-device notifications.
- Wi-Fi health, latency monitor, public IP/ISP and VPN detection.
- SQLite history with charts, data cap and large-upload alerts, CSV export.
- System usage: CPU, memory, disk, top apps, folder sizes.
- App icon, generated by `scripts/make_icon.py`.
- Company names for every IP via Team Cymru's IP-to-ASN DNS service.
- Real website names from TLS SNI with an optional, removable helper.
- Traffic grouping by company or by site.
- Notification logging, so failed alerts show up in Console.
- Custom latency target (Settings → Network → Latency check): any domain or IP, default `1.1.1.1`, with quick picks. Measured over HTTPS, falling back to ping when the target doesn't serve HTTPS.

**Changed**
- Device discovery now uses router DNS names, a ping sweep, ARP and Bonjour together, and uses the Wi-Fi interface when a VPN owns the default route.
- A device counts as online only when it actually replies. Router DNS names are used for labels only.
- Internet latency is measured with an HTTPS request instead of ICMP ping, so it works through VPNs that drop ping.
- The router gateway is found on the Wi-Fi interface when a VPN is active.
- Public IP lookup uses Cloudflare (no rate limit), with ipinfo.io as a fallback. Failed lookups retry after a minute instead of every poll.
- The Settings window comes to the front instead of opening behind other apps.
- The panel's views are built only while it is visible, and slower polling applies when it is closed.
- The "Reset devices" confirmation text matches what it does.

**Removed**
- ICMP ping to 1.1.1.1 as the internet latency source (replaced by HTTPS timing).
- ipinfo.io as the primary public IP source (now a fallback only).
- ARP-only device discovery (ARP is now one of several sources).
- Automatic animations on once-a-second numbers and rings. Numbers now update instantly; tab switches and expanding rows still animate.

**Fixed**
- Devices tab was empty while a VPN was connected.
- Disconnected devices stayed "online" until their router lease expired.
- New-device banners didn't show while NETCAT was the active app.
- The Connection card showed 100% loss and "Unavailable" with a VPN on.
- Memory grew about 40 MB/min and idle CPU was about 15%: the closed panel was still redrawing, and polling ran at full speed.
- Crash on launch (integer overflow in the website-name check counter).
- Color hex values rounded incorrectly, so `#FF2D55` came back as `#FF2D54`.
- "Remove Helper" was hidden once website names were turned off.
