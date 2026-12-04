# NeoLinker desktop app

Flutter application for Windows x64 and macOS Apple Silicon. It combines
BLE provisioning, device-hotspot discovery and web configuration, CT-Disc
LAN discovery, QR entry, environment checks, and receipt/history export.
The current source version is `0.4.0`, defined in [pubspec.yaml](pubspec.yaml).

## Run and verify

Use Flutter **3.47.8** (Dart 3.13.7), matching CI. Windows builds require
Visual Studio C++ desktop tools and NuGet on PATH; macOS builds require
Xcode and CocoaPods. From this directory:

```bash
flutter pub get
flutter gen-l10n
flutter analyze
flutter test
flutter run -d windows
# On macOS: flutter run -d macos
```

`flutter pub get` and platform builds regenerate native plugin registration.
`flutter gen-l10n` regenerates Dart localization classes from `lib/l10n/*.arb`.
These generated files must not be committed.

Run the complete repository check from the repository root:

```bash
bash tool/ci.sh check
```

Hardware-independent tests are in `test/`. The Windows integration tests in
`integration_test/` exercise the built app and an optional physical CT-Prov
device. Run `tool/verify.ps1` from PowerShell for that sequence; reports and
transcripts are written under the system temporary directory.

## Source map

| Path | Responsibility |
| --- | --- |
| `lib/app.dart` | App shell, locale/theme selection, settings integration |
| `lib/app_metadata.dart` | Displayed identity; version must match pubspec |
| `lib/provisioning/` | Discovery/session orchestration, QR parsing, drafts |
| `lib/services/` | Host probes, Wi-Fi/settings actions, web console, exports |
| `lib/shell/` | Pages and app-specific widgets |
| `lib/l10n/app_zh.arb` | Chinese translation template |
| `lib/l10n/app_en.arb` | English translations |
| `windows/`, `macos/` | Native hosts, permissions, icons, and pairing/WLAN bridges |

History is held in memory for the current run and clears when the app exits.
Receipts and history become files only when copied/exported by the user.
Settings persistence currently uses `%APPDATA%/NeoLinker`; without APPDATA,
the default store is disabled.

Keep code, comments, tests, and configuration in English. Chinese UI copy
belongs in ARB resources; tests reference localized getters. Non-ASCII
protocol/input fixtures may use Unicode escapes to preserve their bytes.
Design values and usage rules live in
[neolinker_ui](../../packages/neolinker_ui/README.md) and
[design-rules.md](../../docs/design-rules.md).

After verification, remove generated files from the repository root:

```bash
python3 tool/repository.py clean --dry-run
python3 tool/repository.py clean
```

Keep source assets such as icons and fonts; cleanup removes only reproducible
build/dependency output, generated localization/registration, and temporary files.
