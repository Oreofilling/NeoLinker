/// Desktop readiness probe for BLE, WLAN adapters (AP), and IPv4 interfaces (CT-Disc),
/// aggregated into
/// [EnvironmentCheckReport].
///
/// Windows uses locale-independent PowerShell Get-NetAdapter JSON rather than localized
/// netsh output. macOS uses CoreWLAN power state. CT-Disc enumerates dart:io interfaces
/// on both platforms. Probe failures affect only their channel and retain a diagnostic
/// reason.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ble_universal/ble_universal.dart';
import 'package:ct_disc_adapter/ct_disc_adapter.dart';

import 'mac_wlan.dart';

/// Wireless PhysicalMediaType values returned by Get-NetAdapter.
const String kWlanMediaType = 'Native 802.11';

/// AP channel limited because every WLAN adapter is disabled — the one
/// degraded state the scan page can offer to fix by opening the system
/// Wi-Fi settings page.
const String kWlanDisabledReason = 'wlan_disabled';

/// AP channel limited because macOS Location Services authorization is
/// missing: CoreWLAN hides every SSID without it, and only the first-scan
/// prompt or System Settings can change that.
const String kLocationDeniedReason = 'location_denied';

/// AP channel limited because the Location Services prompt is still
/// unanswered.
const String kLocationPendingReason = 'location_pending';

/// Adapter query; the parser accepts both single-object and array JSON output.
const String kAdapterQuery =
    'Get-NetAdapter -Physical | Select-Object Name,Status,PhysicalMediaType'
    ' | ConvertTo-Json -Compress';

/// Snapshot of one physical network adapter.
final class NetAdapterInfo {
  const NetAdapterInfo({
    required this.name,
    required this.status,
    required this.mediaType,
  });

  final String name;

  /// Get-NetAdapter Status, such as Up, Disconnected, or Disabled.
  final String status;

  /// PhysicalMediaType: 'Native 802.11' for WLAN, '802.3' for Ethernet.
  final String mediaType;
}

/// Parses kAdapterQuery JSON; returns an empty list for empty output (no
/// physical adapters) and null for malformed JSON.
List<NetAdapterInfo>? parseNetAdapters(String jsonText) {
  if (jsonText.trim().isEmpty) return const <NetAdapterInfo>[];
  Object? decoded;
  try {
    decoded = jsonDecode(jsonText);
  } on FormatException {
    return null;
  }
  final entries = decoded is List ? decoded : [decoded];
  if (entries.any((entry) => entry is! Map)) return null;
  return [
    for (final entry in entries.cast<Map>())
      NetAdapterInfo(
        name: _asText(entry['Name']),
        status: _asText(entry['Status']),
        mediaType: _asText(entry['PhysicalMediaType']),
      ),
  ];
}

String _asText(Object? value) =>
    value == null ? '' : (value is String ? value : value.toString());

/// Maps WLAN adapters to AP readiness. An enabled adapter can scan while disconnected.
/// All disabled means limited and repairable; missing adapters or probe failure means
/// unavailable rather than an empty scan.
ChannelReadiness apChannelReadiness(List<NetAdapterInfo>? adapters) {
  if (adapters == null) {
    return const ChannelReadiness(
      channel: DiscoveryChannel.accessPoint,
      capability: ChannelCapability.unavailable,
      reason: 'adapter_probe_failed',
    );
  }
  final wlan = adapters
      .where((adapter) => adapter.mediaType == kWlanMediaType)
      .toList();
  if (wlan.isEmpty) {
    return const ChannelReadiness(
      channel: DiscoveryChannel.accessPoint,
      capability: ChannelCapability.unavailable,
      reason: 'no_wlan_adapter',
    );
  }
  final enabled = wlan.where((adapter) => adapter.status != 'Disabled');
  if (enabled.isEmpty) {
    return const ChannelReadiness(
      channel: DiscoveryChannel.accessPoint,
      capability: ChannelCapability.limited,
      reason: kWlanDisabledReason,
    );
  }
  return const ChannelReadiness(
    channel: DiscoveryChannel.accessPoint,
    capability: ChannelCapability.available,
    reason: 'ready',
  );
}

/// Converts CoreWLAN state for [apChannelReadiness]: no adapter gives an empty list,
/// powered off gives a Disabled adapter, and powered on gives readiness. Unknown state
/// stays null and reports probe failure instead of guessing.
List<NetAdapterInfo>? apAdaptersFromMacState(MacWlanAdapterState? state) {
  if (state == null) return null;
  if (!state.present) return const [];
  return [
    NetAdapterInfo(
      name: 'Wi-Fi',
      status: state.powerOn ? 'Up' : 'Disabled',
      mediaType: kWlanMediaType,
    ),
  ];
}

