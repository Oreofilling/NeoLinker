# Repository guidance

Guidance for coding agents working in this repository. Human contributors:
see [CONTRIBUTING.md](CONTRIBUTING.md).

## Commands

Use Flutter **3.47.8** and its bundled Dart 3.13.7, matching
[CI](.github/workflows/ci.yml). There is no top-level Flutter package.

```bash
bash tool/ci.sh check          # all packages, BLE example, and desktop app
bash tool/ci.sh build          # checks plus Windows release build
bash tool/ci.sh build-macos    # checks plus macOS release build
python3 tool/repository.py check
python3 tool/repository.py clean --dry-run
python3 tool/repository.py clean
```

For a single package, run `flutter pub get`, `flutter analyze`, and
`flutter test` inside it. In `apps/desktop_app`, run `flutter gen-l10n`
after dependency resolution and after any ARB edit, before analysis.
Linux CI runs analyze and test on every push and on pull requests from
forks. Windows and macOS release builds run on version tags or a manual
build request, which is also when artifacts are uploaded. A newer push
to the same branch cancels the run still in progress.

## Conventions

- Use English in identifiers, comments, test descriptions, configuration,
  and diagnostics. Chinese translation text belongs only in ARB resources;
  localized documentation may remain in Markdown. Tests use localized
  getters; Unicode escapes are appropriate for non-ASCII input fixtures.
- Keep both `app_zh.arb` (template) and `app_en.arb` complete. Generated
  localization classes and native plugin registrants are ignored.
- Shared `neolinker_ui` components receive localized labels from callers.
- Maintain `packages/neolinker_ui/lib/src/tokens.dart` by hand according to
  [design-rules.md](docs/design-rules.md). Widgets use `context.nl` colors.
- Brand geometry changes must update SVG masters, `NLLogo`, and
  `tool/gen_app_icon.py` together in their shared 0..96 coordinate space.
- Keep generated builds, caches, dependency metadata, logs, and verification
  reports out of source control. Verification reports belong in the system
  temporary directory. Run cleanup after local verification when handing
  over a source-only workspace.
- Use Conventional Commits with imperative subjects under 50 characters.
- Do not add secrets or internal infrastructure details to source or docs.

## Architecture

- `ct_prov_core` and `test_vectors`: wire format and shared golden vectors;
  see [protocol](docs/ct-prov-protocol.md) and
  [configuration schema](docs/ct-config-schema.md).
- `discovery_domain` and adapters: BLE, hotspot SSID, and CT-Disc multicast
  discovery merged into one registry.
- `provisioning_session`: capabilities, CT-Prov operations, phase machine,
  and resource cleanup hooks.
- `communication_domain`: section values, capability gates, validation,
  and payload construction.
- `apps/desktop_app`: orchestration and UI. BLE uses in-app provisioning;
  hotspot and LAN flows open device web pages in the embedded console.

Windows and macOS are supported native hosts; macOS releases target Apple
Silicon. Platform behavior needs injectable seams and host-aware tests,
as demonstrated by `apps/desktop_app/test/mac_wlan_test.dart`.
