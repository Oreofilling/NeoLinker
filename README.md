<div align="right">

**English** | [简体中文](README.zh-CN.md)

</div>

<p align="center">
  <img src="design/png/neolink-logo-tile-512.png" width="88" alt="NeoLinker">
</p>

<h1 align="center">NeoLinker</h1>

<p align="center">
  Desktop configuration for CamThink NE cameras and the EK410 display.<br>
  Bluetooth writes the settings and keeps a receipt. A hotspot or the LAN opens the device's own page in the app.
</p>

<p align="center">
  <a href="https://github.com/camthink-ai/NeoLinker/actions/workflows/ci.yml"><img src="https://github.com/camthink-ai/NeoLinker/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache_2.0-blue.svg?logo=apache" alt="License: Apache-2.0"></a>
</p>

<p align="center">
  <a href="#install"><strong>Install</strong></a>
  &nbsp;·&nbsp;
  <a href="#devices">Devices</a>
  &nbsp;·&nbsp;
  <a href="#protocols">Protocols</a>
</p>

English and 中文, light and dark. A companion to the firmware: no case to open, no cable, no cloud account.

## Walkthrough

Real screens. Device names and addresses are samples.

<table>
<tr>
<td width="50%" valign="top">
<img width="100%" src="docs/readme/discover-selfcheck-en.webp" alt="Self-check: Bluetooth ready, Wi-Fi limited until Location Services is granted">
<br><strong>1 · Self-check.</strong> A limited channel says where to fix it.
</td>
<td width="50%" valign="top">
<img width="100%" src="docs/readme/discover-scan-en.webp" alt="Scan list with NE101, NE301, NE503 and EK410">
<br><strong>2 · One list.</strong> Bluetooth, hotspot and LAN, with signal and status.
</td>
</tr>
<tr>
<td width="50%" valign="top">
<img width="100%" src="docs/readme/configure-sections-en.webp" alt="Only the modules the device declared, beside the request to send">
<br><strong>3 · Declared modules only.</strong> One request, secrets masked.
</td>
<td width="50%" valign="top">
<img width="100%" src="docs/readme/receipts-result-en.webp" alt="Delivery result with a plain-text receipt">
<br><strong>4 · Receipt.</strong> Plain text, once the device confirms the save.
</td>
</tr>
</table>

The list filters by model and pages. Scan or upload the code printed on the device to highlight its row.

## Two paths

**Bluetooth** stays inside the app: connect, read capabilities, configure, deliver, receipt. The form shows only what that device declared — Wi-Fi, cellular, MQTT, webhook, or fewer — already filled with its current values. If the link drops, the form stays; reconnect and deliver again. The receipt and this run's history can be copied or exported. Quit the app and the history is gone.

**Hotspot and LAN** do not run that session. NeoLinker joins the hotspot, or finds the device on the LAN, and opens the device page in the window. If the page does not load, open it in the system browser.

## Devices

| Device | Bluetooth | Hotspot | LAN | |
| ------ | :---: | :---: | :---: | --- |
| NE101 | ✅ | ✅ | — | Primary camera |
| NE301 | ✅ | ✅ | — | Wi-Fi, cellular, MQTT, webhook |
| NE503 | — | — | ✅ | Found on the LAN; management page opens in the app |
| EK410 | ✅ | ✅ | — | E-paper display, ESP32-C61, firmware 1.3.10+. Hotspot is WPA2; the app joins it |

A dash means that device does not use the path. The in-app session is the Bluetooth column.

## Install

### Windows

