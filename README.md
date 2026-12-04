<div align="right">

**English** | [简体中文](README.zh-CN.md)

</div>

<p align="center">
  <img src="design/png/neolink-logo-tile-512.png" width="96" alt="NeoLinker">
</p>

<h1 align="center">NeoLinker</h1>

<p align="center">
  <strong>Your cameras, on your network.</strong><br>
  Find a CamThink NE-series low-power AI camera, or an EK410 e-paper display, on the desktop.<br>
  Bluetooth writes the configuration and keeps a receipt. A hotspot or the LAN opens the device's own page inside the app.
</p>

<p align="center">
  <a href="https://github.com/camthink-ai/NeoLinker/actions/workflows/ci.yml"><img src="https://github.com/camthink-ai/NeoLinker/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache_2.0-blue.svg?logo=apache" alt="License: Apache-2.0"></a>
</p>

<p align="center">
  <a href="https://github.com/camthink-ai/NeoLinker/releases"><strong>Download for Windows</strong></a>
  &nbsp;·&nbsp;
  <a href="#macos">macOS</a>
  &nbsp;·&nbsp;
  <a href="#documentation">Protocol docs</a>
</p>

<p align="center">
  <code>3</code> channels: Bluetooth, hotspot, LAN
  &nbsp;&nbsp;·&nbsp;&nbsp;
  <code>5</code> steps, from connect to receipt<br>
  <code>4</code> devices: NE101, NE301, NE503, EK410
  &nbsp;&nbsp;·&nbsp;&nbsp;
  <code>0</code> cloud accounts. Configuration stays on this machine
</p>

The UI is bilingual (English / 中文) with light and dark themes. NeoLinker is a companion tool, not firmware: no case opened, no cable. Wake a device, pick it in the list, and fill in only the modules it says it supports.

## From self-check to receipt

The six pictures are renders of the real controls. Copy comes from the app's own strings. Device names, serials and addresses are sample data.

A Bluetooth session always takes the same five steps: **connect → read capabilities → configure → deliver → receipt**. A dropped link keeps what you typed; reconnect and deliver again.

<table>
<tr>
<td width="50%" valign="top">
<img src="docs/readme/discover-selfcheck-en.webp" alt="Self-check: Bluetooth ready, Wi-Fi limited until Location Services is granted, then the scan starts">
<br><strong>Self-check before the first scan</strong><br>
On launch the app checks the Bluetooth adapter, the Wi-Fi adapter and the LAN. A limited channel says where to fix it. It is not quietly dropped.
</td>
<td width="50%" valign="top">
<img src="docs/readme/discover-scan-en.webp" alt="Scan list: NE101, NE301, NE503 and EK410 in one table with channel, signal and status">
<br><strong>Three channels, one list</strong><br>
Bluetooth advertisements, hotspot SSIDs and LAN announcements share the columns: channel, signal, idle or lost, last seen. Scan the code on the device to highlight the one you want.
</td>
</tr>
<tr>
<td width="50%" valign="top">
<img src="docs/readme/configure-sections-en.webp" alt="Configuration modules the device declared, with the request about to be sent">
<br><strong>The form asks only what the device declared</strong><br>
Capabilities are read before any field appears. Undeclared fields are never shown and never sent. The panel beside the form is the single request, with secrets masked.
</td>
<td width="50%" valign="top">
<img src="docs/readme/configure-wifi-en.webp" alt="Wi-Fi form prefilled with the current network and a scan taken on the device">
<br><strong>Networks are scanned on the device</strong><br>
Open a module and the current values are already there. When the module supports it, the device lists networks with signal and channel. Type a hidden name directly. Modules you never open stay as they are.
</td>
</tr>
<tr>
<td width="50%" valign="top">
<img src="docs/readme/receipts-result-en.webp" alt="Delivery result: the device saved Wi-Fi, cellular and MQTT, with copy and export">
<br><strong>A plain-text receipt</strong><br>
The device confirms it saved the configuration. The receipt is a name, serial, model, the modules written and a timestamp — paste it into a ticket as-is. What happens next is up to the device, and the page says so.
</td>
<td width="50%" valign="top">
<img src="docs/readme/receipts-history-en.webp" alt="Session history for this run, ready to export">
<br><strong>History lasts for this run</strong><br>
Finished sessions are listed in order and can be exported as a table. Quit the app and the list is gone. Nothing is filed off this machine.
</td>
</tr>
</table>

