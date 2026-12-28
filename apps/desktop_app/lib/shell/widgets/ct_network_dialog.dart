/// Cross-subnet CT-Disc network settings dialog (`ct-set-network`, CT-Disc v1.2.0 §3.4).
///
/// Lets the user switch a CT-Disc discovered device (such as NE503 on another
/// subnet) between DHCP and static IPv4 settings over L2 UDP multicast, shows
/// inline validation and send feedback, and watches live discovery updates so
/// the newly announced IP surfaces in place.
library;

import 'package:ct_disc_adapter/ct_disc_adapter.dart';
import 'package:discovery_domain/discovery_domain.dart';
import 'package:flutter/material.dart';
import 'package:neolinker_ui/neolinker_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../provisioning/provisioning_controller.dart';

/// Modal dialog for sending `ct-set-network` to a CT-Disc candidate.
///
/// Returns the latest [DiscoveryCandidate] if the user asks to open the LAN
/// Web Console after the device announces its updated IP; otherwise returns null.
class CtNetworkDialog extends StatefulWidget {
  const CtNetworkDialog({
    super.key,
    required this.controller,
    required this.device,
  });

  final ProvisioningController controller;
  final DiscoveryCandidate device;

  static Future<DiscoveryCandidate?> show(
    BuildContext context, {
    required ProvisioningController controller,
    required DiscoveryCandidate device,
  }) =>
      showDialog<DiscoveryCandidate?>(
        context: context,
        builder: (_) => CtNetworkDialog(
          controller: controller,
          device: device,
        ),
      );

  @override
  State<CtNetworkDialog> createState() => _CtNetworkDialogState();
}

class _CtNetworkDialogState extends State<CtNetworkDialog> {
  CtNetworkMode _mode = CtNetworkMode.staticIp;
  late final TextEditingController _ipController;
  late final TextEditingController _maskController;
  late final TextEditingController _gatewayController;
  late final TextEditingController _dns1Controller;
  late final TextEditingController _dns2Controller;

  List<CtSetNetworkProblem> _problems = const <CtSetNetworkProblem>[];
  bool _sending = false;
  bool _sent = false;
  String? _sendError;
  String? _initialHost;

  @override
  void initState() {
    super.initState();
    _initialHost = widget.device.host;
    _ipController = TextEditingController(text: widget.device.host ?? '');
    _maskController = TextEditingController(text: '255.255.255.0');
    _gatewayController = TextEditingController();
    _dns1Controller = TextEditingController();
    _dns2Controller = TextEditingController();
  }

  @override
  void dispose() {
    _ipController.dispose();
    _maskController.dispose();
    _gatewayController.dispose();
    _dns1Controller.dispose();
    _dns2Controller.dispose();
    super.dispose();
  }

  DiscoveryCandidate _liveCandidate() {
    final targetKey =
        (widget.device.macSuffix ?? widget.device.candidateId).toUpperCase();
    for (final candidate in widget.controller.candidates) {
      final key = (candidate.macSuffix ?? candidate.candidateId).toUpperCase();
      if (key == targetKey) return candidate;
    }
    return widget.device;
  }

  CtSetNetworkRequest _buildRequest() => CtSetNetworkRequest(
        serialNumber: widget.device.serialNumber,
        macAddress: widget.device.macAddress,
        mode: _mode,
        ipAddress: _mode == CtNetworkMode.staticIp ? _ipController.text : null,
        subnetMask:
            _mode == CtNetworkMode.staticIp ? _maskController.text : null,
        gateway:
            _mode == CtNetworkMode.staticIp ? _gatewayController.text : null,
        dns1: _mode == CtNetworkMode.staticIp ? _dns1Controller.text : null,
        dns2: _mode == CtNetworkMode.staticIp ? _dns2Controller.text : null,
      );

  Future<void> _submit() async {
    if (_sending) return;
    final request = _buildRequest();
    final problems = request.validate();
    if (problems.isNotEmpty) {
      setState(() {
        _problems = problems;
        _sendError = null;
      });
      return;
    }
    setState(() {
      _problems = const <CtSetNetworkProblem>[];
      _sendError = null;
      _sending = true;
    });
    try {
      await widget.controller.configureCtDiscNetwork(request);
      if (!mounted) return;
      setState(() {
        _sending = false;
        _sent = true;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _sendError = '$error';
      });
    }
  }

