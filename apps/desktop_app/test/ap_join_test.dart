// SoftAP controller coverage: join, HTTP setup, capabilities, Wi-Fi restoration on
// failure, link loss and reconnection. Web mode holds the joined link and opens a page
// without starting a CT-Prov session.
library;

import 'package:ap_discovery_adapter/ap_discovery_adapter.dart';
import 'package:discovery_domain/discovery_domain.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provisioning_session/provisioning_session.dart';

import 'package:desktop_app/provisioning/provisioning_controller.dart';
import 'package:desktop_app/services/device_web_opener.dart';

import 'provisioning_fakes.dart';

Future<ProvisioningController> wiredAp(
  FakeSource source,
  FakeApJoiner joiner,
  FakeApTransport transport, {
  DeviceWebOpener? webPageOpener,
}) async {
  final controller = ProvisioningController(
    environmentProbe: readyProbe(),
    discoverySource: source,
    establishPairing: (_) async {},
    connectChannel: (_, __) async => FakeCtDevice(),
    linkEvents: (_) => const Stream<bool>.empty(),
    apJoiner: joiner,
    apTransportFactory: (_) => transport,
    webPageOpener: webPageOpener,
    selfCheckHold: Duration.zero,
  );
  addTearDown(controller.dispose);
  addTearDown(source.close);
  await controller.runSelfCheck();
  await until(() => source.startCount == 1, 'selfcheck did not start scan');
  source.emit(apCandidate());
  await until(
    () => controller.phase == SessionPhase.resultsAvailable,
    'AP candidate did not surface in results',
  );
  return controller;
}

