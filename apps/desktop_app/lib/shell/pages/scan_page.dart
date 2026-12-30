import 'dart:async';
import 'dart:io';

import 'package:ap_discovery_adapter/ap_discovery_adapter.dart';
import 'package:discovery_domain/discovery_domain.dart';
import 'package:flutter/material.dart';
import 'package:neolinker_ui/neolinker_ui.dart';
import 'package:provisioning_session/provisioning_session.dart';

import '../../l10n/app_localizations.dart';
import '../../l10n/channel_labels.dart';
import '../../provisioning/provisioning_controller.dart';
import '../../services/device_web_opener.dart';
import '../../services/environment_probe.dart';
import '../../services/host_probe.dart';
import '../../services/local_network_settings_opener.dart';
import '../../services/location_settings_opener.dart';
import '../../services/wifi_settings_opener.dart';
import '../widgets/ct_network_dialog.dart';
import '../widgets/scan_radar.dart';
import '../widgets/web_console_dialog.dart';

/// Target channel chosen from the multi-channel Web Console dropdown menu.
enum _WebConsoleTarget { lan, softAp }

/// Pre-join dialog outcome for AP-only rows: cancel keeps the list, web
/// joins and shows the device console in the connect page, configure runs
/// the in-app CT-Prov flow (its dialog button is hidden for now; tests
/// drive that branch via selectCandidate(viaWeb: false)).
enum _ApJoinChoice {
  cancel,
  web,
  configure, // ignore: unused_field, hidden with the dialog button
}

/// Device scan page (v6): a one-line channel status strip up top, then the
/// live device table as the first visual focus. Continuous scan semantics —
/// rows appear as devices are found and age out by TTL; the QR guide
/// highlight marks the row the user is looking for. Busy devices stay
/// visible but cannot be selected (§4.2.2).
///
/// v7d: the three channel cards collapsed into a compact strip (details on
/// demand via the toggle); rows fade in, hover-highlight and hold a quiet
/// connect action that only strengthens on hover/focus.
class ScanPage extends StatefulWidget {
  const ScanPage({
    super.key,
    required this.controller,
    this.onOpenGuide,
    this.wifiSettingsOpener,
    this.locationSettingsOpener,
    this.localNetworkSettingsOpener,
    this.isMacOs,
    this.hostProbe,
    this.consoleBrowserOpener,
  });

  final ProvisioningController controller;
  final VoidCallback? onOpenGuide;

  /// Test injection for the "open system Wi-Fi settings" action; null
  /// uses the real [openWifiSettings] service.
  final WifiSettingsOpener? wifiSettingsOpener;

  /// Test injection for the "open system Location Services settings"
  /// action (the macOS remedy of a location-limited AP channel); null
  /// uses the real [openLocationSettings] service.
  final LocationSettingsOpener? locationSettingsOpener;

  /// Test injection for opening macOS Local Network privacy settings; null
  /// uses the real [openLocalNetworkSettings] service.
  final LocalNetworkSettingsOpener? localNetworkSettingsOpener;

  /// Test override for macOS-specific guidance; null uses [Platform.isMacOS].
  final bool? isMacOs;

  /// Test injection for the LAN console reachability probe; null uses
  /// the real [probeHostPort].
  final HostProbe? hostProbe;