  String? _fieldError(AppLocalizations l, CtSetNetworkField field) {
    for (final problem in _problems) {
      if (problem.field != field) continue;
      return switch (field) {
        CtSetNetworkField.ipAddress => l.ctNetErrIpRequired,
        CtSetNetworkField.subnetMask => l.ctNetErrMaskInvalid,
        CtSetNetworkField.gateway ||
        CtSetNetworkField.dns1 ||
        CtSetNetworkField.dns2 =>
          l.ctNetErrOptionalIpInvalid,
        CtSetNetworkField.target ||
        CtSetNetworkField.macAddress ||
        CtSetNetworkField.interfaceName =>
          l.ctNetErrTarget,
        CtSetNetworkField.payload => l.ctNetErrPayloadTooLong,
      };
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.nl;
    final l = AppLocalizations.of(context)!;

    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final live = _liveCandidate();
        final updatedHost = _sent &&
                live.host != null &&
                live.host!.isNotEmpty &&
                live.host != _initialHost
            ? live.host
            : null;
        final generalError = _fieldError(l, CtSetNetworkField.target) ??
            _fieldError(l, CtSetNetworkField.macAddress) ??
            _fieldError(l, CtSetNetworkField.payload);

        return Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          child: Container(
            width: 440,
            constraints: const BoxConstraints(maxHeight: 680),
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(NLRadii.radiusLg),
              boxShadow: NLShadows.overlay,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.settings_ethernet,
                      size: 18,
                      color: c.accentCyan,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        l.ctNetDialogTitle,
                        style: NLType.cardTitle.copyWith(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      color: c.mutedForeground,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 28,
                        minHeight: 28,
                      ),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  l.ctNetDialogSub,
                  style: NLType.aux.copyWith(color: c.mutedForeground),
                ),
                const SizedBox(height: 12),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _deviceSummary(c, l, live),
                        const SizedBox(height: 14),
                        Text(
                          l.ctNetModeLabel,
                          style: NLType.aux.copyWith(
                            fontWeight: FontWeight.w600,
                            color: c.mutedForeground,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Expanded(
                              child: _modeOption(
                                c,
                                key: const ValueKey('ct-net-mode-dhcp'),
                                label: l.ctNetModeDhcp,
                                selected: _mode == CtNetworkMode.dhcp,
                                onTap: _sending
                                    ? null
                                    : () => setState(() {
                                          _mode = CtNetworkMode.dhcp;
                                          _problems =
                                              const <CtSetNetworkProblem>[];
                                          _sendError = null;
                                        }),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _modeOption(
                                c,
                                key: const ValueKey('ct-net-mode-static'),
                                label: l.ctNetModeStatic,
                                selected: _mode == CtNetworkMode.staticIp,
                                onTap: _sending
                                    ? null
                                    : () => setState(() {
                                          _mode = CtNetworkMode.staticIp;
                                          _problems =
                                              const <CtSetNetworkProblem>[];
                                          _sendError = null;
                                        }),
                              ),
                            ),
                          ],
                        ),
                        if (_mode == CtNetworkMode.staticIp) ...[
                          const SizedBox(height: 12),
                          _ipField(
                            c,
                            fieldKey: const ValueKey('ct-net-ip'),
                            label: l.ctNetFieldIp,
                            hint: '192.168.1.100',
                            controller: _ipController,
                            errorText:
                                _fieldError(l, CtSetNetworkField.ipAddress),
                          ),
                          const SizedBox(height: 10),
                          _ipField(
                            c,
                            fieldKey: const ValueKey('ct-net-mask'),
                            label: l.ctNetFieldMask,
                            hint: '255.255.255.0',
                            controller: _maskController,
                            errorText:
                                _fieldError(l, CtSetNetworkField.subnetMask),
                          ),
                          const SizedBox(height: 10),
                          _ipField(
                            c,
                            fieldKey: const ValueKey('ct-net-gateway'),
                            label: l.ctNetFieldGateway,
                            hint: '192.168.1.1',
                            controller: _gatewayController,
                            errorText:
                                _fieldError(l, CtSetNetworkField.gateway),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: _ipField(
                                  c,
                                  fieldKey: const ValueKey('ct-net-dns1'),
                                  label: l.ctNetFieldDns1,
                                  hint: '8.8.8.8',
                                  controller: _dns1Controller,
                                  errorText:
                                      _fieldError(l, CtSetNetworkField.dns1),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: _ipField(
                                  c,
                                  fieldKey: const ValueKey('ct-net-dns2'),
                                  label: l.ctNetFieldDns2,
                                  hint: '8.8.4.4',
                                  controller: _dns2Controller,
                                  errorText:
                                      _fieldError(l, CtSetNetworkField.dns2),
                                ),
                              ),
                            ],
                          ),
                        ],
                        if (generalError != null) ...[
                          const SizedBox(height: 10),
                          Text(
                            generalError,
                            style: NLType.aux.copyWith(color: c.destructive),
                          ),
                        ],
                        if (_sendError != null) ...[
                          const SizedBox(height: 10),
                          Text(
                            l.ctNetSendFailed(_sendError!),
                            style: NLType.aux.copyWith(color: c.destructive),
                          ),
                        ],
                        if (_sent) ...[
                          const SizedBox(height: 12),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: c.accentCyanBg,
                              borderRadius:
                                  BorderRadius.circular(NLRadii.radiusMd),
                              border: Border.all(color: c.accentCyan),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  l.ctNetSentTitle,
                                  style: NLType.body.copyWith(
                                    fontWeight: FontWeight.w700,
                                    color: c.foreground,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  updatedHost != null
                                      ? l.ctNetUpdatedIp(updatedHost)
                                      : l.ctNetSentBody,
                                  style: NLType.aux.copyWith(
                                    color: c.mutedForeground,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    NLButton(
                      label: _sent ? l.ctNetClose : l.scanApDialogCancel,
                      variant: NLButtonVariant.ghost,
                      size: NLButtonSize.sm,
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    const SizedBox(width: 8),
                    if (updatedHost != null)
                      NLButton(
                        label: l.ctNetOpenConsole,
                        size: NLButtonSize.sm,
                        onPressed: () => Navigator.of(context).pop(live),
                      )
                    else
                      NLButton(
                        key: const ValueKey('ct-net-submit'),
                        label: _sending ? l.ctNetSending : l.ctNetSubmit,
                        size: NLButtonSize.sm,
                        onPressed: _sending ? null : _submit,
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _deviceSummary(
    NLColors c,
    AppLocalizations l,
    DiscoveryCandidate device,
  ) {
    final title = device.modelHint ?? device.macSuffix ?? device.candidateId;
    final details = <String>[
      if (device.host != null && device.host!.isNotEmpty)
        '${l.ctNetCurrentIp}: ${device.host}',
      if (device.macAddress != null && device.macAddress!.isNotEmpty)
        'MAC: ${device.macAddress}',
      if (device.serialNumber != null && device.serialNumber!.isNotEmpty)
        'SN: ${device.serialNumber}',
    ];
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: c.background,
        borderRadius: BorderRadius.circular(NLRadii.radiusMd),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: NLType.body.copyWith(fontWeight: FontWeight.w700),
          ),
          if (details.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              details.join(' · '),
              style: NLType.mono.copyWith(color: c.mutedForeground),
            ),
          ],
        ],
      ),
    );
  }

  Widget _modeOption(
    NLColors c, {
    required Key key,
    required String label,
    required bool selected,
    required VoidCallback? onTap,
  }) {
    return GestureDetector(
      key: key,
      onTap: onTap,
      child: MouseRegion(
        cursor: onTap != null
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        child: AnimatedContainer(
          duration: NLDurations.fast,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? c.accentCyanBg : Colors.transparent,
            borderRadius: BorderRadius.circular(NLRadii.radiusMd),
            border: Border.all(
              color: selected ? c.accentCyan : c.border,
            ),
          ),
          child: Center(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: NLType.aux.copyWith(
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? c.accentCyan : c.foreground,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _ipField(
    NLColors c, {
    required Key fieldKey,
    required String label,
    required String hint,
    required TextEditingController controller,
    String? errorText,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: NLType.aux.copyWith(color: c.mutedForeground),
        ),
        const SizedBox(height: 4),
        TextField(
          key: fieldKey,
          controller: controller,
          enabled: !_sending,
          style: const TextStyle(fontSize: 13, fontFamily: 'JetBrains Mono'),
          decoration: InputDecoration(
            isDense: true,
            hintText: hint,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 9,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(NLRadii.radiusMd),
              borderSide: BorderSide(
                color: errorText != null ? c.destructive : c.border,
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(NLRadii.radiusMd),
              borderSide: BorderSide(
                color: errorText != null ? c.destructive : c.accentCyan,
              ),
            ),
            disabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(NLRadii.radiusMd),
              borderSide: BorderSide(color: c.border),
            ),
          ),
          onChanged: (_) {
            if (_problems.isNotEmpty || _sendError != null) {
              setState(() {
                _problems = const <CtSetNetworkProblem>[];
                _sendError = null;
              });
            }
          },
        ),
        if (errorText != null) ...[
          const SizedBox(height: 4),
          Text(
            errorText,
            style: NLType.aux.copyWith(color: c.destructive),
          ),
        ],
      ],
    );
  }
}
