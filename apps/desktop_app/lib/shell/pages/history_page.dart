// In-memory receipts for this launch, with device lookup, individual
// receipt details, and single-receipt or whole-run exports.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:neolinker_ui/neolinker_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../l10n/labels.dart';
import '../../provisioning/provisioning_controller.dart';
import '../../services/receipt_export.dart';

class HistoryPage extends StatefulWidget {
  const HistoryPage({
    super.key,
    required this.controller,
    this.exportText = exportTextFile,
  });

  final ProvisioningController controller;
  final Future<bool> Function(String defaultName, String text) exportText;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  bool _exported = false;
  Timer? _exportedTimer;
  final _search = TextEditingController();

  @override
  void dispose() {
    _exportedTimer?.cancel();
    _search.dispose();
    super.dispose();
  }

  ProvisioningController get controller => widget.controller;

  Future<void> _export(AppLocalizations l) async {
    final saved = await widget.exportText(
      'neolinker-history.txt',
      formatHistoryText(controller.sessionHistory, l),
    );
    if (!saved || !mounted) return;
    _exportedTimer?.cancel();
    setState(() => _exported = true);
    _exportedTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _exported = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.nl;
    final l = AppLocalizations.of(context)!;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final query = _search.text.trim().toLowerCase();
        final receipts = controller.sessionHistory.reversed.where((receipt) {
          return [
            receipt.serialNumber,
            receipt.deviceName,
            receipt.model,
          ].any((value) => value.toLowerCase().contains(query));
        }).toList();
        return SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(l.navHistory, style: NLType.pageTitle),
                              const SizedBox(width: 10),
                              // v7d product ask #5: the scope is part of
                              // the data contract — say what "history"
                              // means before the list is trusted.
                              NLBadge(
                                label: l.histRunScope,
                                variant: NLBadgeVariant.info,
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            l.histSub,
                            style: NLType.pageTitleSub.copyWith(
                              color: c.mutedForeground,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    NLButton(
                      label: _exported ? l.btnExported : l.btnExportHistory,
                      icon: _exported ? Icons.check : Icons.save_outlined,
                      variant: _exported
                          ? NLButtonVariant.secondary
                          : NLButtonVariant.ghost,
                      size: NLButtonSize.sm,
                      onPressed: controller.sessionHistory.isEmpty
                          ? null
                          : () => _export(l),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _search,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: l.histSearchHint,
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: MaterialLocalizations.of(context)
                                .deleteButtonTooltip,
                            icon: const Icon(Icons.clear),
                            onPressed: () => setState(_search.clear),
                          ),
                  ),
                ),
                const SizedBox(height: 16),
                if (receipts.isEmpty)
                  _empty(c, l, noMatches: controller.sessionHistory.isNotEmpty)
                else
                  for (var i = 0; i < receipts.length; i++)
                    _receiptRow(
                      c,
                      l,
                      receipts[i],
                      first: i == 0,
                      last: i == receipts.length - 1,
                    ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _empty(NLColors c, AppLocalizations l, {required bool noMatches}) {
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: c.border),
        borderRadius: BorderRadius.circular(NLRadii.radiusLg),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 28),
      child: Center(
        child: Text(
          noMatches ? l.histNoMatches : l.histEmpty,
          style: NLType.aux.copyWith(color: c.mutedForeground),
        ),
      ),
    );
  }

  /// One receipt row: outcome tick, identity, sections, stamp, verdict
  /// badge — separated from its neighbours by hairline dividers.
  Widget _receiptRow(
    NLColors c,
    AppLocalizations l,
    SessionReceipt receipt, {
    bool first = false,
    bool last = false,
  }) {
    return Column(
      children: [
        if (!first) Divider(height: 1, thickness: 1, color: c.border),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Row(
            children: [
              // Delivered receipt: a success tick leads the row so the eye
              // lands on the outcome first.
              Icon(Icons.task_alt, size: 18, color: c.success),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            receipt.deviceName.isEmpty
                                ? receipt.serialNumber
                                : receipt.deviceName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: NLType.body.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (receipt.model.isNotEmpty)
                          NLBadge(
                            label: l.capsDeviceModel(receipt.model),
                            variant: NLBadgeVariant.muted,
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    if (receipt.deviceName.isNotEmpty &&
                        receipt.serialNumber.isNotEmpty)
                      Text(receipt.serialNumber, style: NLType.mono),
                    Text(
                      receipt.sections.isEmpty
                          ? '—'
                          : [
                              for (final section in receipt.sections)
                                l.sectionLabel(section),
                            ].join(' · '),
                      style: NLType.aux.copyWith(color: c.mutedForeground),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Text(
                _stamp(receipt.appliedAt),
                style: NLType.mono.copyWith(color: c.mutedForeground),
              ),
              const SizedBox(width: 10),
              NLBadge(label: l.histSuccess, variant: NLBadgeVariant.success),
              const SizedBox(width: 10),
              NLButton(
                label: l.histViewReceipt,
                icon: Icons.chevron_right,
                variant: NLButtonVariant.ghost,
                size: NLButtonSize.xs,
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => _ReceiptDialog(
                    receipt: receipt,
                    exportText: widget.exportText,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (last) Divider(height: 1, thickness: 1, color: c.border),
      ],
    );
  }

  static String _stamp(DateTime at) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(at.month)}-${two(at.day)} ${two(at.hour)}:${two(at.minute)}';
  }
}

class _ReceiptDialog extends StatefulWidget {
  const _ReceiptDialog({required this.receipt, required this.exportText});

  final SessionReceipt receipt;
  final Future<bool> Function(String defaultName, String text) exportText;

  @override
  State<_ReceiptDialog> createState() => _ReceiptDialogState();
}

class _ReceiptDialogState extends State<_ReceiptDialog> {
  String? _feedback;
  Timer? _feedbackTimer;

  @override
  void dispose() {
    _feedbackTimer?.cancel();
    super.dispose();
  }

  void _flash(String feedback) {
    if (!mounted) return;
    _feedbackTimer?.cancel();
    setState(() => _feedback = feedback);
    _feedbackTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _feedback = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final text = formatReceiptText(widget.receipt, l);
    return AlertDialog(
      title: Text(l.exportReceiptTitle),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: SelectableText(text, style: NLType.mono),
        ),
      ),
      actions: [
        NLButton(
          label: _feedback == 'copied' ? l.btnCopied : l.btnCopyResult,
          icon: Icons.content_copy,
          variant: NLButtonVariant.secondary,
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: text));
            _flash('copied');
          },
        ),
        NLButton(
          label: _feedback == 'exported' ? l.btnExported : l.btnExportReceipt,
          icon: Icons.save_outlined,
          variant: NLButtonVariant.secondary,
          onPressed: () async {
            final saved = await widget.exportText(
              receiptExportFileName(widget.receipt.serialNumber),
              text,
            );
            if (saved) _flash('exported');
          },
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(MaterialLocalizations.of(context).closeButtonLabel),
        ),
      ],
    );
  }
}
