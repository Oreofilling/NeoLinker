// Config workspace (v7d workbench): one module at a time behind a context
// bar — the capability list is the hub, each row opens exactly that
// module's form, drafts survive every move, and the side rail previews the
// aggregate payload for delivery. Layout: left pane scrolls on its own,
// the right rail (device info + preview) stays visible with the deliver
// action pinned to its bottom. Hosts phases choosingSections /
// editingConfig / delivering / operationError.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:neolinker_ui/neolinker_ui.dart';
import 'package:provisioning_session/provisioning_session.dart';

import '../../l10n/app_localizations.dart';
import '../../l10n/labels.dart';
import '../../provisioning/provisioning_controller.dart';
import '../../provisioning/section_editing.dart';
import 'scan_page.dart';
import 'section_form.dart';

/// Text-editable fields per section (switches/dropdowns bind directly).
const _textFieldsBySection = <String, List<String>>{
  'wifi': ['ssid', 'password', 'bssid'],
  'cellular': ['apn', 'username', 'password', 'pin'],
  'halow': ['ssid', 'password', 'country'],
  'comm': <String>[],
  'ethernet': ['ip', 'gateway', 'netmask'],
  'mqtt': ['host', 'port', 'client_id', 'username', 'password', 'topic'],
  'webhook': ['url', 'secret', 'header'],
};

/// Credential-ish wire fields masked in the payload preview unless the
/// operator explicitly reveals them.
const _secretKeys = {'password', 'secret', 'pin'};
const _mask = '••••••••';

class ConfigPage extends StatefulWidget {
  const ConfigPage({super.key, required this.controller});

  final ProvisioningController controller;

  @override
  State<ConfigPage> createState() => _ConfigPageState();
}

class _ConfigPageState extends State<ConfigPage> {
  final Map<String, TextEditingController> _textControllers = {};
  final Set<TextEditingController> _staleControllers = {};

  /// Module whose form is on screen (null = the module list). Page-local on
  /// purpose: the controller owns the drafts; this only picks the view.
  String? _activeSection;
  bool _showPlain = false;