void main() {
  test('AP-only candidate joins by SSID, reads capabilities, and restores Wi-Fi', () async {
    final source = FakeSource();
    final joiner = FakeApJoiner();
    final transport = FakeApTransport();
    final controller = await wiredAp(source, joiner, transport);

    await controller.selectCandidate(controller.candidates.first);
    await until(
      () => controller.phase == SessionPhase.choosingSections,
      'softAP chain did not reach capabilities',
    );

    // Join receives the raw SSID; legacy model segments such as NE101-P cannot be
    // rebuilt from modelHint.
    expect(joiner.joins, ['NE101-P_BBC6DC']);
    expect(controller.deviceInfo?.deviceName, 'NE101-P_BBC6DC');
    expect(controller.capabilities?.sections.first.name, 'wifi');
    expect(joiner.restores, isEmpty);

    // Session cleanup restores the original Wi-Fi snapshot.
    await controller.rescan();
    expect(joiner.restores, [
      const WlanRestorePoint(ssid: 'TP-LINK-5G', profileName: 'TP-LINK-5G'),
    ]);
  });

  test('join failure reports connectionError and restores the captured Wi-Fi snapshot', () async {
    final source = FakeSource();
    final joiner = FakeApJoiner();
    joiner.joinError = const ApJoinException(kJoinTimeout, 'not associated');
    final transport = FakeApTransport();
    final controller = await wiredAp(source, joiner, transport);

    await controller.selectCandidate(controller.candidates.first);
    await until(
      () => controller.phase == SessionPhase.connectionError,
      'join failure did not surface as connectionError',
    );
    expect(controller.lastProblem?.reason, kJoinTimeout);
    // Join may already have moved the radio; failure cleanup must restore it too.
    expect(joiner.restores.length, 1);
    expect(transport.requests, 0);
  });

  test('CT-Disc-only candidate without an endpoint remains channel_unsupported', () async {
    final source = FakeSource();
    final joiner = FakeApJoiner();
    final transport = FakeApTransport();
    final controller = await wiredAp(source, joiner, transport);

    // Use a distinct MAC suffix: a shared suffix merges AP and CT-Disc into one row,
    // which would take the softAP path instead of channel_unsupported.
    final ctdisc = DiscoveryCandidate(
      candidateId: 'ctdisc:CCDDEE@Ethernet',
      macSuffix: 'CCDDEE',
      channels: const {DiscoveryChannel.ctDisc},
      provisionable: true,
      busy: false,
      lastSeen: DateTime.now(),
    );
    source.emit(ctdisc);
    await until(
      () => controller.candidates.any((c) => c.candidateId == ctdisc.candidateId),
      'ctdisc candidate did not merge in',
    );
    await controller.selectCandidate(
      controller.candidates.firstWhere(
        (c) => c.candidateId == ctdisc.candidateId,
      ),
    );
    await until(
      () => controller.phase == SessionPhase.connectionError,
      'ctdisc-only row did not fail',
    );
    expect(controller.lastProblem?.reason, 'channel_unsupported');
    expect(joiner.joins, isEmpty);
  });

  test('unreachable device enters linkLost and reconnect rejoins with Wi-Fi restoration', () async {
    final source = FakeSource();
    final joiner = FakeApJoiner();
    final transport = FakeApTransport();
    final controller = await wiredAp(source, joiner, transport);

    await controller.selectCandidate(controller.candidates.first);
    await until(
      () => controller.phase == SessionPhase.choosingSections,
      'softAP chain did not reach capabilities',
    );

    // Opening Wi-Fi triggers config.get prefill; making HTTP unreachable enters
    // linkLost.
    transport.dropped = true;
    await controller.openSection('wifi');
    await until(
      () => controller.phase == SessionPhase.linkLost,
      'ap_unreachable did not map to linkLost',
    );
    // Link loss releases the link and restores Wi-Fi once, keeping the
    // original pre-session snapshot for a later reconnect.
    const originalWifi = WlanRestorePoint(
      ssid: 'TP-LINK-5G',
      profileName: 'TP-LINK-5G',
    );
    expect(joiner.restores, [originalWifi]);

    // Reconnect joins again, rereads capabilities, and rearms the original restore
    // point. Since Wi-Fi editing was active when disconnected, resume editingConfig in
    // place instead of returning to module selection.
    transport.dropped = false;
    await controller.reconnectLink();
    await until(
      () => controller.phase == SessionPhase.editingConfig,
      'reconnect did not restore the session in place',
    );
    expect(joiner.joins, hasLength(2));
    await controller.rescan();
    expect(joiner.restores, [originalWifi, originalWifi]);
  });

  test('CT-Disc-first merged with AP still joins softAP using the AP SSID', () async {
    final source = FakeSource();
    final joiner = FakeApJoiner();
    final transport = FakeApTransport();
    final openedUrls = <Uri>[];
    final controller = await wiredAp(
      source,
      joiner,
      transport,
      webPageOpener: (url) async {
        openedUrls.add(url);
        return true;
      },
    );

    final ctdisc = DiscoveryCandidate(
      candidateId: 'ctdisc:20007F@Ethernet',
      macSuffix: '20007F',
      host: '192.168.1.50',
      channels: const {DiscoveryChannel.ctDisc},
      provisionable: true,
      busy: false,
      lastSeen: DateTime.now(),
    );
    final ap = DiscoveryCandidate(
      candidateId: 'ap:NE301_20007F',
      macSuffix: '20007F',
      modelHint: 'NE301',
      apSsid: 'NE301_20007F',
      channels: const {DiscoveryChannel.accessPoint},
      provisionable: true,
      busy: false,
      lastSeen: DateTime.now().add(const Duration(seconds: 1)),
    );
    source.emit(ctdisc);
    source.emit(ap);
    await until(
      () => controller.candidates.any(
        (c) =>
            c.macSuffix == '20007F' &&
            c.channels.contains(DiscoveryChannel.accessPoint),
      ),
      'merged CT-Disc + AP candidate did not surface',
    );

    final merged = controller.candidates.firstWhere(
      (c) => c.macSuffix == '20007F',
    );
    expect(merged.candidateId, 'ctdisc:20007F@Ethernet');
    expect(merged.apSsid, 'NE301_20007F');

    await controller.selectCandidate(merged, viaWeb: true);
    await until(
      () => controller.phase == SessionPhase.webBrowsing,
      'merged candidate did not reach webBrowsing over softAP',
    );
    expect(joiner.joins, ['NE301_20007F']);
    expect(openedUrls, [Uri.parse('http://192.168.10.10/')]);
  });

  group('web mode opens the device page and holds the joined link', () {
    test('join enters webBrowsing without CT-Prov requests and restores only on disconnect', () async {
      final source = FakeSource();
      final joiner = FakeApJoiner();
      final transport = FakeApTransport();
      final openedUrls = <Uri>[];
      final controller = await wiredAp(
        source,
        joiner,
        transport,
        webPageOpener: (url) async {
          openedUrls.add(url);
          return true;
        },
      );

      await controller.selectCandidate(controller.candidates.first,
          viaWeb: true);
      await until(
        () => controller.phase == SessionPhase.webBrowsing,
        'web mode did not reach webBrowsing',
      );

      // NE101 uses its default gateway root. No CT-Prov session is open; the link stays
      // held.
      expect(openedUrls, [Uri.parse('http://192.168.1.1/')]);
      expect(controller.webPageOpened, isTrue);
      expect(transport.requests, 0);
      expect(joiner.restores, isEmpty);

      // Ending web browsing releases the link, restores Wi-Fi, and resumes scanning.
      await controller.finishWebBrowsing();
      await until(
        () => controller.phase == SessionPhase.scanning,
        'finishWebBrowsing did not return to scanning',
      );
      expect(joiner.restores, hasLength(1));
      expect(transport.requests, 0);
    });

    test('NE301 resolves its model-specific web endpoint', () async {
      final source = FakeSource();
      final joiner = FakeApJoiner();
      final transport = FakeApTransport();
      final openedUrls = <Uri>[];
      final controller = await wiredAp(
        source,
        joiner,
        transport,
        webPageOpener: (url) async {
          openedUrls.add(url);
          return true;
        },
      );

      final ne301 = DiscoveryCandidate(
        candidateId: 'ap:NE301_20007F',
        macSuffix: '20007F',
        modelHint: 'NE301',
        channels: const {DiscoveryChannel.accessPoint},
        provisionable: true,
        busy: false,
        lastSeen: DateTime.now(),
      );
      source.emit(ne301);
      await until(
        () => controller.candidates.any((c) => c.candidateId == ne301.candidateId),
        'NE301 candidate did not surface',
      );
      await controller.selectCandidate(
        controller.candidates
            .firstWhere((c) => c.candidateId == ne301.candidateId),
        viaWeb: true,
      );
      await until(
        () => controller.phase == SessionPhase.webBrowsing,
        'web mode did not reach webBrowsing',
      );
      expect(openedUrls, [Uri.parse('http://192.168.10.10/')]);
      expect(joiner.gatewayHosts, ['192.168.10.10']);
    });

    test('EK410 resolves its endpoint and WPA2 credentials by model', () async {
      final source = FakeSource();
      final joiner = FakeApJoiner();
      final transport = FakeApTransport();
      final openedUrls = <Uri>[];
      final controller = await wiredAp(
        source,
        joiner,
        transport,
        webPageOpener: (url) async {
          openedUrls.add(url);
          return true;
        },
      );

      final ek410 = DiscoveryCandidate(
        candidateId: 'ap:EK410_A1B2C3',
        macSuffix: 'A1B2C3',
        modelHint: 'EK410',
        channels: const {DiscoveryChannel.accessPoint},
        provisionable: true,
        busy: false,
        lastSeen: DateTime.now(),
      );
      source.emit(ek410);
      await until(
        () => controller.candidates.any((c) => c.candidateId == ek410.candidateId),
        'EK410 candidate did not surface',
      );
      await controller.selectCandidate(
        controller.candidates
            .firstWhere((c) => c.candidateId == ek410.candidateId),
        viaWeb: true,
      );
      await until(
        () => controller.phase == SessionPhase.webBrowsing,
        'web mode did not reach webBrowsing',
      );
      expect(openedUrls, [Uri.parse('http://192.168.4.1/')]);
      expect(joiner.gatewayHosts, ['192.168.4.1']);
      // EK410 ships a WPA2-PSK softAP: the joiner must see the passphrase.
      expect(joiner.passwords, ['12345678']);
    });

    test('browser failure keeps webBrowsing active and reopening recovers', () async {
      final source = FakeSource();
      final joiner = FakeApJoiner();
      final transport = FakeApTransport();
      var openResult = false;
      final openedUrls = <Uri>[];
      final controller = await wiredAp(
        source,
        joiner,
        transport,
        webPageOpener: (url) async {
          openedUrls.add(url);
          return openResult;
        },
      );

      await controller.selectCandidate(controller.candidates.first,
          viaWeb: true);
      await until(
        () => controller.phase == SessionPhase.webBrowsing,
        'web mode did not reach webBrowsing',
      );
      expect(controller.webPageOpened, isFalse); // The panel offers a failure note and reopen action.
      expect(joiner.restores, isEmpty); // Browser launch failure does not release the link.

      openResult = true;
      await controller.reopenWebPage();
      expect(controller.webPageOpened, isTrue);
      expect(openedUrls, hasLength(2));
    });

    test('retry after join failure retains web mode', () async {
      final source = FakeSource();
      final joiner = FakeApJoiner();
      joiner.joinError = const ApJoinException(kJoinTimeout, 'not associated');
      final transport = FakeApTransport();
      final openedUrls = <Uri>[];
      final controller = await wiredAp(
        source,
        joiner,
        transport,
        webPageOpener: (url) async {
          openedUrls.add(url);
          return true;
        },
      );

      await controller.selectCandidate(controller.candidates.first,
          viaWeb: true);
      await until(
        () => controller.phase == SessionPhase.connectionError,
        'join failure did not surface',
      );
      expect(openedUrls, isEmpty);

      joiner.joinError = null;
      await controller.retryConnect();
      await until(
        () => controller.phase == SessionPhase.webBrowsing,
        'retry did not keep web mode',
      );
      expect(openedUrls, [Uri.parse('http://192.168.1.1/')]);
    });
  });
}
