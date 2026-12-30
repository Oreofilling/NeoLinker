import 'dart:async';
import 'dart:io';

import 'package:ble_universal/ble_universal.dart';
import 'package:ct_disc_adapter/ct_disc_adapter.dart';
import 'package:desktop_app/services/environment_probe.dart';
import 'package:desktop_app/services/mac_wlan.dart'
    show MacLocationStatus;
import 'package:flutter_test/flutter_test.dart';

// Inject a physical adapter so CT-Disc readiness is deterministic.
Future<List<NicEndpoint>> nicList({bool includeVirtual = false}) async => [
      NicEndpoint(
        interfaceName: 'Ethernet',
        address: InternetAddress('192.168.93.20'),
        nicClass: NicClass.physical,
      ),
    ];

void main() {
  group('parseNetAdapters', () {
    test('parses an array of multiple adapters', () {
      const jsonText =
          '[{"Name":"Wi-Fi","Status":"Up","PhysicalMediaType":"Native 802.11"},'
          '{"Name":"\u4ee5\u592a\u7f51","Status":"Disconnected","PhysicalMediaType":"802.3"}]';
      final adapters = parseNetAdapters(jsonText);

      expect(adapters, hasLength(2));
      expect(adapters![0].name, 'Wi-Fi');
      expect(adapters[0].status, 'Up');
      expect(adapters[0].mediaType, 'Native 802.11');
      expect(adapters[1].mediaType, '802.3');
    });

    test('accepts a single adapter object from ConvertTo-Json', () {
      const jsonText =
          '{"Name":"Wi-Fi","Status":"Disabled","PhysicalMediaType":"Native 802.11"}';
      final adapters = parseNetAdapters(jsonText);

      expect(adapters, hasLength(1));
      expect(adapters!.single.status, 'Disabled');
    });

    test('returns null for invalid adapter output', () {
      expect(parseNetAdapters('not json'), isNull);
    });

    test('treats empty PowerShell output as zero adapters (no_wlan_adapter)', () {
      final adapters = parseNetAdapters('   \r\n');
      expect(adapters, isEmpty);
      expect(apChannelReadiness(adapters).reason, 'no_wlan_adapter');
    });

    test('tolerates non-string scalar fields without throwing TypeError', () {
      const jsonText =
          '[{"Name":"Wi-Fi","Status":2,"PhysicalMediaType":"Native 802.11"}]';
      final adapters = parseNetAdapters(jsonText);
      expect(adapters, hasLength(1));
      expect(adapters!.single.status, '2');
    });
  });

  group('apChannelReadiness', () {
    NetAdapterInfo adapter({
      String mediaType = 'Native 802.11',
      String status = 'Up',
    }) => NetAdapterInfo(name: 'Wi-Fi', status: status, mediaType: mediaType);

    test('enabled wireless adapter makes AP available', () {
      final entry = apChannelReadiness([
        adapter(mediaType: '802.3'),
        adapter(status: 'Disconnected'),
      ]);
      expect(entry.capability, ChannelCapability.available);
      expect(entry.reason, 'ready');
    });

    test('all wireless adapters disabled makes AP limited and repairable', () {
      final entry = apChannelReadiness([adapter(status: 'Disabled')]);
      expect(entry.capability, ChannelCapability.limited);
      expect(entry.reason, 'wlan_disabled');
    });

    test('missing wireless adapter makes AP unavailable', () {
      final entry = apChannelReadiness([
        adapter(mediaType: '802.3', status: 'Up'),
      ]);
      expect(entry.capability, ChannelCapability.unavailable);
      expect(entry.reason, 'no_wlan_adapter');
    });

    test('failed probe makes AP unavailable', () {
      final entry = apChannelReadiness(null);
      expect(entry.capability, ChannelCapability.unavailable);
      expect(entry.reason, 'adapter_probe_failed');
    });
  });

  group('DesktopEnvironmentProbe.probe', () {
    test('ready BLE and WLAN allow all three discovery channels', () async {
      final probe = DesktopEnvironmentProbe(
        probeBle: () async => const CtEnvironmentReport(
          readiness: CtBleReadiness.ready,
          detail: 'radio on',
        ),
        enumerateAdapters: () async => '[{"Name":"Wi-Fi","Status":"Up","PhysicalMediaType":"Native 802.11"}]',
        nicEnumerator: nicList,
      );

      final report = await probe.probe();

      expect(report.canProceed, isTrue);
      expect(
        report.channel(DiscoveryChannel.ble)?.capability,
        ChannelCapability.available,
      );
      expect(
        report.channel(DiscoveryChannel.accessPoint)?.capability,
        ChannelCapability.available,
      );
      // CT-Disc probes real interfaces; a physical adapter makes it ready.
      expect(
        report.channel(DiscoveryChannel.ctDisc)?.capability,
        ChannelCapability.available,
      );
    });

    test('limited AP does not block scanning when BLE is available', () async {
      final probe = DesktopEnvironmentProbe(
        probeBle: () async => const CtEnvironmentReport(
          readiness: CtBleReadiness.ready,
          detail: 'radio on',
        ),
        enumerateAdapters: () async => null,
        nicEnumerator: nicList,
      );

      final report = await probe.probe();

      expect(report.canProceed, isTrue);
      final ap = report.channel(DiscoveryChannel.accessPoint)!;
      expect(ap.capability, ChannelCapability.unavailable);
      expect(ap.reason, 'adapter_probe_failed');
    });

    test('BLE probe exceptions degrade to transient without affecting other channels', () async {
      final probe = DesktopEnvironmentProbe(
        probeBle: () async => throw Exception('radio gone'),
        enumerateAdapters: () async => '[{"Name":"Wi-Fi","Status":"Up","PhysicalMediaType":"Native 802.11"}]',
        nicEnumerator: nicList,
      );

      final report = await probe.probe();

      final ble = report.channel(DiscoveryChannel.ble)!;
      expect(ble.capability, ChannelCapability.limited);
      expect(ble.reason, 'transient');
      expect(ble.detail, contains('radio gone'));
      expect(
        report.channel(DiscoveryChannel.accessPoint)?.capability,
        ChannelCapability.available,
      );
    });

    test('all channels unavailable prevents scanning', () async {
      final probe = DesktopEnvironmentProbe(
        probeBle: () async => const CtEnvironmentReport(
          readiness: CtBleReadiness.poweredOff,
          detail: 'radio off',
        ),
        enumerateAdapters: () async => null,
        nicEnumerator: ({bool includeVirtual = false}) async => [],
      );

      final report = await probe.probe();

      expect(report.canProceed, isFalse);
    });

    test(
        'direct Ethernet 169.254.x.x physical NIC keeps CT-Disc available even with Wi-Fi and BLE off',
        () async {
      final probe = DesktopEnvironmentProbe(
        probeBle: () async => const CtEnvironmentReport(
          readiness: CtBleReadiness.poweredOff,
          detail: 'radio off',
        ),
        enumerateAdapters: () async =>
            '[{"Name":"Wi-Fi","Status":"Disabled","PhysicalMediaType":"Native 802.11"}]',
        nicEnumerator: ({bool includeVirtual = false}) async =>
            nicEndpointsFromInterfaces(
              [
                (
                  name: 'en7',
                  addresses: [InternetAddress('169.254.42.10')],
                ),
              ],
              includeVirtual: includeVirtual,
            ),
      );

      final report = await probe.probe();

      expect(report.canProceed, isTrue);
      final ctDisc = report.channel(DiscoveryChannel.ctDisc)!;
      expect(ctDisc.capability, ChannelCapability.available);
      expect(ctDisc.reason, 'ready');
    });

    // Round-3 A2: a wedged probe leg must resolve via the cap, not hang the
    // caller (the controller's in-flight flag would brick the re-check
    // button).
    test('a hung leg resolves as a degraded report after the cap', () async {
      final probe = DesktopEnvironmentProbe(
        probeBle: () => Completer<CtEnvironmentReport>().future,
        enumerateAdapters: () => Completer<String?>().future,
        nicEnumerator: ({bool includeVirtual = false}) =>
            Completer<List<NicEndpoint>>().future,
        legTimeout: const Duration(milliseconds: 50),
      );

      final report = await probe.probe();

      final ble = report.channel(DiscoveryChannel.ble)!;
      expect(ble.capability, ChannelCapability.limited);
      expect(ble.reason, 'transient');
      expect(ble.detail, contains('timed out'));
      expect(
        report.channel(DiscoveryChannel.accessPoint)?.reason,
        'adapter_probe_failed',
      );
    });

    test('unparseable adapter JSON degrades to adapter_probe_failed',
        () async {
      final probe = DesktopEnvironmentProbe(
        probeBle: () async => const CtEnvironmentReport(
          readiness: CtBleReadiness.ready,
          detail: 'radio on',
        ),
        enumerateAdapters: () async => 'not json',
        nicEnumerator: nicList,
      );

      final report = await probe.probe();

      expect(
        report.channel(DiscoveryChannel.accessPoint)?.reason,
        'adapter_probe_failed',
      );
    });
  });

  // macOS leg of the adapter enumeration: CoreWLAN reports one WLAN
  // interface's power state instead of a Get-NetAdapter table, so it is
  // mapped onto the adapter list apChannelReadiness already understands.
  group('apAdaptersFromMacState', () {
    test('unknown state stays null (probe failed)', () {
      expect(apAdaptersFromMacState(null), isNull);
    });

    test('no WLAN interface is an empty list (no_wlan_adapter)', () {
      final adapters =
          apAdaptersFromMacState((present: false, powerOn: false));
      expect(adapters, isEmpty);
      expect(apChannelReadiness(adapters).reason, 'no_wlan_adapter');
    });

    test('powered off maps to a disabled adapter (wlan_disabled)', () {
      final readiness = apChannelReadiness(
        apAdaptersFromMacState((present: true, powerOn: false)),
      );
      expect(readiness.capability, ChannelCapability.limited);
      expect(readiness.reason, kWlanDisabledReason);
    });

    test('powered on maps to an enabled adapter (ready)', () {
      final adapters =
          apAdaptersFromMacState((present: true, powerOn: true))!;
      expect(adapters.single.mediaType, kWlanMediaType);
      final readiness = apChannelReadiness(adapters);
      expect(readiness.capability, ChannelCapability.available);
      expect(readiness.reason, 'ready');
    });
  });

  // macOS location gate: CoreWLAN hides SSIDs unless the app is authorized
  // for Location Services, so the AP verdict composes the adapter state
  // with the location status.
  group('apReadinessWithLocation', () {
    const ready = ChannelReadiness(
      channel: DiscoveryChannel.accessPoint,
      capability: ChannelCapability.available,
      reason: 'ready',
    );

    test('a closed location gate limits an otherwise ready channel', () {
      final denied = apReadinessWithLocation(ready, MacLocationStatus.denied);
      expect(denied.capability, ChannelCapability.limited);
      expect(denied.reason, kLocationDeniedReason);

      final pending = apReadinessWithLocation(ready, MacLocationStatus.pending);
      expect(pending.capability, ChannelCapability.limited);
      expect(pending.reason, kLocationPendingReason);
    });

    test('authorized, not yet requested, and unknown keep the base', () {
      for (final location in [
        MacLocationStatus.authorized,
        MacLocationStatus.notRequested,
        null,
      ]) {
        expect(apReadinessWithLocation(ready, location), same(ready),
            reason: '$location');
      }
    });

    test('an adapter problem outranks the location verdict', () {
      const disabled = ChannelReadiness(
        channel: DiscoveryChannel.accessPoint,
        capability: ChannelCapability.limited,
        reason: kWlanDisabledReason,
      );
      expect(
        apReadinessWithLocation(disabled, MacLocationStatus.denied),
        same(disabled),
      );
    });
  });

  group('DesktopEnvironmentProbe location leg', () {
    DesktopEnvironmentProbe probeWith(
      Future<MacLocationStatus?> Function() locationStatus, {
      Duration legTimeout = const Duration(seconds: 10),
    }) =>
        DesktopEnvironmentProbe(
          probeBle: () async => const CtEnvironmentReport(
            readiness: CtBleReadiness.ready,
            detail: 'fake ready',
          ),
          enumerateAdapters: () async =>
              '[{"Name":"Wi-Fi","Status":"Up",'
              '"PhysicalMediaType":"Native 802.11"}]',
          locationStatus: locationStatus,
          nicEnumerator: ({bool includeVirtual = false}) async => [],
          legTimeout: legTimeout,
        );

    test('a denied location status limits the AP entry; flow proceeds',
        () async {
      final report =
          await probeWith(() async => MacLocationStatus.denied).probe();

      final ap = report.channel(DiscoveryChannel.accessPoint)!;
      expect(ap.capability, ChannelCapability.limited);
      expect(ap.reason, kLocationDeniedReason);
      expect(report.canProceed, isTrue);
    });

    test('a hung location leg resolves as no verdict after the cap', () async {
      final report = await probeWith(
        () => Completer<MacLocationStatus?>().future,
        legTimeout: const Duration(milliseconds: 50),
      ).probe();

      final ap = report.channel(DiscoveryChannel.accessPoint)!;
      expect(ap.capability, ChannelCapability.available);
      expect(ap.reason, 'ready');
    });
  });
}