/// Location verdict reader for the production assembly: macOS reads the
/// CoreLocation gate through the mac_wlan channel, other hosts have none.
Future<MacLocationStatus?> locationStatusForHost() async =>
    Platform.isMacOS ? macWlanLocationStatus() : null;

/// Applies the macOS location gate to an adapter-only AP verdict
/// ([apChannelReadiness]). An adapter problem outranks the gate: nothing
/// is gained by blaming location while the radio is missing or off. A
/// closed gate turns a ready channel `limited` (user-fixable; BLE and
/// CT-Disc keep working); authorized, not-yet-requested and unknown (other
/// hosts, probe failure) keep the base verdict.
ChannelReadiness apReadinessWithLocation(
  ChannelReadiness base,
  MacLocationStatus? location,
) {
  if (base.capability != ChannelCapability.available) return base;
  return switch (location) {
    MacLocationStatus.denied => const ChannelReadiness(
        channel: DiscoveryChannel.accessPoint,
        capability: ChannelCapability.limited,
        reason: kLocationDeniedReason,
      ),
    MacLocationStatus.pending => const ChannelReadiness(
        channel: DiscoveryChannel.accessPoint,
        capability: ChannelCapability.limited,
        reason: kLocationPendingReason,
      ),
    MacLocationStatus.authorized ||
    MacLocationStatus.notRequested ||
    null =>
      base,
  };
}

/// Maps IPv4 interfaces to CT-Disc readiness. Physical adapters are available; only
/// VPN/virtual adapters means limited and requires opt-in. No endpoints or enumeration
/// failure means unavailable.
ChannelReadiness ctDiscChannelReadiness(List<NicEndpoint>? endpoints) {
  if (endpoints == null) {
    return const ChannelReadiness(
      channel: DiscoveryChannel.ctDisc,
      capability: ChannelCapability.unavailable,
      reason: 'nic_probe_failed',
    );
  }
  if (endpoints.isEmpty) {
    return const ChannelReadiness(
      channel: DiscoveryChannel.ctDisc,
      capability: ChannelCapability.unavailable,
      reason: 'no_nic',
    );
  }
  final physical = endpoints.where(
    (endpoint) => endpoint.nicClass == NicClass.physical,
  );
  if (physical.isEmpty) {
    return const ChannelReadiness(
      channel: DiscoveryChannel.ctDisc,
      capability: ChannelCapability.limited,
      reason: 'only_virtual_nics',
    );
  }
  return const ChannelReadiness(
    channel: DiscoveryChannel.ctDisc,
    capability: ChannelCapability.available,
    reason: 'ready',
  );
}

/// Probes BLE and network adapters concurrently; failures stay isolated.
class DesktopEnvironmentProbe {
  DesktopEnvironmentProbe({
    Future<CtEnvironmentReport> Function()? probeBle,
    Future<String?> Function()? enumerateAdapters,
    Future<MacLocationStatus?> Function()? locationStatus,
    Future<List<NicEndpoint>> Function({bool includeVirtual})? nicEnumerator,
    this.legTimeout = const Duration(seconds: 10),
  }) : _probeBle = probeBle ?? UniversalCtEnvironment.probe,
       // Keep the injected JSON enumeration contract used by fixtures; wrap it as an
       // adapter list. Default enumeration depends on the host.
       _enumerateAdapters = enumerateAdapters == null
           ? _hostAdapterEnumerator(legTimeout)
           : _adaptersFromJson(enumerateAdapters),
       // No host default for the location leg: widget tests inject the
       // other legs, and on a macOS host a real channel call never settles
       // in their fake clock. The production assembly passes
       // [locationStatusForHost].
       _locationStatus = locationStatus ?? _noLocationStatus,
       _nicEnumerator = nicEnumerator ?? enumerateNicEndpoints;

  final Future<CtEnvironmentReport> Function() _probeBle;
  final Future<List<NetAdapterInfo>?> Function() _enumerateAdapters;
  final Future<MacLocationStatus?> Function() _locationStatus;
  final Future<List<NicEndpoint>> Function({bool includeVirtual})
  _nicEnumerator;

  /// Per-leg cap. A hung WinRT radio query (or a stuck PowerShell child)
  /// must resolve as a degraded report instead of wedging the caller —
  /// round-3 A2 found a wedged probe turns the re-check button permanently
  /// silent (the controller guards re-entry with an in-flight flag).
  final Duration legTimeout;