  ProvisioningController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _ensureTextControllers();
    controller.addListener(_syncControllers);
  }

  @override
  void dispose() {
    controller.removeListener(_syncControllers);
    for (final textController in _textControllers.values) {
      textController.dispose();
    }
    _disposeStaleControllers();
    super.dispose();
  }

  void _disposeStaleControllers() {
    if (_staleControllers.isEmpty) return;
    final batch = _staleControllers.toList();
    _staleControllers.clear();
    for (final textController in batch) {
      textController.dispose();
    }
  }

  /// Creates controllers for text fields of the editing sections and schedules
  /// disposal for sections removed from the round after the current frame so
  /// any unmounting EditableText detaches cleanly before disposal.
  void _ensureTextControllers() {
    final active = controller.editingSections.toSet();
    final staleKeys = [
      for (final key in _textControllers.keys)
        if (!active.contains(key.split('.').first)) key,
    ];
    if (staleKeys.isNotEmpty) {
      for (final key in staleKeys) {
        final removed = _textControllers.remove(key);
        if (removed != null) _staleControllers.add(removed);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _disposeStaleControllers();
      });
    }
    for (final name in controller.editingSections) {
      final declared = controller.capabilities!.sections
          .firstWhere((section) => section.name == name)
          .fields;
      for (final field in _textFieldsBySection[name] ?? const <String>[]) {
        if (!declared.contains(field)) continue;
        final key = '$name.$field';
        _textControllers.putIfAbsent(
          key,
          () => TextEditingController(text: _draftText(name, field)),
        );
      }
    }
  }

  String _draftText(String section, String field) {
    final draft = controller.drafts[section];
    if (draft == null) return '';
    final value = fieldValue(draft, field);
    return value == null ? '' : '$value';
  }

  /// Keeps controllers aligned with drafts when values change outside text
  /// input (config.get prefill, scan-result pick). Only touches fields whose
  /// text actually differs, while preserving empty/unparseable port edits so
  /// validation errors stay visible instead of snapping the box to '0'.
  void _syncControllers() {
    for (final entry in _textControllers.entries) {
      final parts = entry.key.split('.');
      final section = parts.first;
      final field = parts.last;
      final text = _draftText(section, field);
      if (field == 'port' &&
          text == '0' &&
          int.tryParse(entry.value.text) == null) {
        continue;
      }
      if (entry.value.text != text) {
        entry.value.text = text;
      }
    }
  }

  ConfigSectionKind? _sectionKind(String name) {
    for (final section in controller.capabilities?.sections ?? const []) {
      if (section.name == name) return section.kind;
    }
    return null;
  }

  /// Leading icon per known section name (v6 icon pass) — unknown names fall
  /// back to a generic slider so future sections still get a mark.
  static IconData _sectionIcon(String name) => switch (name) {
    'wifi' => Icons.wifi,
    'cellular' => Icons.cell_tower,
    'mqtt' => Icons.cloud_upload,
    'ethernet' => Icons.lan,
    'webhook' => Icons.webhook,
    _ => Icons.tune,
  };

  bool _isScannable(String name) =>
      controller.capabilities?.sections.any(
        (section) => section.name == name && section.scannable,
      ) ??
      false;

  void _onFieldChanged(String section, String field, Object? value) {
    final draft = controller.drafts[section];
    if (draft == null) return;
    // Numeric text fields parse to int. An empty or unparseable port writes 0
    // (failing 1..65535 validation visibly) instead of silently retaining the
    // stale previous port; qos is optional and returns to null.
    var effective = value;
    if (field == 'port' || field == 'qos') {
      if (value is String) {
        final parsed = int.tryParse(value);
        effective = field == 'port' ? (parsed ?? 0) : parsed;
      }
    }
    controller.updateDraft(applyFieldValue(draft, field, effective));
  }

  Object _maskValue(Object? node) {
    if (node is Map) {
      return {
        for (final entry in node.entries)
          entry.key:
              entry.value is String &&
                  entry.value.isNotEmpty &&
                  _secretKeys.contains(entry.key)
              ? _mask
              : _maskValue(entry.value),
      };
    }
    if (node is List) return [for (final item in node) _maskValue(item)];
    return node ?? const {};
  }

  /// True when any opened module carries operator input — the gate for the
  /// discard confirmation on session cancel (v7d product ask #4).
  bool get _hasUnsavedInput =>
      controller.editingSections.any((s) => _sectionFilledCount(s) > 0);

  /// Cancel the session: straight back to scanning when nothing was typed;
  /// with input on the line, a confirm dialog offers keep-editing vs the
  /// destructive discard — losing a typed Wi-Fi password to a stray click
  /// is never okay.
  Future<void> _confirmCancelSession() async {
    if (!_hasUnsavedInput) {
      controller.rescan();
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => _cancelDialog(dialogContext),
    );
  }

  Widget _cancelDialog(BuildContext dialogContext) {
    final dc = dialogContext.nl;
    final dl = AppLocalizations.of(dialogContext)!;
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: Container(
        width: 400,
        padding: const EdgeInsets.all(20),
        // v7d: only overlays (dialogs, popovers) get the light shadow —
        // this one surface floats, everything below stays flat.
        decoration: BoxDecoration(
          color: dc.card,
          borderRadius: BorderRadius.circular(NLRadii.radiusLg),
          boxShadow: NLShadows.overlay,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.warning_amber_rounded, size: 18, color: dc.warning),
                const SizedBox(width: 8),
                Text(
                  dl.cfgCancelDialogTitle,
                  style: NLType.cardTitle.copyWith(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              dl.cfgCancelDialogBody,
              style: NLType.body.copyWith(color: dc.mutedForeground),
            ),
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                NLButton(
                  label: dl.cfgCancelKeep,
                  variant: NLButtonVariant.secondary,
                  onPressed: () => Navigator.of(dialogContext).pop(),
                ),
                const SizedBox(width: 8),
                NLButton(
                  label: dl.cfgCancelDiscard,
                  variant: NLButtonVariant.destructive,
                  onPressed: () {
                    Navigator.of(dialogContext).pop();
                    controller.rescan();
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.nl;
    final l = AppLocalizations.of(context)!;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        // The page mounts at choosingSections and transitions in place when
        // the operator opens a module — controllers must materialize on that
        // notification, not only in initState (fields render only when their
        // controller exists).
        _ensureTextControllers();
        final phase = controller.phase;
        final choosing = phase == SessionPhase.choosingSections;
        final delivering = phase == SessionPhase.delivering;
        final rejected = phase == SessionPhase.operationError;
        // The module list is the hub: it shows before the first open and
        // again on every back; the open module keeps its page through
        // delivering / rejection. A dropped link freezes whatever view is
        // up under a modal (drafts are kept, reconnect resumes in place).
        final onList =
            choosing ||
            _activeSection == null ||
            !controller.editingSections.contains(_activeSection);
        final left = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (rejected) ...[
              _rejectedBanner(c, l),
              const SizedBox(height: 12),
            ],
            onList
                ? _moduleListPane(c, l, delivering)
                : _modulePane(c, l, delivering),
          ],
        );
        // v7d workbench: the context bar spans the top; below it the form
        // column scrolls on its own while the right rail (identity +
        // preview + pinned deliver) stays in view — the primary action is
        // always on screen no matter how long the form.
        final body = Column(
          children: [
            _ctxBar(c, l),
            Divider(height: 1, thickness: 1, color: c.border),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  // Below ~940px the rail drops under the forms as plain
                  // stacked cards (one shared scroll) instead of squeezing
                  // both columns.
                  if (constraints.maxWidth < 940) {
                    return SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1120),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            left,
                            const SizedBox(height: 14),
                            _deviceInfoCard(c, l),
                            if (controller.editingSections.isNotEmpty) ...[
                              const SizedBox(height: 14),
                              _previewCard(c, l),
                              const SizedBox(height: 14),
                              NLCard(
                                child: Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: _deliverBlock(c, l, delivering),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    );
                  }
                  return Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1180),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(
                                20,
                                16,
                                14,
                                20,
                              ),
                              child: left,
                            ),
                          ),
                          SizedBox(width: 344, child: _rail(c, l, delivering)),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        );
        if (phase != SessionPhase.linkLost) return body;
        // Scrim + dialog over the frozen form: the form stays visible (and
        // dead) underneath, the dialog owns every interaction.
        return Stack(
          fit: StackFit.expand,
          children: [
            body,
            ModalBarrier(
              color: c.background.withValues(alpha: 0.62),
              dismissible: false,
            ),
            Center(child: _linkLostDialog(c, l)),
          ],
        );
      },
    );
  }

  /// Sticky right rail: the scrolling part holds device identity and the
  /// payload preview; the deliver action pins to the bottom edge so it
  /// never scrolls out of reach.
  Widget _rail(NLColors c, AppLocalizations l, bool delivering) {
    final editing = controller.editingSections.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(6, 16, 20, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _deviceInfoCard(c, l),
                if (editing) ...[
                  const SizedBox(height: 14),
                  _previewCard(c, l),
                ],
              ],
            ),
          ),
        ),
        if (editing)
          Container(
            padding: const EdgeInsets.fromLTRB(6, 12, 20, 16),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: c.border)),
            ),
            child: _deliverBlock(c, l, delivering),
          ),
      ],
    );
  }

  /// Link-lost modal (v7c): explains the drop, keeps the drafts, offers
  /// reconnect / back to the device list. NE101 sleeps ~1 min after its
  /// config window opens, so the wake hint rides along with the body.
  Widget _linkLostDialog(NLColors c, AppLocalizations l) {
    final busy = controller.reconnecting;
    return Container(
      width: 430,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: c.card,
        border: Border.all(color: c.border),
        borderRadius: BorderRadius.circular(NLRadii.radiusLg),
        boxShadow: NLShadows.overlay,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.bluetooth_disabled, size: 18, color: c.error),
              const SizedBox(width: 8),
              Text(
                l.linkLostTitle,
                style: NLType.cardTitle.copyWith(fontWeight: FontWeight.w700),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            controller.linkLostDuringDelivery
                ? l.linkLostDeliveringBody
                : l.linkLostBody,
            style: NLType.aux.copyWith(color: c.mutedForeground, height: 1.55),
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            decoration: BoxDecoration(
              color: c.warningBg,
              borderRadius: BorderRadius.circular(NLRadii.radiusMd),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.tips_and_updates_outlined,
                  size: 14,
                  color: c.warning,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    l.linkLostWakeHint,
                    style: NLType.aux.copyWith(
                      fontSize: 11,
                      color: c.mutedForeground,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (controller.linkReconnectFailed) ...[
            const SizedBox(height: 10),
            Text(
              l.linkLostReconnectFailed,
              style: NLType.aux.copyWith(fontSize: 11, color: c.error),
            ),
          ],
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              NLButton(
                label: l.linkLostBackToList,
                variant: NLButtonVariant.secondary,
                onPressed: busy ? null : controller.rescan,
              ),
              const SizedBox(width: 8),
              NLButton(
                label: busy ? l.linkLostReconnecting : l.linkLostReconnect,
                onPressed: busy ? null : controller.reconnectLink,
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Session context strip: connected device identity + way out of the
  /// session. The connected badge stays visible through every config phase.
  Widget _ctxBar(NLColors c, AppLocalizations l) {
    final info = controller.deviceInfo;
    final candidate = controller.selectedCandidate;
    final name = info?.deviceName ?? candidate?.modelHint ?? '';
    final serial = info?.serialNumber;
    final signal = candidate?.signal;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      child: Row(
        children: [
          Icon(Icons.link, size: 16, color: c.success),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
            ),
          ),
          if (serial != null) ...[
            const SizedBox(width: 10),
            Text(serial, style: NLType.mono.copyWith(color: c.mutedForeground)),
          ],
          if (signal != null) ...[
            const SizedBox(width: 10),
            SignalBars(signal: signal),
            const SizedBox(width: 5),
            Text(
              l.scanSignal(signal),
              style: NLType.mono.copyWith(color: c.mutedForeground),
            ),
          ],
          const SizedBox(width: 10),
          NLBadge(label: l.topbarConnected, variant: NLBadgeVariant.success),
          const Spacer(),
          NLButton(
            label: l.btnCancelSession,
            variant: NLButtonVariant.secondary,
            size: NLButtonSize.sm,
            onPressed: _confirmCancelSession,
          ),
        ],
      ),
    );
  }

  /// Module list (the hub): capability-driven rows grouped by kind — the
  /// list is the only entry point, one row opens exactly one module (§10:
  /// the form is built from capabilities, never hardcoded per model).
  Widget _moduleListPane(NLColors c, AppLocalizations l, bool delivering) {
    final caps = controller.capabilities;
    final info = controller.deviceInfo;
    if (caps == null) return const SizedBox.shrink();
    final poePower = info?.power.contains('poe') ?? false;
    final network = caps.sections
        .where(
          (section) => _sectionKind(section.name) != ConfigSectionKind.service,
        )
        .toList();
    final service = caps.sections
        .where(
          (section) => _sectionKind(section.name) == ConfigSectionKind.service,
        )
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l.cfgSectionsTitle, style: NLType.pageTitle),
        const SizedBox(height: 12),
        if (service.isNotEmpty) ...[
          _groupLabel(c, l.cfgGroupService),
          for (final section in service)
            _moduleRow(c, l, section, poePower: false, delivering: delivering),
          const SizedBox(height: 6),
        ],
        if (network.isNotEmpty) ...[
          _groupLabel(c, l.cfgGroupNetwork),
          for (final section in network)
            _moduleRow(
              c,
              l,
              section,
              poePower: poePower,
              delivering: delivering,
            ),
        ],
      ],
    );
  }

  Widget _groupLabel(NLColors c, String text) => Padding(
    padding: const EdgeInsets.fromLTRB(2, 0, 0, 8),
    child: Text(
      text,
      style: NLType.aux.copyWith(
        fontWeight: FontWeight.w600,
        letterSpacing: 0.4,
        color: c.mutedForeground,
      ),
    ),
  );

  /// One module row: the whole card is the entry. The right side answers
  /// "what have I already filled here" — the count comes from the live
  /// draft, so coming back mid-round shows progress at a glance. A brand
  /// cyan dot marks modules that already carry input (v7d: selection and
  /// progress are cyan, status colors stay out of it).
  Widget _moduleRow(
    NLColors c,
    AppLocalizations l,
    ConfigSection section, {
    required bool poePower,
    required bool delivering,
  }) {
    final tappable = section.configurable && !delivering;
    final inRound = controller.editingSections.contains(section.name);
    final filled = _sectionFilledCount(section.name);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: NLCard(
        child: InkWell(
          borderRadius: BorderRadius.circular(NLRadii.radiusLg),
          onTap: tappable ? () => _openSection(section.name) : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                // Fixed-width slot so rows keep their alignment whether or
                // not the dot is showing.
                SizedBox(
                  width: 8,
                  child: Center(
                    child: Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: filled > 0 ? c.accentCyan : Colors.transparent,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Icon(
                  _sectionIcon(section.name),
                  size: 16,
                  color: c.mutedForeground,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          l.sectionLabel(section.name),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (!section.configurable) ...[
                        const SizedBox(width: 6),
                        NLBadge(
                          label: l.capsSectionReadonly,
                          variant: NLBadgeVariant.muted,
                        ),
                      ],
                      if (section.scannable) ...[
                        const SizedBox(width: 6),
                        NLBadge(
                          label: l.capsSectionScannable,
                          variant: NLBadgeVariant.info,
                        ),
                      ],
                      // PoE is a power attribute of device.info (§13.3):
                      // shown on the ethernet row when power contains poe.
                      if (poePower && section.name == 'ethernet') ...[
                        const SizedBox(width: 6),
                        NLBadge(
                          label: l.capsPoePower,
                          variant: NLBadgeVariant.info,
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                if (section.configurable) ...[
                  _countChip(
                    c,
                    filled > 0 ? l.cfgRowFilled(filled) : l.cfgRowEmpty,
                    filled > 0,
                  ),
                  if (inRound) ...[
                    const SizedBox(width: 4),
                    IconButton(
                      key: ValueKey('config.remove.${section.name}'),
                      tooltip: l.cfgRemoveModule,
                      icon: Icon(
                        Icons.close,
                        size: 15,
                        color: c.mutedForeground,
                      ),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 24,
                        minHeight: 24,
                      ),
                      visualDensity: VisualDensity.compact,
                      onPressed: delivering
                          ? null
                          : () => _removeSection(section.name),
                    ),
                  ],
                  const SizedBox(width: 6),
                ],
                Icon(
                  Icons.chevron_right,
                  size: 16,
                  color: tappable ? c.mutedForeground : c.border,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Border-only count chip on a module row: same radius/padding language as
  /// NLBadge, but outlined — content state lives in the text weight/color.
  Widget _countChip(NLColors c, String label, bool filled) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(NLRadii.radiusSm),
      border: Border.all(color: filled ? c.mutedForeground : c.border),
    ),
    child: Text(
      label,
      style: NLType.mono.copyWith(
        fontWeight: filled ? FontWeight.w600 : null,
        color: filled ? c.foreground : c.mutedForeground,
      ),
    ),
  );

  /// Filled-field count for one module row. Bools count when on; ints never
  /// count alone (a default port is not content).
  /// Counts declared fields whose current draft value carries meaningful
  /// content beyond the section's untouched default (so opening DHCP Ethernet,
  /// default Comm, or disabled MQTT with default port 1883 does not falsely
  /// look edited, while prefilled non-default values and any changed field do).
  int _sectionFilledCount(String name) {
    final draft = controller.drafts[name];
    if (draft == null) return 0;
    final baseline = defaultSectionFor(
      name,
      declaredNetworks: controller.declaredNetworks,
    );
    var count = 0;
    for (final field in _declaredFields(name)) {
      final value = fieldValue(draft, field);
      if (value == fieldValue(baseline, field)) continue;
      if (value is bool) {
        if (value) count++;
      } else if (value is String) {
        if (value.isNotEmpty) count++;
      } else if (value != null) {
        count++;
      }
    }
    return count;
  }

  /// Row tap → open exactly one module. The controller grows the round;
  /// the page just records which form is on screen.
  Future<void> _openSection(String name) async {
    await controller.openSection(name);
    if (!mounted) return;
    setState(() => _activeSection = name);
  }

  void _backToModules() => setState(() => _activeSection = null);

  void _removeSection(String name) {
    controller.removeSection(name);
    if (_activeSection == name) {
      setState(() => _activeSection = null);
    }
  }

  /// One module on screen: back button on top, the module's form below.
  /// The form's fields/problems/text controllers come from the controller's
  /// drafts — switching modules never drops what was typed.
  Widget _modulePane(NLColors c, AppLocalizations l, bool delivering) {
    final name = _activeSection;
    final draft = name == null ? null : controller.drafts[name];
    if (name == null || draft == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            NLButton(
              label: l.cfgBackToModules,
              icon: Icons.arrow_back,
              variant: NLButtonVariant.secondary,
              size: NLButtonSize.sm,
              onPressed: delivering ? null : _backToModules,
            ),
            const Spacer(),
            NLButton(
              key: ValueKey('config.removeActive.$name'),
              label: l.cfgRemoveModule,
              icon: Icons.close,
              variant: NLButtonVariant.ghost,
              size: NLButtonSize.sm,
              onPressed: delivering ? null : () => _removeSection(name),
            ),
          ],
        ),
        const SizedBox(height: 8),
        SectionFormCard(
          section: draft,
          fields: _declaredFields(name),
          problems: controller.sectionProblems[name] ?? const [],
          declaredNetworks: controller.declaredNetworks,
          enabled: !delivering,
          textController: (field) => _textControllers['$name.$field'],
          onFieldChanged: (field, value) => _onFieldChanged(name, field, value),
          scanPanel: _isScannable(name)
              ? _scanPanel(c, l, name, enabled: !delivering)
              : null,
        ),
      ],
    );
  }

  List<String> _declaredFields(String name) => controller.capabilities!.sections
      .firstWhere((section) => section.name == name)
      .fields;

  /// Rejected round (v7d banner style): light red fill + 3px left bar —
  /// an error state, not a content card.
  Widget _rejectedBanner(NLColors c, AppLocalizations l) {
    final problem = controller.lastProblem;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: c.errorBg,
        borderRadius: BorderRadius.circular(NLRadii.radiusLg),
        border: Border(left: BorderSide(color: c.error, width: 3)),
      ),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l.formErrorTitle,
            style: NLType.cardTitle.copyWith(fontSize: 13, color: c.error),
          ),
          if (problem != null) ...[
            const SizedBox(height: 6),
            Text(
              problem.message ?? problem.reason,
              style: NLType.mono.copyWith(color: c.mutedForeground),
            ),
          ],
          const SizedBox(height: 10),
          NLButton(
            label: l.formBackToEdit,
            size: NLButtonSize.sm,
            onPressed: controller.editAgain,
          ),
        ],
      ),
    );
  }

  Widget _scanPanel(
    NLColors c,
    AppLocalizations l,
    String name, {
    required bool enabled,
  }) {
    final active = controller.scanSection == name;
    final scanning = controller.networkScanning && active;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        NLButton(
          label: scanning ? l.formScanning : l.formScanNetworks,
          size: NLButtonSize.sm,
          variant: NLButtonVariant.secondary,
          onPressed: enabled && !scanning
              ? () => controller.scanNetworks(name)
              : null,
        ),
        if (active && controller.scanItems.isNotEmpty) ...[
          const SizedBox(height: 10),
          for (final network in controller.scanItems) _scanTile(c, l, network),
          if (controller.scanMore)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: NLButton(
                label: l.formLoadMore,
                size: NLButtonSize.sm,
                variant: NLButtonVariant.ghost,
                onPressed: enabled && !controller.networkScanning
                    ? controller.loadMoreNetworks
                    : null,
              ),
            ),
        ],
      ],
    );
  }

  Widget _scanTile(NLColors c, AppLocalizations l, ScanNetwork network) {
    final country = network.extras['country'];
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: InkWell(
        borderRadius: BorderRadius.circular(NLRadii.radiusMd),
        onTap: () => controller.pickNetwork(network),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(NLRadii.radiusMd),
            border: Border.all(color: c.border),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  network.displayName,
                  overflow: TextOverflow.ellipsis,
                  style: NLType.body,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                l.scanSignal(network.signal),
                style: NLType.mono.copyWith(color: c.mutedForeground),
              ),
              if (network.channel != null) ...[
                const SizedBox(width: 8),
                Text(
                  l.formScanChannel(network.channel!),
                  style: NLType.mono.copyWith(color: c.mutedForeground),
                ),
              ],
              if (country is String) ...[
                const SizedBox(width: 8),
                Text(
                  l.formScanCountry(country),
                  style: NLType.mono.copyWith(color: c.mutedForeground),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Device identity card (top of the rail): model / firmware / serial
  /// badges plus the current network note.
  Widget _deviceInfoCard(NLColors c, AppLocalizations l) {
    final info = controller.deviceInfo;
    final caps = controller.capabilities;
    return NLCard(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l.cfgDeviceInfo, style: NLType.cardTitle),
            const SizedBox(height: 10),
            if (info != null)
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  NLBadge(
                    label: l.capsDeviceModel(info.model),
                    variant: NLBadgeVariant.info,
                  ),
                  NLBadge(
                    label: l.capsDeviceFirmware(info.firmware),
                    variant: NLBadgeVariant.muted,
                  ),
                  NLBadge(
                    label: l.capsDeviceSerial(info.serialNumber),
                    variant: NLBadgeVariant.muted,
                  ),
                ],
              )
            else
              const NLSkeleton(width: 240, height: 22),
            if (caps != null) ...[
              const SizedBox(height: 10),
              Text(
                caps.currentNetwork == null
                    ? l.capsNetworkNever
                    : l.capsCurrentNetwork(caps.currentNetwork!),
                style: NLType.aux.copyWith(
                  fontSize: 11,
                  color: c.mutedForeground,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Payload preview with credential masking (§13 masking applies to
  /// display; the delivered payload itself stays plaintext over the link).
  /// The deliver action lives outside this card — pinned in the rail footer
  /// on wide layouts, in its own card on the narrow stack.
  Widget _previewCard(NLColors c, AppLocalizations l) {
    final payload = controller.assembleDraftPayload();
    final body = _showPlain ? payload.payload : _maskValue(payload.payload);
    final text = const JsonEncoder.withIndent('  ').convert(body);
    return NLCard(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text(l.cfgPreview, style: NLType.cardTitle)),
                NLButton(
                  label: _showPlain ? l.btnHidePlain : l.btnShowPlain,
                  variant: NLButtonVariant.ghost,
                  size: NLButtonSize.xs,
                  onPressed: () => setState(() => _showPlain = !_showPlain),
                ),
              ],
            ),
            const SizedBox(height: 10),
            // Payload in a bordered box: raw mono text floating on the card
            // reads unfinished; a frame gives the preview a clear boundary.
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 260),
              child: Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(NLRadii.radiusMd),
                  border: Border.all(color: c.border),
                ),
                padding: const EdgeInsets.all(10),
                child: SingleChildScrollView(
                  child: SelectableText(
                    text,
                    style: NLType.mono.copyWith(color: c.mutedForeground),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Round summary + the pinned primary action.
  Widget _deliverBlock(NLColors c, AppLocalizations l, bool delivering) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The round is "every module you opened" — no content rule decides
        // what ships (a service-only round is legal, §13.4), so the gate is
        // simply: at least one module opened.
        Text(
          controller.editingSections.isEmpty
              ? l.cfgEmptyRound
              : l.cfgDeliverCount(controller.editingSections.length),
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: NLButton(
            label: delivering ? l.formDelivering : l.formSubmit,
            onPressed: delivering || controller.editingSections.isEmpty
                ? null
                : _submit,
          ),
        ),
      ],
    );
  }

  /// Submit, then keep the operator facing the marks: a validation block
  /// leaves problems on a specific module — jump to the first one so they
  /// are never on a page that is not on screen.
  Future<void> _submit() async {
    await controller.submit();
    if (!mounted) return;
    if (controller.phase != SessionPhase.editingConfig) return;
    for (final name in controller.editingSections) {
      if ((controller.sectionProblems[name] ?? const []).isNotEmpty) {
        setState(() => _activeSection = name);
        break;
      }
    }
  }
}
