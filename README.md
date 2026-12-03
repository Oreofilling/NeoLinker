<div align="right">

**English** | [简体中文](README.zh-CN.md)

</div>

# NeoLinker

[![CI](https://github.com/camthink-ai/NeoLinker/actions/workflows/ci.yml/badge.svg)](https://github.com/camthink-ai/NeoLinker/actions/workflows/ci.yml)
[![License: Apache-2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg?logo=apache)](LICENSE)

NeoLinker is a desktop tool (Windows and macOS) for discovering and
configuring **CamThink NE-series low-power AI cameras** and the **EK410
e-paper display** — over Bluetooth LE, the device's own hotspot, or the
local network.

It is a companion tool, not firmware. Over Bluetooth, put a device into
configuration mode, pick it up in NeoLinker, and the app walks you through
connect → configure → deliver, leaving a per-device receipt you can keep or
export. Over a device hotspot or the LAN, NeoLinker opens the device's own
web page inside the app (a hotspot is joined first). The UI is bilingual
(English / 中文) with light and dark themes.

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
- **Receipts & history** — every completed session writes a plain-text
  receipt per device; past sessions are listed and exportable.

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

v0.3.0, the current release, predates EK410 support, NE301 Bluetooth
provisioning and the macOS build, and has two known issues that are fixed
on `main`: nothing is scanned on any channel when Bluetooth is unavailable
(turn Bluetooth on or plug in a USB adapter), and the MQTT form has no
server-address field.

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
the commands are the same with `macos` in place of `windows`.

```bash
git clone https://github.com/camthink-ai/NeoLinker.git
cd neolinker/apps/desktop_app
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
│   ├── ap_discovery_adapter/  # SoftAP discovery adapter (Windows WLAN SSID scan)
│   └── ct_disc_adapter/       # CT-Disc LAN discovery adapter (multicast announce listener)
├── design/                    # Brand mark (chain-N): SVG masters + PNG exports
└── tool/                      # CI entry, design-token and app-icon generators
```

## Development notes

- **Localizations** — UI copy lives in
  `apps/desktop_app/lib/l10n/app_*.arb` (zh is the template language, en the
  second). Run `flutter gen-l10n` after editing; analyze fails on stale
  generated files. Components in `neolinker_ui` never hardcode copy — labels
  are passed in, already localized.
- **Design tokens** — `packages/neolinker_ui/lib/src/tokens.dart` is
  generated by `tool/gen_tokens.py`; don't hand-edit it. Widgets read colors
  via `context.nl.*`, never raw hex.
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
  (UDP multicast + MQTT)

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). This project follows the
[Contributor Covenant](CODE_OF_CONDUCT.md); security reports go through
[SECURITY.md](SECURITY.md), not public issues.

## License

Apache-2.0 — see [LICENSE](LICENSE). Copyright 2026 CamThink Team.
