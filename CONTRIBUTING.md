# Contributing to NeoLinker

Bug reports, fixes, documentation, and translations are welcome. For major
features, open an issue first to align on scope.

## Setup and verification

Install Flutter **3.47.8** (Dart 3.13.7), matching CI, and Python 3 for
repository hygiene checks. Windows native builds need Visual Studio 2022
C++ desktop tools and NuGet on PATH. macOS builds need Xcode and CocoaPods.
See [README](README.md#build-from-source) for app build commands.

From the repository root:

```bash
bash tool/ci.sh check
```

This resolves dependencies, generates app localizations, analyzes, and
tests every package, the BLE diagnostic example, and the desktop app.
`build` adds a Windows release build; `build-macos` adds a macOS release
build. Run native builds on their corresponding hosts. For Windows app
integration tests and an optional device probe, use `tool/verify.ps1`;
its reports and transcript go to the system temporary directory.

Before handing over a clean source workspace:

```bash
python3 tool/repository.py check
python3 tool/repository.py clean --dry-run
python3 tool/repository.py clean
```

Dependency metadata, generated localizations/plugin registration, test
output, and builds are reproducible and must not be committed. Icon/font
assets are intentional application inputs and must be retained.

## Code conventions

- Use English in identifiers, comments, test descriptions, diagnostics,
  and configuration. Chinese UI text belongs in `app_zh.arb`; also update
  `app_en.arb` and run `flutter gen-l10n` before analysis. Tests should use
  localization getters. Preserve non-ASCII input fixtures with Unicode
  escapes when testing byte lengths, URIs, or localized OS output.
- Shared widgets receive localized labels from the app layer.
- Use `context.nl` colors and the design tokens. `tokens.dart` is maintained
  by hand under [design-rules.md](docs/design-rules.md); no token generator
  is needed.
- Match the surrounding style. Analysis warnings and infos are fatal in CI.
- Add meaningful tests for behavior changes. Extend shared golden vectors
  when changing the protocol; use host-aware seams for native behavior.

The app is in `apps/desktop_app`; protocol, discovery, session, and UI code
live under `packages/`. Prefer fixing the smallest responsible package.

## Commits and pull requests

Use Conventional Commits (`feat:`, `fix:`, `docs:`, `test:`, `chore:`,
`refactor:`, `perf:`, `ci:`), an imperative subject under 50 characters,
and no trailing period. Keep PRs focused, describe the final behavior and
validation, and link related issues. The Windows and macOS CI jobs must
pass. Native build coverage follows the workflow conditions described in
[README](README.md#verification-and-cleanup).

Contributions are licensed under this repository's [Apache-2.0](LICENSE).

## Bug and security reports

Use the issue templates. Include the app version shown in the sidebar,
OS version, device model, transport, and reproduction steps. Windows
connection logs are written to `%TEMP%\neolinker_desktop.log`; attach the
relevant log or exported receipt after removing sensitive details.

Report security issues privately using [SECURITY.md](SECURITY.md).
