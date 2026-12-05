# 1PanelClient

iOS client for [1Panel](https://1panel.cn) — the open-source Linux server management panel.

Built natively with Swift + SwiftUI, it manages your servers remotely via the 1Panel v2 OpenAPI.

> 中文文档：[README-CN.md](README-CN.md)
>
> Full feature list & details: [FEATURES.md](FEATURES.md) (Chinese)

## Features

### Overview (Home)
- Real-time resource cards (load / CPU / memory / per-mount disks, 3s polling) with quick access to monitor charts
- Website / app (with upgradable count) / database / container stat cards, tapping jumps to the module
- Panel & system info (version, IP, timezone, distro, kernel, uptime), upgrade banner with release notes, certificate expiry countdown
- Multi-node overview card

### Manage

**Apps**
- **Apps** — Installed app management (start/stop, restart, logs, uninstall, parameter rebuild), app store install, upgrades (line-level Compose diff adoption)
- **AI** — Model accounts & model pool (multi-provider, availability check), agents (message channels, skill market, plugin market, multi-role, chat sessions), MCP Server, Ollama local models, vLLM instances, model downloader (HuggingFace / ModelScope)
- **Websites** — Create wizard (one-click deploy / reverse proxy / static site), groups & batch ops, OpenResty management & Nginx config editing; details include HTTPS config, logs and full settings (domains, default docs, rate limiting, reverse proxy, load balancing, password access, CORS, real IP, rewrite, hotlink protection, redirects, PHP runtime, linked resources, basic info); website monitoring (QPS / visitor trends / request logs)
- **Runtimes** — PHP / Node.js / Python / Go / Java / .NET runtime management (Websites hub entry): create wizard / edit / start-stop / delete (linked-website check), build logs & container terminal; PHP config editor (php.ini params / disabled functions / upload limits), FPM performance tuning (concurrency presets), FPM status, slow log, php.ini / php-fpm.conf source editing, container config, extensions & extension templates, process supervisor; Node.js module management (install / update / uninstall)
- **Certificates** — List & details (apply / upload / re-apply / download / delete / application logs), ACME accounts, DNS accounts, self-signed CA (create / issue)
- **Databases** — MySQL / MariaDB / PostgreSQL / MongoDB / Redis instance management, database & user CRUD, connection info, password/permission changes, status & performance tuning, database terminal
- **Containers** — Container list / create wizard / edit / upgrade / details / terminal / live monitoring; images (pull / update / tag / prune / registries), compose templates, networks, volumes, Docker daemon config

**Host**
- **SSH** — Local & remote host terminals (SwiftTerm), host management, SSH keys, live sessions, quick commands, retained panel sessions
- **Files** — Directory browsing, upload / download (transfer queue), wget remote download (live progress), archive & extract, permissions, trash, favorites, text editing
- **Monitor** — Load / CPU / memory / disk I/O / network history charts (1h–7d), monitor settings
- **Processes** — Live process & network connections, search & sort, kill process
- **Firewall** — Port / IP rules, port forwarding, panel port whitelist, Docker port guard, rule import/export

**Toolbox**
- Fail2ban (blocklists / config editing), FTP (account management), antivirus (ClamAV rules / reports), process supervisor, disk management (partition / mount), cache cleanup

**Advanced**
- KVM virtual machine management (available in the community edition since panel v2.5.0, previously 1Panel Pro only; the community edition allows 1 VM): VM create / power / edit / delete / convert-to-template, VNC console (in-house RFB over WebSocket: Tight / hextile / RAW decoding, touch & hardware-keyboard input), monitoring charts, snapshots, disk resize, ISO images (local upload / remote download), templates, networks (NAT / Bridge / Macvtap) & storage pools, orphaned-data cleanup
- GPU monitoring, WAF (status / monitoring / blocklists & IP groups / per-site / global config), website monitoring, multi-node management (1Panel Pro; the whole app follows the current node)

**Panel**
- Panel settings (basic, device DNS / hosts, license), alerts (rules / logs / Email · Bark · Webhook delivery), backup accounts (MINIO / OSS / WebDAV / SFTP etc., 11 types), cronjobs (shell / backup / snapshot / URL / log-cleanup types, records, import & export, script library), snapshots (create / restore / import), task center, logs (panel / operation / SSH login / system)

### UX
- Unified list interactions across the app: tap to open, long-press for the action menu (enable/disable, edit, delete, etc.)
- Outlined-style form component system (pattern catalog: [UI组件形态手册.md](UI组件形态手册.md), Chinese), instant EN/中文 switching, adaptive iPad layout (sidebar / icon bar / bottom tab)

### Settings
- Multi-server management (credentials stored in Keychain), connection testing, group management
- "HTTPS only" toggle (off by default; when enabled, all plaintext `http://` panel addresses are rejected, and saving an HTTP address shows a plaintext-risk warning)
- App Lock (independent Face ID / Touch ID and 4-digit passcode toggles; the app locks when either is on; turning one off requires verification, and the passcode can't be changed — turn it off and on again to set a new one)
- Appearance (system / light / dark) and UI language (English / Chinese, applied instantly)

### Home Screen Widgets
- Server status widget and container quick-actions widget (interactive App Intents buttons)

See [FEATURES.md](FEATURES.md) for detailed per-module descriptions (Chinese).

## Screenshots

<!-- TODO: add screenshots -->

## Requirements

- iOS 26.0+ (matches the project deployment target)
- Xcode 26+
- 1Panel v2 (OpenAPI must be enabled and an API Key created on the panel; v1 is not supported)

## Installation

### Option 1: LiveContainer (no jailbreak, recommended)

1. Download the latest `1PanelClient.ipa` from [Releases](https://github.com/xy2026yi/1PanelClient/releases)
2. Transfer the IPA to your iPhone
3. Import and run it with [LiveContainer](https://github.com/khanhduytran0/LiveContainer)

### Option 2: Sideload

If you have an Apple Developer account or a sideload tool (AltStore / Sideloadly / TrollStore), sign and install the IPA directly.

### Option 3: Build from source

```bash
git clone https://github.com/xy2026yi/1PanelClient.git
cd 1PanelClient
```

Open `1PanelClient.xcodeproj` in Xcode, change the Bundle ID and Team, then Build & Run on a real device.

## Building an IPA from Source

The repo ships an unsigned-IPA packaging script (no certificate needed):

```bash
cd 1PanelClient
./build-ipa.sh                    # outputs to ~/Desktop/1PanelClient.ipa
./build-ipa.sh ~/path/to/output.ipa  # custom output path
```

The generated IPA is unsigned, suitable for LiveContainer or sideload tools.

## Running Tests

```bash
cd 1PanelClient
xcodebuild test -project 1PanelClient.xcodeproj -scheme 1PanelClient \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

Or simply press Cmd+U in Xcode. The Swift Testing suite covers: the token signing algorithm (fixed MD5 vectors), API response envelope parsing, Keychain CRUD, connection security policy (plaintext http detection / HTTPS-only enforcement), app upgrade Compose diffs, monitor chart windows, node & multi-node models, website & WAF monitoring models, App Intents, and localization.

## Project Structure

```
1PanelClient/
├── 1PanelClient/                # Main app target
│   ├── _PanelClientApp.swift    # App entry
│   ├── ContentView.swift
│   ├── Assets.xcassets
│   └── Features/                # Feature modules (Main/Overview/Manage/Apps/
│   │                            #   Websites/Certificates/Databases/Containers/
│   │                            #   Cronjobs/Terminal/Firewall/Process/Toolbox/
│   │                            #   Backups/Logs/Server/Settings …)
├── PanelShared/                 # Code shared between app and widgets
│   ├── Core/                    # APIClient / APIEndpoints / KeychainStore /
│   │                            #   ServerManager / SecurityGate
│   ├── Models/                  # Data models (API responses, entities)
│   ├── Intents/                 # App Intents (Shortcuts / widget interaction)
│   └── Shared/                  # Common components, design tokens, i18n
├── PanelWidgets/                # Widget extension (server status / container quick ops)
├── 1PanelClientTests/           # Unit tests (Swift Testing)
├── scripts/                     # i18n helper scripts (migration / sync)
└── build-ipa.sh                 # Unsigned IPA packaging script
```

## Tech Stack

| Item | Details |
|------|---------|
| Language | Swift 5 |
| UI framework | SwiftUI (NavigationStack push navigation) |
| Minimum OS | iOS 26.0 |
| Networking | URLSession + Combine |
| Terminal | Native URLSessionWebSocketTask |
| Secure storage | Keychain Services (shared with widgets via App Group) |
| Crypto | CryptoKit (MD5 token generation) |
| Widgets | WidgetKit + App Intents |
| Testing | Swift Testing |

## 1Panel API Authentication

The app uses the token authentication scheme of the 1Panel v2 OpenAPI:

```
Timestamp = Unix timestamp (seconds)
Token     = MD5("1panel" + APIKey + Timestamp)

Headers:
  1Panel-Token:     <Token>
  1Panel-Timestamp: <Timestamp>
```

Create the API Key on the 1Panel panel under "Panel Settings → API"; it is stored in the iPhone's Keychain.

## License

This project is licensed under [GPL-3.0](../LICENSE).