  /// Test injection for the unreachable panel's browser button; null
  /// uses the real [openDeviceWebPage].
  final DeviceWebOpener? consoleBrowserOpener;

  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage> {
  /// Channel detail cards expanded (v7d). Collapsed by default — the
  /// device table is the page's business, the environment is a footnote.
  bool _channelsExpanded = false;

  /// Candidate whose row is under the pointer (v7d row emphasis).
  String? _hoveredCandidateId;

  /// Result-table view state (M5): the device / channel column headers
  /// double as dropdown filters (model family, discovery channel); the
  /// table pages once rows overflow one page.
  String? _modelFilter;
  DiscoveryChannel? _channelFilter;
  int _page = 0;
  String? _appliedQrFocus;
  bool _rowActionBusy = false;
  static const int _pageSize = 8;

  ProvisioningController get controller => widget.controller;

  /// Launch failure is non-fatal (the OS owns that page); log and move
  /// on rather than surfacing a dead-end error dialog.
  Future<void> _openWifiSettings() async {
    final opener = widget.wifiSettingsOpener ?? openWifiSettings;
    try {
      await opener();
    } catch (error) {
      debugPrint('open Wi-Fi settings failed: $error');
    }
  }

  /// Same non-fatal launch for the macOS Location Services page — the AP
  /// channel stays limited until the user allows the app there.
  Future<void> _openLocationSettings() async {
    final opener = widget.locationSettingsOpener ?? openLocationSettings;
    try {
      await opener();
    } catch (error) {
      debugPrint('open Location Services settings failed: $error');
    }
  }

  /// Non-fatal launch for the macOS Local Network privacy pane when CT-Disc
  /// multicast membership is blocked by macOS Local Network Privacy.
  Future<void> _openLocalNetworkSettings() async {
    final opener =
        widget.localNetworkSettingsOpener ?? openLocalNetworkSettings;
    try {
      await opener();
    } catch (error) {
      debugPrint('open Local Network settings failed: $error');
    }
  }

  bool get _isMacOs => widget.isMacOs ?? Platform.isMacOS;

  bool get _showCtDiscWarning =>
      controller.ctDiscStartError != null ||
      controller.ctDiscJoinBlocked ||
      (_isMacOs && controller.ctDiscJoinErrors.isNotEmpty);

  String _ctDiscWarningMessage(AppLocalizations l) {
    if (controller.ctDiscStartError != null) {
      return l.scanCtDiscBindFailed;
    }
    final failedNics = controller.ctDiscJoinErrors.keys.join(', ');
    if (controller.ctDiscJoinBlocked) {
      return l.scanCtDiscJoinBlocked(failedNics);
    }
    return l.scanCtDiscPartialJoinFailed(failedNics);
  }

  /// The ghost "open the system page that fixes this" action of the AP
  /// detail card (Wi-Fi adapter settings, or Location Services on macOS).
  Widget _remedyButton(String label, VoidCallback onPressed) => NLButton(
        label: label,
        icon: Icons.open_in_new,
        variant: NLButtonVariant.ghost,
        size: NLButtonSize.xs,
        onPressed: onPressed,
      );

  /// Whether [device] carries enough CT-Disc target identity (`mac` or `sn`)
  /// to address a `ct-set-network` multicast command.
  static bool _canConfigureCtDiscNetwork(DiscoveryCandidate device) =>
      device.channels.contains(DiscoveryChannel.ctDisc) &&
      ((device.macAddress?.isNotEmpty ?? false) ||
          (device.serialNumber?.isNotEmpty ?? false));

  Future<void> _selectBleCandidate(DiscoveryCandidate device) async {
    if (_rowActionBusy) return;
    _rowActionBusy = true;
    try {
      await controller.selectCandidate(
        device,
        channel: DiscoveryChannel.ble,
      );
    } finally {
      _rowActionBusy = false;
    }
  }

  /// Opens the cross-subnet CT-Disc network settings dialog; if the device
  /// announces a new IP and the user clicks "Open Web Console", immediately
  /// opens the LAN console for that updated candidate.
  Future<void> _openNetworkSettings(
    AppLocalizations l,
    DiscoveryCandidate device,
  ) async {
    if (_rowActionBusy) return;
    _rowActionBusy = true;
    DiscoveryCandidate? openConsoleTarget;
    try {
      openConsoleTarget = await CtNetworkDialog.show(
        context,
        controller: controller,
        device: device,
      );
    } finally {
      _rowActionBusy = false;
    }
    if (!mounted || openConsoleTarget == null) return;
    await _openLanConsole(l, openConsoleTarget);
  }

  /// Pre-join consent for AP rows (M5): joining the device hotspot
  /// disconnects the machine's current Wi-Fi, so the dialog names both
  /// networks and promises the automatic restore. Cancel keeps the list.
  /// The confirm side offers both AP interactions: the device web console
  /// in the browser (web mode, works on vendor firmware too) or the
  /// in-app CT-Prov flow.
  Future<void> _confirmApJoin(DiscoveryCandidate device) async {
    if (_rowActionBusy) return;
    _rowActionBusy = true;
    try {
      final ssid =
          device.apSsid ??
          controller.apSsidFor(device) ??
          apSsidFromCandidateId(device.candidateId) ??
          device.candidateId;
      final current = await controller.currentWifiSsid();
      if (!mounted) return;
      final choice = await showDialog<_ApJoinChoice>(
        context: context,
        builder: (dialogContext) => _apJoinDialog(dialogContext, ssid, current),
      );
      if (!mounted || choice == null || choice == _ApJoinChoice.cancel) return;
      await controller.selectCandidate(
        device,
        viaWeb: choice == _ApJoinChoice.web,
        channel: DiscoveryChannel.accessPoint,
      );
    } finally {
      _rowActionBusy = false;
    }
  }

  /// LAN console for CT-Disc rows that carry a beacon address (NE503):
  /// the provisioning transport is not wired yet, but the device's https
  /// entry (nginx 443, self-signed — the embed WebView skips cert checks)
  /// serves its console directly. Same full-screen dialog as the NE301
  /// web hold (shared WebConsoleDialog); the non-embed fallback still
  /// shows the URL for a browser.
  ///
  /// A multicast beacon only proves the device spoke once — the console
  /// needs a unicast TCP/443 route, which multi-NIC/VPN routing can break
  /// while discovery still works. So the click probes first: unreachable
  /// devices get the not-responding panel instead of a raw browser error
  /// page; retry re-probes (the device may just have been waking up).
  Future<void> _openLanConsole(
    AppLocalizations l,
    DiscoveryCandidate device,
  ) async {
    if (_rowActionBusy) return;
    final host = device.host;
    if (host == null || host.isEmpty) return;
    final url = Uri.tryParse('https://$host/');
    if (url == null || !isSafeDeviceWebUrl(url)) return;
    _rowActionBusy = true;
    final bool reachable;
    try {
      final probe = widget.hostProbe ?? probeHostPort;
      reachable = await probe(host, 443);
    } finally {
      // Release once the pre-dialog probe settles: the modal dialog barrier
      // prevents background row clicks, while the unreachable panel's retry
      // button can immediately re-enter _openLanConsole after popping.
      _rowActionBusy = false;
    }
    if (!mounted) return;
    await WebConsoleDialog.show(
      context,
      title: device.modelHint ?? device.macSuffix ?? url.host,
      url: url,
      embed: reachable
          ? controller.buildWebConsoleView(url)
          : _unreachablePanel(l, device, url),
    );
  }

  /// Console-dialog body for a probe-unreachable device: what happened,
  /// the host it could not reach, and the two ways out (retry the probe,
  /// or try the machine's default browser — the URL stays copyable in
  /// the dialog header either way).
  Widget _unreachablePanel(
    AppLocalizations l,
    DiscoveryCandidate device,
    Uri url,
  ) {
    return Builder(
      builder: (context) {
        final c = context.nl;
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.wifi_off_outlined, size: 28, color: c.warning),
              const SizedBox(height: 10),
              Text(
                l.webConsoleProbeTitle,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Text(
                  l.webConsoleProbeBody(device.host!),
                  textAlign: TextAlign.center,
                  style: NLType.aux.copyWith(color: c.mutedForeground),
                ),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  NLButton(
                    label: l.webConsoleRetry,
                    size: NLButtonSize.sm,
                    onPressed: () {
                      // Pop + reopen: the dialog itself is stateless, so a
                      // retry is a fresh probe through the same door.
                      Navigator.of(context).pop();
                      unawaited(_openLanConsole(l, device));
                    },
                  ),
                  if (_canConfigureCtDiscNetwork(device))
                    NLButton(
                      label: l.scanNetworkSettings,
                      icon: Icons.settings_ethernet,
                      variant: NLButtonVariant.secondary,
                      size: NLButtonSize.sm,
                      onPressed: () {
                        Navigator.of(context).pop();
                        unawaited(_openNetworkSettings(l, device));
                      },
                    ),
                  NLButton(
                    label: l.webHoldOpenBrowser,
                    icon: Icons.open_in_new,
                    variant: NLButtonVariant.secondary,
                    size: NLButtonSize.sm,
                    onPressed: () {
                      final opener =
                          widget.consoleBrowserOpener ?? openDeviceWebPage;
                      unawaited(opener(url));
                    },
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _apJoinDialog(
    BuildContext dialogContext,
    String ssid,
    String? current,
  ) {
    final dc = dialogContext.nl;
    final dl = AppLocalizations.of(dialogContext)!;
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: Container(
        width: 400,
        padding: const EdgeInsets.all(20),
        // v7d: only overlays get the light shadow — this one surface
        // floats, everything below stays flat.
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
                Icon(Icons.wifi, size: 18, color: dc.accentCyan),
                const SizedBox(width: 8),
                Text(
                  dl.scanApDialogTitle,
                  style: NLType.cardTitle.copyWith(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              dl.scanApDialogBody(ssid),
              style: NLType.body.copyWith(color: dc.mutedForeground),
            ),
            const SizedBox(height: 6),
            Text(
              current != null
                  ? dl.scanApDialogOffline(current)
                  : dl.scanApDialogNoCurrent,
              style: NLType.body.copyWith(color: dc.mutedForeground),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                NLButton(
                  label: dl.scanApDialogCancel,
                  variant: NLButtonVariant.ghost,
                  size: NLButtonSize.sm,
                  onPressed: () =>
                      Navigator.of(dialogContext).pop(_ApJoinChoice.cancel),
                ),
                const SizedBox(width: 8),
                // The in-app CT-Prov entry ("Configure in app",
                // _ApJoinChoice.configure) is hidden for now — web mode is
                // the shipped AP path. Re-add the button here to restore it;
                // the controller branch (selectCandidate viaWeb: false)
                // stays covered by tests.
                NLButton(
                  label: dl.scanApDialogOpenWeb,
                  size: NLButtonSize.sm,
                  onPressed: () =>
                      Navigator.of(dialogContext).pop(_ApJoinChoice.web),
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
        final scanning = controller.phase == SessionPhase.scanning;
        // v7c: empty result no longer swaps pages — the scan page shows the
        // no-devices hint in place; add-by-QR-code is the main way out
        // (wake the device -> enter its code -> connect) and rescan covers
        // "it just woke up".
        final empty = controller.phase == SessionPhase.scanEmpty;
        final candidates = controller.candidates;
        // v7c: the QR strip is pinned to the viewport bottom and never
        // scrolls with content — the empty panel or a long device table in
        // a short window (the 800x600 test canvas is the worst case) cannot
        // push it off-screen.
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 960),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(l.scanTitle, style: NLType.pageTitle),
                          const SizedBox(width: 12),
                          if (scanning)
                            NLBadge(
                              label: l.badgeChecking,
                              variant: NLBadgeVariant.info,
                              dot: true,
                            )
                          else
                            NLBadge(
                              label: l.scanCandidateCount(candidates.length),
                              variant: NLBadgeVariant.muted,
                            ),
                          const Spacer(),
                          NLButton(
                            label: l.scanRescan,
                            variant: NLButtonVariant.secondary,
                            size: NLButtonSize.sm,
                            onPressed: controller.rescan,
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        l.scanSub,
                        style: NLType.pageTitleSub.copyWith(
                          color: c.mutedForeground,
                        ),
                      ),
                      const SizedBox(height: 14),
                      _channelSection(c, l, candidates),
                      const SizedBox(height: 14),
                      // M5: the QR doorway is no longer a pinned boxed
                      // strip (it competed with the rows); it lives inside
                      // the empty panel and as a quiet footnote under the
                      // table. The radar state carries no entry at all.
                      if (empty)
                        _emptyPanel(c, l)
                      else if (candidates.isEmpty && scanning)
                        _scanningPanel(c, l)
                      else
                        _resultsSection(c, l, candidates),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// Empty-result panel (v7c): the scan window burnt out with nothing
  /// found — the hint lives on this page (no separate empty screen). The
  /// QR strip below and the header rescan cover the actions.
  Widget _emptyPanel(NLColors c, AppLocalizations l) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        border: Border.all(color: c.border),
        borderRadius: BorderRadius.circular(NLRadii.radiusLg),
      ),
      padding: const EdgeInsets.symmetric(vertical: 34, horizontal: 20),
      child: Column(
        children: [
          Icon(Icons.wifi_find_outlined, size: 30, color: c.mutedForeground),
          const SizedBox(height: 12),
          Text(
            l.emptyTitle,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          Text(
            l.emptyHint,
            textAlign: TextAlign.center,
            style: NLType.aux.copyWith(color: c.mutedForeground),
          ),
          const SizedBox(height: 14),
          // The empty state's way out: wake the device and add it by code.
          NLButton(
            label: l.btnQrAddShort,
            variant: NLButtonVariant.secondary,
            size: NLButtonSize.sm,
            onPressed: widget.onOpenGuide,
          ),
        ],
      ),
    );
  }

  /// In-flight panel (v6): radar sweep instead of generic skeleton rows —
  /// the beam re-lights a blip on every lap, echoing "listening for
  /// answers" rather than "loading bytes".
  Widget _scanningPanel(NLColors c, AppLocalizations l) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        border: Border.all(color: c.border),
        borderRadius: BorderRadius.circular(NLRadii.radiusLg),
      ),
      padding: const EdgeInsets.symmetric(vertical: 28),
      child: Column(
        children: [
          const ScanRadar(size: 180),
          const SizedBox(height: 14),
          NLBadge(
            label: l.badgeChecking,
            variant: NLBadgeVariant.info,
            dot: true,
          ),
          const SizedBox(height: 8),
          Text(
            l.scanRadarHint,
            style: NLType.aux.copyWith(color: c.mutedForeground),
          ),
        ],
      ),
    );
  }

  /// Channel environment (v7d): one compact status strip by default —
  /// "BLE available / AP limited / CT-Disc unavailable" at a glance; details unfold
  /// the three detail cards. Readiness dot colors follow the status
  /// palette (green/amber/red), never brand cyan.
  Widget _channelSection(
    NLColors c,
    AppLocalizations l,
    List<DiscoveryCandidate> candidates,
  ) {
    final report = controller.environmentReport;
    final channels = report?.channels ?? const <ChannelReadiness>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          decoration: BoxDecoration(
            border: Border.all(color: c.border),
            borderRadius: BorderRadius.circular(NLRadii.radiusLg),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    for (var i = 0; i < channels.length; i++) ...[
                      if (i > 0)
                        Text(
                          '·',
                          style: NLType.aux.copyWith(color: c.mutedForeground),
                        ),
                      _channelSegment(c, l, channels[i]),
                    ],
                  ],
                ),
              ),
              NLButton(
                label: _channelsExpanded
                    ? l.scanChannelsLess
                    : l.scanChannelsMore,
                icon: _channelsExpanded ? Icons.expand_less : Icons.expand_more,
                variant: NLButtonVariant.ghost,
                size: NLButtonSize.xs,
                onPressed: () =>
                    setState(() => _channelsExpanded = !_channelsExpanded),
              ),
            ],
          ),
        ),
        if (_showCtDiscWarning && !_channelsExpanded) ...[
          const SizedBox(height: 8),
          _ctDiscWarningBanner(c, l),
        ],
        if (_channelsExpanded) ...[
          const SizedBox(height: 10),
          _channelCards(c, l, candidates),
        ],
      ],
    );
  }

  /// Compact warning notice shown beneath the collapsed channel strip whenever
  /// CT-Disc fails to bind or multicast join is blocked, so users do not see
  /// a misleading healthy state while LAN devices are invisible.
  Widget _ctDiscWarningBanner(NLColors c, AppLocalizations l) {
    return Container(
      key: const ValueKey('scan-ctdisc-warning'),
      width: double.infinity,
      decoration: BoxDecoration(
        color: c.warning.withValues(alpha: 0.08),
        border: Border.all(color: c.warning.withValues(alpha: 0.35)),
        borderRadius: BorderRadius.circular(NLRadii.radiusLg),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(
              Icons.warning_amber_rounded,
              size: 16,
              color: c.warning,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _ctDiscWarningMessage(l),
                  style: NLType.aux.copyWith(
                    color: c.foreground,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (_isMacOs) ...[
                  const SizedBox(height: 4),
                  Text(
                    l.scanCtDiscMacLocalNetworkHint,
                    style: NLType.aux.copyWith(color: c.mutedForeground),
                  ),
                  const SizedBox(height: 6),
                  _remedyButton(
                    l.scanChannelOpenLocalNetworkSettings,
                    _openLocalNetworkSettings,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// One "channel state" segment of the compact strip: status dot + short
  /// channel name + readiness word.
  Widget _channelSegment(
    NLColors c,
    AppLocalizations l,
    ChannelReadiness entry,
  ) {
    final ctDiscDegraded =
        entry.channel == DiscoveryChannel.ctDisc && _showCtDiscWarning;
    final effectiveCapability =
        ctDiscDegraded && entry.capability == ChannelCapability.available
        ? ChannelCapability.limited
        : entry.capability;
    final color = switch (effectiveCapability) {
      ChannelCapability.available => c.success,
      ChannelCapability.limited => c.warning,
      ChannelCapability.unavailable => c.error,
    };
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(
          '${_shortChannel(l, entry.channel)} ${l.capabilityLabel(effectiveCapability)}',
          style: NLType.aux.copyWith(color: c.mutedForeground),
        ),
      ],
    );
  }

  /// One card per discovery channel: readiness + live candidate count +
  /// the remark line from the mockup copy (v7d: shown only expanded).
  Widget _channelCards(
    NLColors c,
    AppLocalizations l,
    List<DiscoveryCandidate> candidates,
  ) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columnWidth = (constraints.maxWidth - 24) / 3;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final entry
                in controller.environmentReport?.channels ??
                    const <ChannelReadiness>[])
              SizedBox(
                width: columnWidth.clamp(220.0, double.infinity),
                child: _channelCard(c, l, entry, candidates),
              ),
          ],
        );
      },
    );
  }

  Widget _channelCard(
    NLColors c,
    AppLocalizations l,
    ChannelReadiness entry,
    List<DiscoveryCandidate> candidates,
  ) {
    final count = candidates
        .where((candidate) => candidate.channels.contains(entry.channel))
        .length;
    final ctDiscDegraded =
        entry.channel == DiscoveryChannel.ctDisc && _showCtDiscWarning;
    final effectiveCapability =
        ctDiscDegraded && entry.capability == ChannelCapability.available
        ? ChannelCapability.limited
        : entry.capability;
    final variant = switch (effectiveCapability) {
      ChannelCapability.available => NLBadgeVariant.success,
      ChannelCapability.limited => NLBadgeVariant.warning,
      ChannelCapability.unavailable => NLBadgeVariant.error,
    };
    final remark = switch (entry.channel) {
      DiscoveryChannel.ble => l.chRemarkBle,
      DiscoveryChannel.accessPoint => l.chRemarkAp,
      DiscoveryChannel.ctDisc => l.chRemarkDisc,
    };
    return NLCard(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  switch (entry.channel) {
                    DiscoveryChannel.ble => Icons.bluetooth,
                    DiscoveryChannel.accessPoint => Icons.wifi,
                    DiscoveryChannel.ctDisc => Icons.hub_outlined,
                  },
                  size: 15,
                  color: c.mutedForeground,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l.channelLabel(entry.channel),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: NLType.cardTitle,
                  ),
                ),
                NLBadge(label: l.chCount(count), variant: NLBadgeVariant.muted),
              ],
            ),
            const SizedBox(height: 8),
            NLBadge(
              label: effectiveCapability == ChannelCapability.available
                  ? l.chActive
                  : l.capabilityLabel(effectiveCapability),
              variant: variant,
              dot: effectiveCapability == ChannelCapability.available,
            ),
            const SizedBox(height: 8),
            Text(remark, style: NLType.aux.copyWith(color: c.mutedForeground)),
            // M5 task 1: a disabled WLAN adapter is user-fixable, so the
            // degraded card offers the system Wi-Fi page directly. A closed
            // macOS location gate (CoreWLAN hides SSIDs without it) gets the
            // same remedy slot for the Location Services page.
            if (entry.channel == DiscoveryChannel.accessPoint &&
                entry.reason == kWlanDisabledReason) ...[
              const SizedBox(height: 8),
              _remedyButton(l.scanChannelOpenWifiSettings, _openWifiSettings),
            ],
            if (entry.channel == DiscoveryChannel.accessPoint &&
                const {
                  kLocationDeniedReason,
                  kLocationPendingReason,
                }.contains(entry.reason)) ...[
              const SizedBox(height: 8),
              _remedyButton(
                  l.scanChannelOpenLocationSettings, _openLocationSettings),
            ],
            if (ctDiscDegraded) ...[
              const SizedBox(height: 8),
              Text(
                _ctDiscWarningMessage(l),
                key: const ValueKey('scan-ctdisc-card-warning'),
                style: NLType.aux.copyWith(
                  color: c.warning,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (_isMacOs) ...[
                const SizedBox(height: 4),
                Text(
                  l.scanCtDiscMacLocalNetworkHint,
                  style: NLType.aux.copyWith(color: c.mutedForeground),
                ),
                const SizedBox(height: 6),
                _remedyButton(
                  l.scanChannelOpenLocalNetworkSettings,
                  _openLocalNetworkSettings,
                ),
              ],
            ],
            // §13.1 NIC picker moved to the settings page (2026-11-17):
            // the card keeps only the read-only mirror below.
            // §13.1: with several NICs / VPN / virtual adapters around, the
            // user can see which interfaces (and subnets) the listener
            // joined. Hidden while empty (before the scan starts). Virtual
            // entries show up once the picker opts them in.
            if (entry.channel == DiscoveryChannel.ctDisc &&
                controller.ctDiscNicLabels.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final label in controller.ctDiscNicLabels)
                    Text(
                      label,
                      style: NLType.mono.copyWith(color: c.mutedForeground),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Rows passing the header dropdown filters (model family + channel).
  List<DiscoveryCandidate> _filteredRows(
    List<DiscoveryCandidate> candidates, {
    String? modelFilter,
    DiscoveryChannel? channelFilter,
  }) {
    return [
      for (final device in candidates)
        if (modelFilter == null || device.modelHint == modelFilter)
          if (channelFilter == null || device.channels.contains(channelFilter))
            device,
    ];
  }

  /// Model families the live list can offer (unknowns last) — the device
  /// column dropdown never shows a family nothing answers on.
  List<String> _modelOptions(List<DiscoveryCandidate> candidates) {
    final hints = candidates.map((device) => device.modelHint ?? '').toSet();
    final known = hints.where((model) => model.isNotEmpty).toList()..sort();
    return hints.contains('') ? [...known, ''] : known;
  }

  /// Discovery channels present in the live list, in enum order.
  List<DiscoveryChannel> _channelOptions(List<DiscoveryCandidate> candidates) {
    return [
      for (final channel in DiscoveryChannel.values)
        if (candidates.any((d) => d.channels.contains(channel))) channel,
    ];
  }

  /// Results area (M5): match badge while a dropdown filter is active, one
  /// page of rows, then a single bottom line — pager on the left, the quiet
  /// QR doorway on the right. The QR focus wins the page choice — a
  /// highlighted row on another page jumps into view instead of hiding
  /// behind the pager.
  Widget _resultsSection(
    NLColors c,
    AppLocalizations l,
    List<DiscoveryCandidate> candidates,
  ) {
    // A filter can outlive its rows after a rescan — treat a selection
    // nothing currently answers on as "no filter" rather than an empty
    // table the user cannot explain.
    final modelFilter = _modelOptions(candidates).contains(_modelFilter)
        ? _modelFilter
        : null;
    final channelFilter = _channelOptions(candidates).contains(_channelFilter)
        ? _channelFilter
        : null;
    final filtering = modelFilter != null || channelFilter != null;
    final filtered = _filteredRows(
      candidates,
      modelFilter: modelFilter,
      channelFilter: channelFilter,
    );
    final totalPages = filtered.isEmpty
        ? 1
        : (filtered.length / _pageSize).ceil();
    final qrFocus = controller.qrFocusSuffix;
    if (qrFocus == null) {
      _appliedQrFocus = null;
    } else if (qrFocus != _appliedQrFocus) {
      final focusedIndex = filtered.indexWhere(
        (device) => device.macSuffix == qrFocus,
      );
      if (focusedIndex >= 0) {
        // Jump to the focused row's page once when focus lands so subsequent
        // Next/Prev clicks remain free to browse other pages.
        _appliedQrFocus = qrFocus;
        _page = focusedIndex ~/ _pageSize;
      }
    }
    final page = _page.clamp(0, totalPages - 1);
    final visible = filtered.skip(page * _pageSize).take(_pageSize).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (filtering) ...[
          NLBadge(
            label: l.scanFilterCount(filtered.length, candidates.length),
            variant: NLBadgeVariant.muted,
          ),
          const SizedBox(height: 8),
        ],
        _deviceTable(
          c,
          l,
          visible,
          allCandidates: candidates,
          modelFilter: modelFilter,
          channelFilter: channelFilter,
          allMatched: filtered.isNotEmpty,
        ),
        _tableFooter(c, l, page: page, totalPages: totalPages),
      ],
    );
  }

  /// One quiet bottom line under the table: the pager on the left, the QR
  /// doorway on the right — sharing a row keeps the area on one baseline
  /// instead of two ragged rows. The pager always renders (its buttons
  /// disable at the bounds) so the page state stays visible even when all
  /// rows fit on a single page.
  Widget _tableFooter(
    NLColors c,
    AppLocalizations l, {
    required int page,
    required int totalPages,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        children: [
          _tablePager(c, l, page: page, totalPages: totalPages),
          const Spacer(),
          Text(l.noHit, style: NLType.aux.copyWith(color: c.mutedForeground)),
          const SizedBox(width: 6),
          _footnoteLink(c, l),
        ],
      ),
    );
  }

  /// The footnote's QR doorway: same type size as the question beside it,
  /// bold + accent + underline — reads as a link without dragging button
  /// chrome onto this quiet line.
  Widget _footnoteLink(NLColors c, AppLocalizations l) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.onOpenGuide,
        child: Text(
          l.btnQrAddShort,
          style: NLType.aux.copyWith(
            fontWeight: FontWeight.w700,
            color: c.accentCyan,
            decoration: TextDecoration.underline,
            decorationColor: c.accentCyan,
          ),
        ),
      ),
    );
  }

  /// Pager on the footer line — ghost buttons + "page x of y".
  Widget _tablePager(
    NLColors c,
    AppLocalizations l, {
    required int page,
    required int totalPages,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        NLButton(
          label: l.scanPrevPage,
          icon: Icons.chevron_left,
          variant: NLButtonVariant.ghost,
          size: NLButtonSize.xs,
          onPressed: page > 0 ? () => setState(() => _page = page - 1) : null,
        ),
        const SizedBox(width: 10),
        Text(
          l.scanPageInfo(page + 1, totalPages),
          style: NLType.aux.copyWith(color: c.mutedForeground),
        ),
        const SizedBox(width: 10),
        NLButton(
          label: l.scanNextPage,
          icon: Icons.chevron_right,
          variant: NLButtonVariant.ghost,
          size: NLButtonSize.xs,
          onPressed: page < totalPages - 1
              ? () => setState(() => _page = page + 1)
              : null,
        ),
      ],
    );
  }

  /// Sentinel menu value for the "match everything" choice. PopupMenuButton
  /// routes a null pop value to onCanceled (same as tapping outside the
  /// menu), so the all-option needs a real value that onSelected maps back
  /// to "no filter".
  static const String kFilterAll = '\u0000all';

  /// Column-header dropdown (M5): the closed state keeps the column name;
  /// picking a value filters the table and recolors the header to signal
  /// the active filter. The open menu is themed to the page tokens — flat
  /// border-only card, compact rows, a tiny accent dot as the selected
  /// mark — instead of the default Material checkmark surface.
  Widget _headerDropdown({
    required NLColors c,
    required String keyName,
    required String closedLabel,
    required String allLabel,
    required Map<String, String> options,
    required String? selected,
    required ValueChanged<String> onSelected,
  }) {
    final active = selected != null && options.containsKey(selected);
    return Theme(
      data: Theme.of(context).copyWith(
        popupMenuTheme: PopupMenuThemeData(
          color: c.card,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(NLRadii.radiusMd),
            side: BorderSide(color: c.border),
          ),
        ),
      ),
      child: PopupMenuButton<String>(
        key: ValueKey(keyName),
        padding: EdgeInsets.zero,
        initialValue: active ? selected : kFilterAll,
        onSelected: onSelected,
        tooltip: closedLabel,
        position: PopupMenuPosition.under,
        constraints: const BoxConstraints(minWidth: 132),
        itemBuilder: (context) => [
          _filterMenuRow(c, kFilterAll, allLabel, checked: !active),
          for (final entry in options.entries)
            _filterMenuRow(
              c,
              entry.key,
              entry.value,
              checked: active && entry.key == selected,
            ),
        ],
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              active ? options[selected]! : closedLabel,
              style: NLType.aux.copyWith(
                fontWeight: FontWeight.w600,
                color: active ? c.accentCyan : c.mutedForeground,
              ),
            ),
            const SizedBox(width: 2),
            Icon(
              Icons.expand_more,
              size: 14,
              color: active ? c.accentCyan : c.mutedForeground,
            ),
          ],
        ),
      ),
    );
  }

  PopupMenuItem<String> _filterMenuRow(
    NLColors c,
    String value,
    String label, {
    required bool checked,
  }) {
    return PopupMenuItem<String>(
      key: ValueKey('filter-option-$value'),
      value: value,
      height: 34,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Selected mark: a 5px accent dot — quieter than a Material
          // checkmark and in the same accent language as the rest of the
          // page.
          Container(
            width: 5,
            height: 5,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: checked ? c.accentCyan : Colors.transparent,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            label,
            style: NLType.aux.copyWith(
              fontWeight: checked ? FontWeight.w700 : FontWeight.w500,
              color: checked ? c.accentCyan : c.foreground,
            ),
          ),
        ],
      ),
    );
  }

  Widget _deviceTable(
    NLColors c,
    AppLocalizations l,
    List<DiscoveryCandidate> rows, {
    required List<DiscoveryCandidate> allCandidates,
    String? modelFilter,
    DiscoveryChannel? channelFilter,
    bool allMatched = true,
  }) {
    final modelOptions = _modelOptions(allCandidates);
    final channelOptions = _channelOptions(allCandidates);
    return NLCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          // Header row. The device / channel headers are the dropdown
          // filters (M5) — the columns they filter are the ones they name.
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Expanded(
                  flex: 3,
                  child: _headerDropdown(
                    c: c,
                    keyName: 'scan-model-filter',
                    closedLabel: l.tbDevice,
                    allLabel: l.scanFilterAllModels,
                    options: {
                      for (final model in modelOptions)
                        model: model.isEmpty ? l.scanUnknownModel : model,
                    },
                    selected: modelFilter,
                    onSelected: (value) => setState(() {
                      _modelFilter = value == kFilterAll ? null : value;
                      _page = 0; // a fresh filter starts on the first page
                    }),
                  ),
                ),
                SizedBox(
                  width: 88,
                  child: _headerDropdown(
                    c: c,
                    keyName: 'scan-channel-filter',
                    closedLabel: l.tbChannel,
                    allLabel: l.scanFilterAllChannels,
                    options: {
                      for (final channel in channelOptions)
                        channel.name: _shortChannel(l, channel),
                    },
                    selected: channelFilter?.name,
                    onSelected: (value) => setState(() {
                      _channelFilter = value == kFilterAll
                          ? null
                          : DiscoveryChannel.values.byName(value);
                      _page = 0;
                    }),
                  ),
                ),
                SizedBox(width: 120, child: _headText(c, l.tbSignalCol)),
                SizedBox(width: 96, child: _headText(c, l.tbStatus)),
                Expanded(flex: 2, child: _headText(c, l.tbLastSeen)),
                SizedBox(width: 204, child: _headText(c, l.tbAction)),
              ],
            ),
          ),
          Divider(height: 1, thickness: 1, color: c.border),
          if (!allMatched && rows.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
              child: Text(
                l.scanNoMatch,
                style: NLType.aux.copyWith(color: c.mutedForeground),
              ),
            )
          else
            for (final candidate in rows)
              _deviceRow(
                c,
                l,
                candidate,
                hovered: _hoveredCandidateId == candidate.candidateId,
              ),
        ],
      ),
    );
  }

  Widget _headText(NLColors c, String text) => Text(
    text,
    style: NLType.aux.copyWith(
      fontWeight: FontWeight.w600,
      color: c.mutedForeground,
    ),
  );

  /// One device row (v7d): fade+slide in on arrival, hover surface, QR
  /// focus painted as a cyan left bar over a light cyan fill (was: ring
  /// border), and the connect action staying quiet until the row is
  /// hovered — a full column of primary buttons is noise, one strengthened
  /// button under the pointer is a target.
  Widget _deviceRow(
    NLColors c,
    AppLocalizations l,
    DiscoveryCandidate device, {
    required bool hovered,
  }) {
    final selectable = device.provisionable && !device.busy;
    // M5: BLE remains the primary in-app provisioning path when present; AP
    // goes through the hotspot join consent dialog; CT-Disc with a LAN host
    // opens the HTTPS console directly. Merged multi-channel rows expose an
    // explicit secondary Web Console entry (and CT-Disc rows expose Network
    // Settings) so users are never locked into a single channel.
    final hasBle = device.channels.contains(DiscoveryChannel.ble);
    final hasAp = device.channels.contains(DiscoveryChannel.accessPoint);
    final hasLanHost = device.host != null && device.host!.isNotEmpty;
    final canConfigureNetwork = _canConfigureCtDiscNetwork(device);
    final bleConnectable = hasBle;
    final apConnectable = !hasBle && hasAp;
    final lanConsoleCapable = !hasBle && !hasAp && hasLanHost;
    final age = DateTime.now().difference(device.lastSeen);
    final stale = age > controller.ttl;
    final focused =
        device.macSuffix != null &&
        device.macSuffix == controller.qrFocusSuffix;
    final signal = device.signal;
    return TweenAnimationBuilder<double>(
      key: ValueKey('row-${device.candidateId}'),
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 200),
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 4 * (1 - t)),
          child: child,
        ),
      ),
      child: MouseRegion(
        onEnter: (_) =>
            setState(() => _hoveredCandidateId = device.candidateId),
        onExit: (_) => setState(() => _hoveredCandidateId = null),
        child: Column(
          children: [
            AnimatedContainer(
              duration: NLDurations.fast,
              decoration: BoxDecoration(
                color: focused
                    ? c.accentCyanBg
                    : hovered
                    ? c.hoverBg
                    : Colors.transparent,
                // A transparent 3px left border on every row keeps the
                // column aligned when the focused row shows its cyan bar.
                border: Border(
                  left: BorderSide(
                    color: focused ? c.accentCyan : Colors.transparent,
                    width: 3,
                  ),
                ),
              ),
              child: Opacity(
                opacity: stale ? 0.62 : 1,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    device.modelHint ?? l.scanUnknownModel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                if (focused) ...[
                                  const SizedBox(width: 6),
                                  NLBadge(
                                    label: l.qrLocated,
                                    variant: NLBadgeVariant.info,
                                  ),
                                ],
                              ],
                            ),
                            if (device.macSuffix != null ||
                                device.host != null) ...[
                              const SizedBox(height: 2),
                              Text(
                                [
                                  if (device.macSuffix != null)
                                    device.macSuffix!,
                                  if (device.host != null) device.host!,
                                ].join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: NLType.mono.copyWith(
                                  color: c.mutedForeground,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      SizedBox(
                        width: 88,
                        child: Wrap(
                          spacing: 4,
                          runSpacing: 4,
                          children: [
                            for (final channel in device.channels)
                              Text(
                                _shortChannel(l, channel),
                                style: NLType.mono.copyWith(
                                  color: c.mutedForeground,
                                ),
                              ),
                          ],
                        ),
                      ),
                      SizedBox(
                        width: 120,
                        child: signal == null
                            ? Text(
                                '—',
                                style: NLType.aux.copyWith(
                                  color: c.mutedForeground,
                                ),
                              )
                            : Row(
                                children: [
                                  SignalBars(signal: signal),
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: Text(
                                      l.scanSignal(signal),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: NLType.mono.copyWith(
                                        color: c.mutedForeground,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                      ),
                      SizedBox(
                        width: 96,
                        child: stale
                            ? NLBadge(
                                label: l.scanStale,
                                variant: NLBadgeVariant.warning,
                              )
                            : device.busy
                            ? NLBadge(
                                label: l.scanBusy,
                                variant: NLBadgeVariant.error,
                              )
                            : !device.provisionable
                            ? NLBadge(
                                label: l.scanNotProvisionable,
                                variant: NLBadgeVariant.warning,
                              )
                            // v6: a healthy connectable row gets a positive
                            // mark too — but quiet: bare dot + muted text,
                            // no chip background (exception states keep the
                            // loud badges).
                            : Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 6,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      color: c.success,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    l.scanIdle,
                                    style: NLType.aux.copyWith(
                                      fontWeight: FontWeight.w600,
                                      color: c.mutedForeground,
                                    ),
                                  ),
                                ],
                              ),
                      ),
                      Expanded(
                        flex: 2,
                        child: age.inSeconds >= 3
                            ? Text(
                                l.scanLastSeen(age.inSeconds),
                                style: NLType.mono.copyWith(
                                  color: c.mutedForeground,
                                ),
                              )
                            // v6: sub-3s rows say "just now" instead of
                            // sitting blank while the age counter warms up.
                            : Text(
                                l.scanJustNow,
                                style: NLType.mono.copyWith(
                                  color: c.mutedForeground,
                                ),
                              ),
                      ),
                      SizedBox(
                        width: 204,
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: _rowActions(
                            c,
                            l,
                            device,
                            hovered: hovered,
                            selectable: selectable,
                            bleConnectable: bleConnectable,
                            apConnectable: apConnectable,
                            lanConsoleCapable: lanConsoleCapable,
                            hasAp: hasAp,
                            hasLanHost: hasLanHost,
                            canConfigureNetwork: canConfigureNetwork,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Divider(height: 1, thickness: 1, color: c.border),
          ],
        ),
      ),
    );
  }

  /// Builds primary and secondary row actions for [device].
  Widget _rowActions(
    NLColors c,
    AppLocalizations l,
    DiscoveryCandidate device, {
    required bool hovered,
    required bool selectable,
    required bool bleConnectable,
    required bool apConnectable,
    required bool lanConsoleCapable,
    required bool hasAp,
    required bool hasLanHost,
    required bool canConfigureNetwork,
  }) {
    final actions = <Widget>[];

    // Secondary Web Console entry when primary connect uses BLE (with LAN
    // and/or SoftAP also present) or SoftAP (with LAN also present).
    if (bleConnectable && hasLanHost && hasAp) {
      actions.add(
        _webConsoleMenuButton(
          c,
          l,
          device,
          enabled: selectable,
        ),
      );
    } else if (bleConnectable && hasLanHost) {
      actions.add(
        NLButton(
          key: ValueKey('row-web-console-${device.candidateId}'),
          label: l.scanWebConsole,
          variant: NLButtonVariant.ghost,
          size: NLButtonSize.xs,
          onPressed: selectable ? () => _openLanConsole(l, device) : null,
        ),
      );
    } else if (bleConnectable && hasAp) {
      actions.add(
        NLButton(
          key: ValueKey('row-web-console-${device.candidateId}'),
          label: l.scanWebConsole,
          variant: NLButtonVariant.ghost,
          size: NLButtonSize.xs,
          onPressed: selectable ? () => _confirmApJoin(device) : null,
        ),
      );
    } else if (apConnectable && hasLanHost) {
      actions.add(
        NLButton(
          key: ValueKey('row-web-console-${device.candidateId}'),
          label: l.scanWebConsole,
          variant: NLButtonVariant.ghost,
          size: NLButtonSize.xs,
          onPressed: selectable ? () => _openLanConsole(l, device) : null,
        ),
      );
    }

    // CT-Disc cross-subnet network configuration entry.
    if (canConfigureNetwork) {
      actions.add(
        NLButton(
          key: ValueKey('row-network-${device.candidateId}'),
          label: l.scanNetworkSettings,
          variant: NLButtonVariant.ghost,
          size: NLButtonSize.xs,
          onPressed: () => _openNetworkSettings(l, device),
        ),
      );
    }

    // Primary connect action.
    if (bleConnectable || apConnectable) {
      actions.add(
        NLButton(
          label: l.scanSelect,
          size: NLButtonSize.sm,
          variant: hovered
              ? NLButtonVariant.primary
              : NLButtonVariant.secondary,
          onPressed: selectable
              ? () => bleConnectable
                    ? _selectBleCandidate(device)
                    : _confirmApJoin(device)
              : null,
        ),
      );
    } else if (lanConsoleCapable) {
      actions.add(
        NLButton(
          label: l.scanSelect,
          size: NLButtonSize.sm,
          variant: hovered
              ? NLButtonVariant.primary
              : NLButtonVariant.secondary,
          onPressed: selectable ? () => _openLanConsole(l, device) : null,
        ),
      );
    }

    if (actions.isEmpty) {
      return Text(
        l.scanChannelPending,
        style: NLType.aux.copyWith(color: c.mutedForeground),
      );
    }

    return Wrap(
      spacing: 6,
      runSpacing: 6,
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: actions,
    );
  }

  /// Compact menu button for rows that have BLE plus both LAN and SoftAP Web
  /// Console channels, allowing the user to pick HTTPS LAN or HTTP SoftAP.
  Widget _webConsoleMenuButton(
    NLColors c,
    AppLocalizations l,
    DiscoveryCandidate device, {
    required bool enabled,
  }) {
    final fg = enabled
        ? c.mutedForeground
        : c.mutedForeground.withValues(alpha: 0.45);
    return Theme(
      data: Theme.of(context).copyWith(
        popupMenuTheme: PopupMenuThemeData(
          color: c.card,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(NLRadii.radiusMd),
            side: BorderSide(color: c.border),
          ),
        ),
      ),
      child: PopupMenuButton<_WebConsoleTarget>(
        key: ValueKey('row-web-console-${device.candidateId}'),
        enabled: enabled,
        padding: EdgeInsets.zero,
        tooltip: l.scanWebConsole,
        position: PopupMenuPosition.under,
        onSelected: (target) {
          switch (target) {
            case _WebConsoleTarget.lan:
              unawaited(_openLanConsole(l, device));
            case _WebConsoleTarget.softAp:
              unawaited(_confirmApJoin(device));
          }
        },
        itemBuilder: (_) => [
          PopupMenuItem<_WebConsoleTarget>(
            key: const ValueKey('web-console-option-lan'),
            value: _WebConsoleTarget.lan,
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(
              l.scanWebConsoleLan,
              style: NLType.aux.copyWith(color: c.foreground),
            ),
          ),
          PopupMenuItem<_WebConsoleTarget>(
            key: const ValueKey('web-console-option-ap'),
            value: _WebConsoleTarget.softAp,
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(
              l.scanWebConsoleAp,
              style: NLType.aux.copyWith(color: c.foreground),
            ),
          ),
        ],
        child: Container(
          height: 28,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                l.scanWebConsole,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
              const SizedBox(width: 2),
              Icon(Icons.expand_more, size: 14, color: fg),
            ],
          ),
        ),
      ),
    );
  }

  static String _shortChannel(AppLocalizations l, DiscoveryChannel channel) =>
      switch (channel) {
        DiscoveryChannel.ble => l.chanShortBle,
        DiscoveryChannel.accessPoint => l.chanShortAp,
        DiscoveryChannel.ctDisc => l.chanShortDisc,
      };
}

/// Four-bar RSSI indicator: filled bar count follows the dBm band, the exact
/// value is printed beside it so color/height never carries the reading
/// alone (dataviz: text wears text tokens, marks stay thin with gaps).
class SignalBars extends StatelessWidget {
  const SignalBars({super.key, required this.signal});

  final int signal;

  int get _filledBars => switch (signal) {
    >= -55 => 4,
    >= -67 => 3,
    >= -80 => 2,
    _ => 1,
  };

  @override
  Widget build(BuildContext context) {
    final c = context.nl;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        for (var index = 0; index < 4; index++)
          Padding(
            padding: EdgeInsets.only(right: index == 3 ? 0 : 2),
            child: Container(
              width: 4,
              height: 5.0 + index * 3,
              decoration: BoxDecoration(
                color: index < _filledBars ? c.success : c.muted,
                borderRadius: const BorderRadius.all(Radius.circular(1)),
              ),
            ),
          ),
      ],
    );
  }
}