A hotspot device and the NE503 do not enter those five steps. NeoLinker joins the hotspot, or finds the device on the LAN, then opens the device's own page inside the app.

## Features

- **Environment self-check** — on launch the app checks each transport
  (BLE adapter, WLAN, LAN) and shows readiness before you start.
- **Multi-channel discovery** — BLE advertisement scan, device hotspot
  SSID scan, and LAN discovery ([CT-Disc](#device-support)), with model
  filtering, pagination, and QR-code entry (scan or upload the code printed
  with the device).
- **Phase-driven provisioning** (BLE) — the session moves through connect →
  read capabilities → configure → deliver → result; a dropped link is
  detected and one click resumes in place.
- **Capability-driven config forms** — the device reports the config
  modules it supports (Wi-Fi, cellular, MQTT, webhook, …); forms are
  built from that report and prefilled with current values.
- **Embedded web pages** — the configuration page of a hotspot device and
  the NE503 management page open inside the app instead of a browser.
- **Receipts & history** — completed sessions create in-memory receipts
  for the current run; receipts and history can be copied or exported.
  History clears when the app exits.

## Device support

| Device | BLE (in-app provisioning) | Device hotspot (opens the device web page) | LAN (CT-Disc) | Notes |
| ------ | :---: | :---: | :---: | ----- |
| NE101  | ✅ | ✅ | — | Primary target |
| NE301  | ✅ | ✅ | — | Wi-Fi, cellular, MQTT and webhook configuration |
| NE503  | — | — | ✅ | LAN discovery + embedded management page |
| EK410  | ✅ | ✅ | — | E-ink display endpoint (ESP32-C61, firmware 1.3.10+); its hotspot is WPA2-PSK protected and the app joins it itself |

The in-app provisioning session runs over BLE. A device found over its
hotspot is configured on the device's own web page, which NeoLinker opens
inside the app after joining the hotspot; the NE503 is found on the LAN and
its management page opens the same way.

## Download

Grab the latest `NeoLinker_v*_windows_x64.zip` from
[Releases](https://github.com/camthink-ai/NeoLinker/releases), unzip, and run
`NeoLinker.exe`. No installer.

Requirements: Windows 10/11 x64, the WebView2 Evergreen runtime (preinstalled
on Windows 11 and most updated Windows 10), and a Bluetooth adapter for the
BLE channel.

The source version is `0.3.0`. Features described here reflect the current
checkout; tagged downloads may contain an earlier feature set. Consult
the notes attached to the release you download.

## macOS

The macOS build supports Apple Silicon and shares the Windows feature set:
BLE / device-hotspot / LAN discovery, provisioning, receipts, the
self-check's Wi-Fi state, embedded device web pages and camera QR scanning.
Discovering and joining a device hotspot has been verified on a real Mac
(Apple silicon, macOS 26) with an NE101.

Scanning for device hotspots needs Location Services access: macOS only
shows Wi-Fi network names to apps that have it, and NeoLinker never reads
your position. The first scan asks for it; while it is not granted the AP
channel shows as limited, and the AP card's details offer a shortcut to
the setting.

To get a build, run the CI workflow manually with the build option
enabled and download the `neolinker-macos-arm64` artifact. It is unsigned:
right-click the app and choose Open.

If the embedded console cannot load, its failure panel can open the page
in the system browser. If the camera cannot open, image upload still works.

## Build from source

Prerequisites for the Windows build:

- Windows 10/11 x64
- [Flutter 3.47.8](https://docs.flutter.dev/get-started/install/windows)
  (pinned — newer stable versions currently fail `flutter analyze` on
  deprecation infos this tree hasn't migrated to yet; see
  [ci.yml](.github/workflows/ci.yml))
- Visual Studio 2022 Build Tools with the *Desktop development with C++*
  workload
- `nuget.exe` on `PATH` (the WebView2 plugin restores its NuGet package at
  build time)

To build the macOS app you need macOS with Xcode and CocoaPods instead;
the commands are the same with `macos` in place of `windows`. Install
Python 3 as well to run repository hygiene checks and cleanup.

```bash
git clone https://github.com/camthink-ai/NeoLinker.git
cd NeoLinker/apps/desktop_app
flutter pub get
flutter gen-l10n          # regenerate localizations after ARB edits
flutter analyze
flutter test
flutter run -d windows    # or: flutter build windows --release
```

CI runs analyze + test for every package on every push, on a Windows and a
macOS runner. The Windows release build runs only on `v*` tags and manual
dispatch, which is also when the build artifacts (`neolinker-windows-x64`,
`neolinker-macos-arm64`) are uploaded. Entry point:
[tool/ci.sh](tool/ci.sh).

## Verification and cleanup

From the repository root, with Flutter 3.47.8 and Python 3 on PATH:

```bash
bash tool/ci.sh check
python3 tool/repository.py check
python3 tool/repository.py clean --dry-run
python3 tool/repository.py clean
```

The check resolves dependencies, generates app localizations, analyzes, and
runs tests for all packages, the BLE hardware diagnostic example, and the
desktop app. `build` adds the Windows release build; `build-macos` adds the
macOS release build. Native builds require their corresponding host.
Windows CI builds on version tags or manual build requests; macOS CI
checks and builds on every run. Build artifacts are uploaded only for
version tags or manual build requests.

On Windows, `tool/verify.ps1` also runs app integration tests and optionally
probes a physical CT-Prov device. Reports and transcripts are stored under
`%TEMP%/neolinker-verification/`. Set `NEOLINK_SIGNING_DIRECTORY` only when
running its optional signed MSIX packaging step.

Cleanup removes build output, caches, dependency metadata, generated
localizations/plugin registration, and temporary verification files.
Committed fonts, application icons, SVG masters, and reusable brand PNGs
are application/design assets and are retained. Rerun `flutter pub get`
and `flutter gen-l10n` before the next analysis/build after cleanup.

Code, comments, test names, and configuration use English. Chinese UI
translations remain in ARB resources, and localized documentation may use
Chinese. `tool/repository.py check` enforces these source rules in CI.

## Repository layout

```text
neolinker/
├── apps/desktop_app/          # Desktop app (Flutter; Windows, macOS)
├── packages/
│   ├── neolinker_ui/          # Design system: OKLCH tokens + base widgets
│   ├── ct_prov_core/          # CT-Prov/1 codec: fragmentation + envelopes + error codes
│   ├── test_vectors/          # CT-Prov/1 golden vectors (adverts / fragments / envelopes)
│   ├── discovery_domain/      # Discovery domain model, three channels unified
│   ├── provisioning_session/  # Provisioning session state machine
│   ├── communication_domain/  # Config node schemas + validation
│   ├── ble_universal/         # universal_ble adapter (scan bridge + GATT channel)
│   ├── ble_adapter/           # CT-Prov BLE adapter (advert parsing + GATT transport)
│   ├── softap_transport/      # CT-Prov over softAP HTTP (same session semantics as BLE)
│   ├── ap_discovery_adapter/  # SoftAP discovery + Windows WLAN joins (macOS bridge in app)
│   └── ct_disc_adapter/       # CT-Disc LAN discovery adapter (multicast announce listener)
├── design/                    # Brand mark (chain-N): SVG masters + PNG exports
└── tool/                      # CI, source hygiene/cleanup, hardware verification, icon generator
```

## Development notes

- **Localizations** — UI copy lives in
  `apps/desktop_app/lib/l10n/app_*.arb` (zh is the template language, en the
  second). Run `flutter gen-l10n` after editing; analyze fails on stale
  generated files. Components in `neolinker_ui` never hardcode copy — labels
  are passed in, already localized.
- **Design tokens** — `packages/neolinker_ui/lib/src/tokens.dart` is
  maintained by hand under [design-rules.md](docs/design-rules.md). Widgets
  read colors via `context.nl.*`. The retired prototype generator is removed.
- **Brand mark** — masters live in `design/` (`logo.svg`, `logo-tile.svg`);
  the in-app mark is the `NLLogo` widget; icons are regenerated with
  `tool/gen_app_icon.py`. Keep the three in sync when geometry changes.

## Documentation

The wire protocols this app implements are published in [`docs/`](docs/):

- [CT-Prov/1 — Communication Provisioning Protocol](docs/ct-prov-protocol.md)
  (BLE GATT + softAP HTTP bindings)
- [CT-Prov/1 — Configuration Schema](docs/ct-config-schema.md)
  (fields of every `config.set` section)
- [CT-Disc — Device Discovery & Management Protocol](docs/ct-disc-protocol.md)
  (protocol specification covers UDP multicast and MQTT; this client
  implements multicast announcements and opens device web management)

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). This project follows the
[Contributor Covenant](CODE_OF_CONDUCT.md); security reports go through
[SECURITY.md](SECURITY.md), not public issues.

## License

Apache-2.0 — see [LICENSE](LICENSE). Copyright 2026 CamThink Team.