  /// Runs a full probe; BLE exceptions degrade to transient with details.
  Future<EnvironmentCheckReport> probe() async {
    // Use try/catch: a throwing async closure can infer Never, causing
    // Future.catchError runtime checks to reject the handler return value.
    final results = await Future.wait([
      _guardedBleProbe().timeout(legTimeout, onTimeout: _bleTimedOut),
      _guardedAdapters().timeout(legTimeout, onTimeout: () => null),
      _guardedNics().timeout(legTimeout, onTimeout: () => null),
      _guardedLocation().timeout(legTimeout, onTimeout: () => null),
    ]);
    final bleReport = results[0] as CtEnvironmentReport;
    final adapters = results[1] as List<NetAdapterInfo>?;
    final nics = results[2] as List<NicEndpoint>?;
    final location = results[3] as MacLocationStatus?;
    return EnvironmentCheckReport(
      channels: [
        bleChannelReadiness(bleReport),
        apReadinessWithLocation(apChannelReadiness(adapters), location),
        ctDiscChannelReadiness(nics),
      ],
    );
  }

  static CtEnvironmentReport _bleTimedOut() => const CtEnvironmentReport(
    readiness: CtBleReadiness.transient,
    detail: 'probe timed out',
  );

  Future<CtEnvironmentReport> _guardedBleProbe() async {
    try {
      return await _probeBle();
    } catch (error) {
      return CtEnvironmentReport(
        readiness: CtBleReadiness.transient,
        detail: 'probe failed: $error',
      );
    }
  }

  Future<List<NetAdapterInfo>?> _guardedAdapters() async {
    try {
      return await _enumerateAdapters();
    } catch (_) {
      return null;
    }
  }

  Future<List<NicEndpoint>?> _guardedNics() async {
    try {
      return await _nicEnumerator(includeVirtual: true);
    } catch (_) {
      return null;
    }
  }

  /// Wraps the injected JSON enumerator without changing fixture contracts. A method
  /// supplies the block closure because constructor initializers cannot contain it
  /// directly.
  static Future<List<NetAdapterInfo>?> Function() _adaptersFromJson(
    Future<String?> Function() enumerateAdapters,
  ) {
    return () async {
      final jsonText = await enumerateAdapters();
      return jsonText == null ? null : parseNetAdapters(jsonText);
    };
  }

  /// Bare catch on purpose: a macOS test host may throw something that is
  /// neither a PlatformException nor a MissingPluginException.
  Future<MacLocationStatus?> _guardedLocation() async {
    try {
      return await _locationStatus();
    } catch (_) {
      return null;
    }
  }

  static Future<MacLocationStatus?> _noLocationStatus() async => null;

  static Future<List<NetAdapterInfo>?> Function() _hostAdapterEnumerator(
    Duration timeout,
  ) {
    return () => _adaptersForHost(timeout: timeout);
  }

  /// Default adapter source: PowerShell on Windows, CoreWLAN on macOS. Other hosts
  /// return unknown so readiness reports probe failure.
  static Future<List<NetAdapterInfo>?> _adaptersForHost({
    required Duration timeout,
  }) async {
    if (Platform.isWindows) {
      final jsonText = await _queryAdaptersViaPowerShell(timeout: timeout);
      return jsonText == null ? null : parseNetAdapters(jsonText);
    }
    if (Platform.isMacOS) {
      return apAdaptersFromMacState(await macWlanAdapterState());
    }
    return null;
  }

  static Future<String?> _queryAdaptersViaPowerShell({
    required Duration timeout,
  }) async {
    final process = await Process.start('powershell', [
      '-NoProfile',
      '-Command',
      kAdapterQuery,
    ]);
    // Match Process.run's default systemEncoding so localized Windows adapter
    // names (e.g. GBK on Chinese Windows) never throw FormatException.
    final stdoutFuture = process.stdout.transform(systemEncoding.decoder).join();
    // Drain stderr concurrently so a verbose warning cannot fill the pipe and
    // block the child before exit.
    final stderrDrain = process.stderr.drain<void>();
    try {
      final exitCode = await process.exitCode.timeout(timeout);
      final stdoutText = await stdoutFuture.timeout(timeout);
      await stderrDrain.timeout(timeout);
      if (exitCode != 0) return null;
      return stdoutText;
    } on TimeoutException {
      process.kill();
      unawaited(stdoutFuture.catchError((Object _) => ''));
      unawaited(stderrDrain.catchError((Object _) {}));
      return null;
    } catch (_) {
      process.kill();
      unawaited(stdoutFuture.catchError((Object _) => ''));
      unawaited(stderrDrain.catchError((Object _) {}));
      return null;
    }
  }
}