Download `NeoLinker_v*_windows_x64.zip` from [Releases](https://github.com/camthink-ai/NeoLinker/releases), unzip, and run `NeoLinker.exe`. No installer.

Windows 10/11 x64. WebView2 Evergreen is already on Windows 11 and on most updated Windows 10. Bluetooth needs an adapter.

> This tree is `0.3.0`. A tagged download can be an earlier feature set. Read the notes on the release you take.

### macOS

Apple Silicon, same features as Windows, including camera QR scanning. Joining a device hotspot was verified on a real Mac (Apple silicon, macOS 26) with an NE101.

macOS shows Wi-Fi names only to apps with Location Services on. NeoLinker does not read your position. Until you allow it, the hotspot channel stays limited, and the channel card links to the setting.

There is no signed download. Run the CI workflow with the build option and take the `neolinker-macos-arm64` artifact, then right-click the app and choose Open. If the camera cannot start, upload a photo of the code instead.

## Build

Windows needs [Flutter 3.47.8](https://docs.flutter.dev/get-started/install/windows) (newer stable currently fails `flutter analyze` on deprecations this tree has not migrated; see [ci.yml](.github/workflows/ci.yml)), Visual Studio 2022 Build Tools with the *Desktop development with C++* workload, and `nuget.exe` on `PATH`. macOS needs Xcode and CocoaPods; use `macos` in the last command. Python 3 runs the hygiene checks.

```bash
git clone https://github.com/camthink-ai/NeoLinker.git
cd NeoLinker/apps/desktop_app
flutter pub get
flutter gen-l10n
flutter analyze
flutter test
flutter run -d windows    # or: flutter build windows --release
```

Every push runs analyze and test for all packages on a Windows runner and a macOS runner ([tool/ci.sh](tool/ci.sh)). The Windows release build runs on `v*` tags and manual dispatch. macOS builds on every run. Artifacts (`neolinker-windows-x64`, `neolinker-macos-arm64`) upload only for tags and manual builds.

<details>
<summary>Checks, layout, and design notes</summary>

From the repository root, with Flutter 3.47.8 and Python 3:

```bash
bash tool/ci.sh check
python3 tool/repository.py check
python3 tool/repository.py clean --dry-run
python3 tool/repository.py clean
```

`check` resolves dependencies, generates localizations, analyzes, and tests every package, the BLE hardware example, and the desktop app. `build` adds the Windows release build; `build-macos` adds the macOS one. Each needs its own host.

On Windows, `tool/verify.ps1` runs app integration tests and can probe a physical CT-Prov device. Reports go to `%TEMP%/neolinker-verification/`. Set `NEOLINK_SIGNING_DIRECTORY` only for the optional signed MSIX step.

Cleanup removes build output, caches, dependency metadata, generated localizations, plugin registration, and temporary reports. Fonts, icons, SVG masters, and brand PNGs stay. After cleanup, run `flutter pub get` and `flutter gen-l10n` before the next analyze or build.

Code, comments, test names, and configuration are English. Chinese UI strings stay in ARB files. `tool/repository.py check` enforces that.

```text
neolinker/
├── apps/desktop_app/          # Desktop app (Flutter; Windows, macOS)
├── packages/
│   ├── neolinker_ui/          # OKLCH tokens and base widgets
│   ├── ct_prov_core/          # CT-Prov/1 codec
│   ├── test_vectors/          # CT-Prov/1 golden vectors
│   ├── discovery_domain/      # Three discovery channels, one model
│   ├── provisioning_session/  # Session state machine
│   ├── communication_domain/  # Config schemas and validation
│   ├── ble_universal/         # universal_ble scan bridge and GATT
│   ├── ble_adapter/           # CT-Prov over BLE
│   ├── softap_transport/      # CT-Prov over softAP HTTP
│   ├── ap_discovery_adapter/  # Hotspot discovery and Windows WLAN join
│   └── ct_disc_adapter/       # CT-Disc multicast listener
├── design/                    # Chain-N mark: SVG masters and PNG exports
└── tool/                      # CI, hygiene, hardware checks, icon generator
```

UI copy lives in `apps/desktop_app/lib/l10n/app_*.arb` (Chinese is the template). Run `flutter gen-l10n` after an edit. Widgets in `neolinker_ui` take labels from the caller. Colors are hand-written in `packages/neolinker_ui/lib/src/tokens.dart` ([design-rules.md](docs/design-rules.md)) and read as `context.nl.*`. The mark is `design/logo.svg` and `design/logo-tile.svg`, drawn in the app by `NLLogo`, and exported by `tool/gen_app_icon.py`. Change geometry in all three; they share a 0..96 grid.

</details>

## Protocols

- [CT-Prov/1](docs/ct-prov-protocol.md) — provisioning over BLE GATT and softAP HTTP
- [Configuration schema](docs/ct-config-schema.md) — fields of each `config.set` section
- [CT-Disc](docs/ct-disc-protocol.md) — discovery. The spec also describes MQTT; this client uses multicast announcements and opens the device page

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). This project follows the [Contributor Covenant](CODE_OF_CONDUCT.md). Security reports go through [SECURITY.md](SECURITY.md), not public issues.

## License

Apache-2.0. See [LICENSE](LICENSE). Copyright 2026 CamThink Team.
