# NeoLinker desktop design rules

Reviewed against the current implementation on 2026-12-03. Color and motion
values live in `packages/neolinker_ui/lib/src/tokens.dart`, maintained by
hand. This document defines usage; update both together when design changes.

## 1. Surfaces

| Surface | Light | Dark | Use |
| --- | --- | --- | --- |
| `background` | `#F6F7F9` | `#0B0D12` | Page content background |
| `sidebar` | `#FAFAFB` | `#0D1016` | Navigation column |
| `card` | `#FFFFFF` | `#12151B` | Interactive modules, important results, forms |
| `hoverBg` | `#F1F2F4` | `#191D24` | Hovered rows and input surfaces |

Content lifts through surface contrast. Cards have no shadows; dialogs and
popovers may use `NLShadows.overlay` through `NLCard(elevated: true)`.
Dark borders use `#262B34`, darkening to `#343B46` on hover. Light borders
use foreground alpha at 11%/18%.

## 2. Focus and status

Brand cyan (`#00919B` light, `#14BBC2` dark) identifies focus, selection, and
current progress: sidebar markers, scan radar, focused inputs/buttons,
selected rows, and links. Selected rows use a 3px cyan edge and
`accentCyanBg`; focus rings use 1.5px spread without blur.

Primary buttons stay monochrome, reversed in dark mode. Success green,
warning amber, and error red represent status independently of focus.

## 3. Card budget

Use full cards for clickable modules, important results, exceptional states,
and form containers. Ordinary lists use divided rows; large sections use
whitespace. Avoid nested cards. Payload previews use a bordered code box.
Errors use `errorBg` with a 3px red leading edge. Empty states use one
bordered container.

## 4. Typography

| NLType role | Size/style | Use |
| --- | --- | --- |
| `pageTitle` | 22 bold | Page headings |
| `pageTitleSub` | 12.5 | Page descriptions |
| `cardTitle` | 15 semibold | Card and section headings |
| `body` | 13 | Body text and form labels |
| `aux` | 11.5 | Hints and metadata |
| `mono` | 11 JetBrains Mono | MAC suffixes, serials, wire fields, timestamps |

NLType defines size, weight, and line height. Callers choose token colors
with `copyWith(color: ...)`.

## 5. Sidebar

Use width 180 with 22px top spacing in the brand area. Active navigation
has a 3px cyan leading edge, tinted background, and cyan icon; inactive
items use `hoverBg` on hover. Keep version and BLE status in the footer.
`pubspec.yaml` supplies native versions; `app_metadata.dart` mirrors the
version for UI/exports and is checked by `app_metadata_test.dart`.

## 6. Discovery

Show channel readiness in a compact row; expand three channel cards on
request. The device table is the primary visual focus. Device rows enter
with a 200ms fade/translation and use a gray hover surface. QR focus uses
a cyan tint and 3px edge; all rows reserve the same edge space. Connection
actions become filled primary buttons on hover.

## 7. Connection timeline

Completed steps use green checks, the current step a cyan pulse, and pending
steps gray circles. Connecting lines reflect completed progress. Show each
step's elapsed time in monospace; a growing duration also diagnoses a
stalled read. Failures use the error treatment from section 3.

## 8. Configuration workspace

Place full-width session context above independently scrolling forms/module
lists. The right panel is 344px wide and contains identity, payload preview,
and the primary action at its bottom. Filled module rows have a 6px cyan
dot in a fixed 8px slot. Below 940px, stack content in one shared scroll.
Cancelling with entered values requires confirmation: continue editing or
a destructive discard/exit action.

## 9. Interaction feedback

Every interactive element needs hover, pressed, and keyboard-focus states.
Filled actions overlay foreground at 8% on hover and 16% when pressed;
outlined actions add fill and a stronger border. Use cyan focus rings and
Enter/Space activation. Keep motion at 150-200ms using NLDurations and
limit movement to transform, opacity, or border color. At most one looped
animation per page should communicate active state.

## 10. Results and history

The primary result action configures the next device. Adjacent copy/export
actions show success feedback for two seconds. Show device name, serial,
model, and full completion timestamp explicitly. History covers the current
run only, clears on exit, and exports as a table; export is disabled when
empty.
