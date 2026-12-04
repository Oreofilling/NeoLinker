# neolinker_ui

NeoLinker Design System: light/dark color tokens, typography, themes, and
shared widgets. `lib/src/tokens.dart` is **maintained by hand**; usage rules
are defined in [design-rules.md](../../docs/design-rules.md). The retired
prototype token generator has been removed.

Use `context.nl` for theme colors and `NLType`, `NLRadii`, and `NLDurations`
for typography, corners, and motion. Content cards use borders and surface
contrast; `NLCard(elevated: true)` is reserved for overlays. Primary actions
are monochrome, while cyan identifies focus, selection, or progress.

Exported widgets include `NLBadge`, `NLButton`, `NLCard`, `NLLogo`,
`NLSkeleton`, and `NLTabBar`. Pass already localized labels from the app;
shared components must not hardcode product copy. Translation resources
belong to `apps/desktop_app/lib/l10n/`.

## Verify

Use the Flutter 3.47.8 toolchain pinned in CI:

```bash
flutter pub get
flutter analyze
flutter test
```

When changing brand geometry, keep `NLLogo`, the SVG masters in `design/`,
and `tool/gen_app_icon.py` aligned in the same 0..96 coordinate space.
The icon generator requires Pillow and updates the Windows icon, macOS
asset catalog, and reusable brand PNG assets.
