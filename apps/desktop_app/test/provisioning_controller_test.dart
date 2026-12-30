// Controller coverage spans self-check, discovery, connection, capabilities, recovery,
// timeout cleanup, and candidate lifetimes scoped to each scan task.
library;

import 'dart:async';
import 'dart:io';

import 'package:ap_discovery_adapter/ap_discovery_adapter.dart';
import 'package:ble_universal/ble_universal.dart';
import 'package:ct_disc_adapter/ct_disc_adapter.dart';
import 'package:communication_domain/communication_domain.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provisioning_session/provisioning_session.dart';

import 'package:desktop_app/provisioning/provisioning_controller.dart';
import 'package:desktop_app/services/environment_probe.dart';
import 'package:desktop_app/services/mac_wlan.dart'
    show MacApScanBlocker, MacLocationStatus;

import 'provisioning_fakes.dart';

ProvisioningController makeController(
  DiscoverySource source, {
  DesktopEnvironmentProbe? probe,
  Future<CtGattChannel> Function(String, void Function(String))? connect,
  Stream<bool> Function(String deviceId)? linkEvents,
  Duration scanTimeout = const Duration(seconds: 20),
  Duration sweepInterval = const Duration(seconds: 3),
}) => ProvisioningController(
  environmentProbe: probe ?? readyProbe(),
  discoverySource: source,
  establishPairing: (_) async {},
  connectChannel: connect ?? ((_, __) async => FakeCtDevice()),
  // Default empty stream: cases not exercising link loss never touch
  // the universal_ble static (no plugin in the test environment).
  linkEvents: linkEvents ?? ((_) => const Stream<bool>.empty()),
  scanTimeout: scanTimeout,
  sweepInterval: sweepInterval,
  // Zero countdown preserves the tests' immediate self-check-to-scan behavior.
  selfCheckHold: Duration.zero,
);

/// Drives selfcheck → candidate → connect up to choosingSections; registers
/// teardowns in the enclosing test scope.
Future<ProvisioningController> connectedToCaps(
  FakeSource source,
  FakeCtDevice device, {
  Future<CtGattChannel> Function(String, void Function(String))? connect,
  Stream<bool> Function(String deviceId)? linkEvents,
}) async {
  final controller = makeController(
    source,
    connect: connect ?? ((_, __) async => device),
    linkEvents: linkEvents,
  );
  addTearDown(controller.dispose);
  addTearDown(source.close);
  addTearDown(device.close);
  await controller.runSelfCheck();
  // Phase events are delivered async: wait for the scan subscription before
  // feeding a candidate, otherwise the broadcast stream drops it.
  await until(() => source.startCount == 1, 'selfcheck did not start scan');
  source.emit(sampleCandidate());
  await until(
    () => controller.phase == SessionPhase.resultsAvailable,
    'candidate did not move phase',
  );
  await controller.selectCandidate(controller.candidates.first);
  expect(controller.phase, SessionPhase.choosingSections);
  return controller;
}

void main() {
  test(
    'full chain: selfcheck → scan → candidate → connect → capabilities',
    () async {
      final source = FakeSource();
      final device = FakeCtDevice();
      final controller = makeController(
        source,
        connect: (_, __) async => device,
      );
      addTearDown(controller.dispose);
      addTearDown(source.close);
      addTearDown(device.close);

      await controller.runSelfCheck();
      expect(controller.phase, SessionPhase.scanning);
      expect(controller.environmentReport!.canProceed, isTrue);
      await until(() => source.startCount == 1, 'selfcheck did not start scan');

      source.emit(sampleCandidate());
      await until(
        () => controller.phase == SessionPhase.resultsAvailable,
        'candidate did not move phase',
      );
      // Continuous discovery keeps running after candidates arrive. Rows expire by TTL;
      // only timeout, selection, or cleanup stops the source.
      expect(source.stopCount, 0);
      expect(controller.candidates, hasLength(1));

      await controller.selectCandidate(controller.candidates.first);
      expect(controller.phase, SessionPhase.choosingSections);
      expect(controller.deviceInfo!.model, 'NE101');
      expect(controller.deviceInfo!.deviceName, 'NE101-AABBCC');
      expect(controller.capabilities!.sections.map((section) => section.name), [
        'wifi',
        'cellular',
        'mqtt',
      ]);
      expect(controller.capabilities!.currentNetwork, isNull);
      expect(controller.connectSteps, isNotEmpty);
      // v7d timeline: every recorded step carries a wall-clock stamp, one
      // per entry, all landed before "now".
      expect(
        controller.connectStepTimes.length,
        controller.connectSteps.length,
      );
      final now = DateTime.now();
      for (final stamp in controller.connectStepTimes) {
        expect(stamp.isBefore(now), isTrue);
      }
    },
  );

  test('v7d connectStepTimes: cleared and refilled on connect retry', () async {
    final source = FakeSource();
    final controller = makeController(
      source,
      connect: (_, __) async => throw Exception('gatt link gone'),
    );
    addTearDown(controller.dispose);
    addTearDown(source.close);

    await controller.runSelfCheck();
    // Phase events are async; wait for the source subscription before feeding
    // candidates or the broadcast stream drops them.
    await until(() => source.startCount == 1, 'selfcheck did not start scan');
    source.emit(sampleCandidate());
    await until(
      () => controller.phase == SessionPhase.resultsAvailable,
      'candidate did not move phase',
    );

    await controller.selectCandidate(controller.candidates.first);
    expect(controller.phase, SessionPhase.connectionError);
    expect(controller.connectStepTimes, isNotEmpty);
    final failedStampCount = controller.connectStepTimes.length;

    // choosingSections has no edge back to resultsAvailable, so the
    // reachable clear-and-refill path is retry after a failed connect.
    final retryStart = DateTime.now();
    await controller.retryConnect();
    expect(controller.phase, SessionPhase.connectionError);
    // The retry's stamps replace the failed run's: parity with the step
    // list (an append would double it) and every stamp lands at or after
    // the moment the retry began (direct wall-clock comparison ties on
    // Windows clock resolution, so compare against the retry boundary).
    expect(controller.connectStepTimes.length, controller.connectSteps.length);
    expect(controller.connectStepTimes.length, failedStampCount);
    for (final stamp in controller.connectStepTimes) {
      expect(stamp.isBefore(retryStart), isFalse);
    }
  });

  test('connect failure → connectionError → switch back to results', () async {
    final source = FakeSource();
    final controller = makeController(
      source,
      connect: (_, __) async => throw Exception('gatt link gone'),
    );
    addTearDown(controller.dispose);
    addTearDown(source.close);

    await controller.runSelfCheck();
    // Phase events are async; wait for the source subscription before feeding
    // candidates or the broadcast stream drops them.
    await until(() => source.startCount == 1, 'selfcheck did not start scan');
    source.emit(sampleCandidate());
    await until(
      () => controller.phase == SessionPhase.resultsAvailable,
      'candidate did not move phase',
    );

    await controller.selectCandidate(controller.candidates.first);
    expect(controller.phase, SessionPhase.connectionError);
    expect(controller.lastProblem!.reason, 'connect_failed');

    controller.switchCandidate();
    expect(controller.phase, SessionPhase.resultsAvailable);
    expect(controller.candidates, hasLength(1));
  });

  test('capabilities failure → capabilityError with protocol reason', () async {
    final source = FakeSource();
    final device = FakeCtDevice(rejectDeviceInfo: true);
    final controller = makeController(source, connect: (_, __) async => device);
    addTearDown(controller.dispose);
    addTearDown(source.close);
    addTearDown(device.close);

    await controller.runSelfCheck();
    // Phase events are async; wait for the source subscription before feeding
    // candidates or the broadcast stream drops them.
    await until(() => source.startCount == 1, 'selfcheck did not start scan');
    source.emit(sampleCandidate());
    await until(
      () => controller.phase == SessionPhase.resultsAvailable,
      'candidate did not move phase',
    );

    await controller.selectCandidate(controller.candidates.first);
    expect(controller.phase, SessionPhase.capabilityError);
    expect(controller.lastProblem!.reason, 'device_info_error');
    expect(controller.lastProblem!.message, contains('ERR_DEVICE_BUSY'));
  });

  test('scan timeout with no candidate → scanEmpty, source stopped', () async {
    final source = FakeSource();
    final controller = makeController(
      source,
      scanTimeout: const Duration(milliseconds: 60),
    );
    addTearDown(controller.dispose);
    addTearDown(source.close);

    await controller.runSelfCheck();
    expect(controller.phase, SessionPhase.scanning);
    await until(
      () => controller.phase == SessionPhase.scanEmpty,
      'scan timeout did not fire',
    );
    await until(() => source.stopCount >= 1, 'scan source not stopped');

    // Rescanning from empty runs cleanup and starts a fresh scan cycle.
    await controller.rescan();
    expect(controller.phase, SessionPhase.scanning);
    await until(() => source.startCount == 2, 'rescan did not restart scan');
  });

  test('rescan drops previous candidates (list scoped to scan task)', () async {
    final source = FakeSource();
    final controller = makeController(source);
    addTearDown(controller.dispose);
    addTearDown(source.close);

    await controller.runSelfCheck();
    // Phase events are async; wait for the source subscription before feeding
    // candidates or the broadcast stream drops them.
    await until(() => source.startCount == 1, 'selfcheck did not start scan');
    source.emit(sampleCandidate());
    await until(
      () => controller.phase == SessionPhase.resultsAvailable,
      'candidate did not move phase',
    );
    expect(controller.candidates, hasLength(1));

    await controller.rescan();
    await until(() => source.startCount == 2, 'rescan did not restart scan');
    expect(controller.candidates, isEmpty);
  });

  // A machine without Bluetooth (or with the radio off) must still scan
  // over softAP and CT-Disc: one channel's start failure only degrades.

  test(
    'a channel whose source fails to start does not stop the others',
    () async {
      final ble = FakeSource(channel: DiscoveryChannel.ble)
        ..startError = StateError('Bluetooth is not available');
      final ap = FakeSource(channel: DiscoveryChannel.accessPoint);
      final controller = makeController(CompositeDiscoverySource([ble, ap]));
      addTearDown(controller.dispose);
      addTearDown(ble.close);
      addTearDown(ap.close);

      await controller.runSelfCheck();
      await until(() => ap.startCount == 1, 'healthy channel did not start');

      expect(controller.phase, SessionPhase.scanning);

      ap.emit(apCandidate());
      await until(
        () => controller.phase == SessionPhase.resultsAvailable,
        'candidate did not move phase',
      );
      expect(
        controller.candidates.single.channels,
        {DiscoveryChannel.accessPoint},
      );
    },
  );

  test('rescan retries the failed channel and keeps scanning', () async {
    final ble = FakeSource(channel: DiscoveryChannel.ble)
      ..startError = StateError('Bluetooth is not available');
    final ap = FakeSource(channel: DiscoveryChannel.accessPoint);
    final controller = makeController(CompositeDiscoverySource([ble, ap]));
    addTearDown(controller.dispose);
    addTearDown(ble.close);
    addTearDown(ap.close);

    await controller.runSelfCheck();
    await until(() => ap.startCount == 1, 'healthy channel did not start');

    // Radio still off: the rescan attempts the channel again and carries
    // on with the others instead of collapsing into the empty result.
    await controller.rescan();
    await until(
      () => ble.startCount == 2 && ap.startCount == 2,
      'rescan did not restart the sources',
    );
    expect(controller.phase, SessionPhase.scanning);

    // Radio back on: the next rescan picks the channel up.
    ble.startError = null;
    await controller.rescan();
    await until(
      () => ble.startCount == 3,
      'rescan did not retry the failed channel',
    );

    ble.emit(sampleCandidate());
    await until(
      () => controller.phase == SessionPhase.resultsAvailable,
      'candidate did not move phase',
    );
    expect(controller.candidates.single.channels, {DiscoveryChannel.ble});
  });

  test(
    'every source failing to start converges on the empty result',
    () async {
      final ble = FakeSource(channel: DiscoveryChannel.ble)
        ..startError = StateError('Bluetooth is not available');
      final ap = FakeSource(channel: DiscoveryChannel.accessPoint)
        ..startError = StateError('WLAN service unavailable');
      final controller = makeController(CompositeDiscoverySource([ble, ap]));
      addTearDown(controller.dispose);
      addTearDown(ble.close);
      addTearDown(ap.close);

      await controller.runSelfCheck();
      await until(
        () => controller.phase == SessionPhase.scanEmpty,
        'total start failure did not converge',
      );

      expect(controller.lastProblem!.reason, 'source_start_failed');
    },
  );

  // Continuous discovery reopens scanning when candidate expiry empties results.
  // resultsAvailable lasts only until the next sweep, which can be shorter
  // than a Windows CI timer slice, so the listener records it. A 100 ms
  // sweep still completes inside until's 2 s budget.
  test('swept-empty results auto-restart the scan window (v6)', () async {
    final source = FakeSource();
    final controller = makeController(
      source,
      sweepInterval: const Duration(milliseconds: 100),
    );
    addTearDown(controller.dispose);
    addTearDown(source.close);

    await controller.runSelfCheck();
    await until(() => source.startCount == 1, 'selfcheck did not start scan');
    var sawResults = false;
    void watch() {
      if (controller.phase == SessionPhase.resultsAvailable) {
        sawResults = true;
      }
    }

    controller.addListener(watch);
    addTearDown(() => controller.removeListener(watch));
    // The candidate is already older than TTL and expires on the first sweep tick.
    source.emit(
      sampleCandidate(
        seen: DateTime.now().subtract(const Duration(seconds: 30)),
      ),
    );
    await until(() => sawResults, 'candidate did not move phase');
    expect(source.stopCount, 0); // Continuous discovery stays active while candidates are visible.

    await until(
      () => controller.phase == SessionPhase.scanning && source.startCount == 2,
      'sweep expiry did not auto-rescan',
    );
    expect(controller.candidates, isEmpty);
  });

  // Retry replays the original connection sequence for the same candidate.
  test(
    'retryConnect replays the connect chain on the same candidate',
    () async {
      final source = FakeSource();
      final device = FakeCtDevice();
      var attempts = 0;
      final controller = makeController(
        source,
        connect: (_, __) async {
          attempts++;
          if (attempts == 1) throw Exception('gatt link gone');
          return device;
        },
      );
      addTearDown(controller.dispose);
      addTearDown(source.close);
      addTearDown(device.close);

      await controller.runSelfCheck();
      await until(() => source.startCount == 1, 'selfcheck did not start scan');
      source.emit(sampleCandidate());
      await until(
        () => controller.phase == SessionPhase.resultsAvailable,
        'candidate did not move phase',
      );

      await controller.selectCandidate(controller.candidates.first);
      expect(controller.phase, SessionPhase.connectionError);

      await controller.retryConnect();
      expect(attempts, 2);
      expect(controller.phase, SessionPhase.choosingSections);
      expect(controller.selectedCandidate, isNotNull);
    },
  );

  test(
    'blocked selfcheck stays in selfChecking without starting scan',
    () async {
      final source = FakeSource();
      final controller = makeController(source, probe: blockedProbe());
      addTearDown(controller.dispose);
      addTearDown(source.close);

      await controller.runSelfCheck();
      expect(controller.environmentReport!.canProceed, isFalse);
      expect(controller.phase, SessionPhase.selfChecking);
      expect(source.startCount, 0);
    },
  );

  group('M3b selfcheck hold / recheck (A1/A2/A3)', () {
    test(
      'countdown holds after pass; stay cancels; scan-now enters scanning',
      () async {
        final source = FakeSource();
        final controller = ProvisioningController(
          environmentProbe: readyProbe(),
          discoverySource: source,
          establishPairing: (_) async {},
          connectChannel: (_, __) async => FakeCtDevice(),
          selfCheckHold: const Duration(seconds: 1),
        );
        addTearDown(controller.dispose);
        addTearDown(source.close);

        await controller.runSelfCheck();
        expect(controller.phase, SessionPhase.selfChecking);
        expect(controller.selfCheckCountdown, 1);

        controller.stayOnSelfCheck();
        expect(controller.selfCheckCountdown, isNull);
        expect(controller.selfCheckHeld, isTrue);
        // Holding prevents the countdown from firing; remain on self-check beyond the
        // one-second window.
        await Future<void>.delayed(const Duration(milliseconds: 1300));
        expect(controller.phase, SessionPhase.selfChecking);

        controller.startScanNow();
        expect(controller.phase, SessionPhase.scanning);
      },
    );

    test('countdown expiry auto-enters scanning', () async {
      final source = FakeSource();
      final controller = ProvisioningController(
        environmentProbe: readyProbe(),
        discoverySource: source,
        establishPairing: (_) async {},
        connectChannel: (_, __) async => FakeCtDevice(),
        // A subsecond hold has inSeconds zero; the first one-second tick starts
        // scanning.
        selfCheckHold: const Duration(milliseconds: 300),
      );
      addTearDown(controller.dispose);
      addTearDown(source.close);

      await controller.runSelfCheck();
      expect(controller.selfCheckCountdown, 0);
      await until(
        () => controller.phase == SessionPhase.scanning,
        'countdown expiry did not enter scanning',
      );
    });

    test(
      'walk reveals channels one-by-one, then arms the countdown (v6)',
      () async {
        final source = FakeSource();
        final controller = ProvisioningController(
          environmentProbe: readyProbe(),
          discoverySource: source,
          establishPairing: (_) async {},
          connectChannel: (_, __) async => FakeCtDevice(),
          selfCheckHold: const Duration(seconds: 5),
        );
        addTearDown(controller.dispose);
        addTearDown(source.close);

        final running = controller.runSelfCheck();
        // The walk starts at row 0 the moment the report lands.
        await until(
          () => controller.selfCheckWalkIndex == 0,
          'walk did not start at row 0',
        );
        // The countdown must wait until every channel has been revealed.
        expect(controller.selfCheckCountdown, isNull);
        await running;
        expect(controller.selfCheckWalkIndex, -1);
        expect(controller.selfCheckCountdown, 5);
        controller.stayOnSelfCheck();
      },
    );

    test('stay during the walk holds with all rows revealed (v6)', () async {
      final source = FakeSource();
      final controller = ProvisioningController(
        environmentProbe: readyProbe(),
        discoverySource: source,
        establishPairing: (_) async {},
        connectChannel: (_, __) async => FakeCtDevice(),
        selfCheckHold: const Duration(seconds: 5),
      );
      addTearDown(controller.dispose);
      addTearDown(source.close);

      final running = controller.runSelfCheck();
      await until(
        () => controller.selfCheckWalkIndex == 0,
        'walk did not start at row 0',
      );
      controller.stayOnSelfCheck();
      expect(controller.selfCheckWalkIndex, -1);
      expect(controller.selfCheckHeld, isTrue);
      expect(controller.selfCheckCountdown, isNull);
      // runSelfCheck resolves early via the cancelled walk — no countdown arm.
      await running;
      expect(controller.selfCheckHeld, isTrue);
      expect(controller.selfCheckCountdown, isNull);
      expect(controller.phase, SessionPhase.selfChecking);
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(controller.selfCheckCountdown, isNull); // no late arm either
    });

    test('recheck from a later phase refreshes the report only (A2)', () async {
      final source = FakeSource();
      final controller = makeController(source);
      addTearDown(controller.dispose);
      addTearDown(source.close);

      await controller.runSelfCheck();
      await until(() => source.startCount == 1, 'selfcheck did not start scan');
      source.emit(sampleCandidate());
      await until(
        () => controller.phase == SessionPhase.resultsAvailable,
        'candidate did not move phase',
      );

      // Rechecking from another phase refreshes the report without changing phase or
      // scan state.
      final before = controller.environmentReport;
      await controller.runSelfCheck();
      expect(controller.phase, SessionPhase.resultsAvailable);
      expect(identical(controller.environmentReport, before), isFalse);
      expect(source.startCount, 1);
      expect(source.stopCount, 0); // Candidates do not stop continuous discovery.
    });

    // Round-3 A2: a completed check must stamp selfCheckAt and always clear
    // the in-flight flag — a stuck flag silences the re-check button forever.
    test(
      'every check stamps selfCheckAt and clears the in-flight flag',
      () async {
        final source = FakeSource();
        final controller = makeController(source);
        addTearDown(controller.dispose);
        addTearDown(source.close);

        await controller.runSelfCheck();
        final first = controller.selfCheckAt;
        expect(first, isNotNull);
        expect(controller.selfChecking, isFalse);

        // Re-check (mid-scan revisit): fresh stamp object, flag not left on.
        await controller.runSelfCheck();
        expect(identical(controller.selfCheckAt, first), isFalse);
        expect(controller.selfChecking, isFalse);
        expect(controller.phase, SessionPhase.scanning);
      },
    );

    test(
      'blocked selfcheck can be re-run after the environment is fixed (A3)',
      () async {
        final source = FakeSource();
        // Disable both BLE and WLAN; either one alone would allow canProceed.
        var ready = false;
        final probe = DesktopEnvironmentProbe(
          probeBle: () async => CtEnvironmentReport(
            readiness: ready ? CtBleReadiness.ready : CtBleReadiness.poweredOff,
            detail: 'fake switchable',
          ),
          enumerateAdapters: () async => ready
              ? '[{"Name":"Wi-Fi","Status":"Up","PhysicalMediaType":"Native 802.11"}]'
              : null,
          // CT-Disc is also injectable: no interface endpoints exist before repair.
          nicEnumerator: ({bool includeVirtual = false}) async => ready
              ? [
                  NicEndpoint(
                    interfaceName: 'Ethernet',
                    address: InternetAddress('192.168.93.20'),
                    nicClass: NicClass.physical,
                  ),
                ]
              : [],
        );
        final controller = makeController(source, probe: probe);
        addTearDown(controller.dispose);
        addTearDown(source.close);

        await controller.runSelfCheck();
        expect(controller.environmentReport!.canProceed, isFalse);
        expect(controller.phase, SessionPhase.selfChecking);
        expect(source.startCount, 0);

        // After environment repair, rechecking can proceed without restarting the app.
        ready = true;
        await controller.runSelfCheck();
        expect(controller.phase, SessionPhase.scanning);
        await until(() => source.startCount == 1, 'recheck did not start scan');
      },
    );
  });

  group('M3 form / delivery / scan', () {
    test(
      'beginEditing prefills from config.get (masked secrets skipped)',
      () async {
        final source = FakeSource();
        final device = FakeCtDevice();
        final controller = await connectedToCaps(source, device);

        await controller.beginEditing({'wifi', 'mqtt'});
        expect(controller.phase, SessionPhase.editingConfig);
        expect(controller.editingSections, ['wifi', 'mqtt']);
        await until(() => controller.prefillDone, 'prefill did not finish');

        final wifi = controller.drafts['wifi'] as WifiSection;
        expect(wifi.ssid, 'Office-2.4G'); // read-back applied
        expect(wifi.password, isEmpty); // masked value never enters the draft
        final mqtt = controller.drafts['mqtt'] as MqttSection;
        expect(mqtt.enable, isTrue);
        expect(mqtt.port, 8883);
      },
    );

    test(
      'openSection grows the round in capability order and keeps drafts',
      () async {
        final source = FakeSource();
        final device = FakeCtDevice();
        final controller = await connectedToCaps(source, device);

        // First open starts the round with just that module.
        await controller.openSection('cellular');
        expect(controller.phase, SessionPhase.editingConfig);
        expect(controller.editingSections, ['cellular']);
        await until(() => controller.prefillDone, 'prefill did not finish');

        // A second module joins the round in capability order (wifi first).
        await controller.openSection('wifi');
        expect(controller.editingSections, ['wifi', 'cellular']);
        // Later-opened module prefills from the cached config.get snapshot —
        // no second request for the same read-back.
        final wifi = controller.drafts['wifi'] as WifiSection;
        expect(wifi.ssid, 'Office-2.4G');

        // Reopening an open module is a pure view switch: no reorder, and the
        // edited draft is untouched.
        controller.updateDraft(const CellularSection(apn: 'cmnet'));
        await controller.openSection('cellular');
        expect(controller.editingSections, ['wifi', 'cellular']);
        expect((controller.drafts['cellular'] as CellularSection).apn, 'cmnet');

        // Unknown names are no-ops.
        await controller.openSection('nope');
        expect(controller.editingSections, ['wifi', 'cellular']);
      },
    );

    test(
      'removeSection drops a module from the round and allows clean reopen',
      () async {
        final source = FakeSource();
        final device = FakeCtDevice(
          storedConfig: const {
            'wifi': {'ssid': 'Office-2.4G'},
            'mqtt': {
              'enable': true,
              'host': 'mqtt.example.com',
              'port': 8883,
            },
          },
        );
        final controller = await connectedToCaps(source, device);

        await controller.openSection('mqtt');
        await until(() => controller.prefillDone, 'prefill did not finish');
        await controller.openSection('wifi');
        expect(controller.editingSections, ['wifi', 'mqtt']);

        // Removing an invalid or unneeded module clears its draft and
        // problems so the remaining module can still be submitted.
        controller.updateDraft(const WifiSection(ssid: '', password: ''));
        expect(controller.sectionProblems['wifi'], isNotEmpty);
        controller.removeSection('wifi');
        expect(controller.editingSections, ['mqtt']);
        expect(controller.drafts.containsKey('wifi'), isFalse);
        expect(controller.sectionProblems.containsKey('wifi'), isFalse);

        // Removing the last section empties the round and blocks submit.
        controller.removeSection('mqtt');
        expect(controller.editingSections, isEmpty);
        await controller.submit();
        expect(controller.phase, SessionPhase.editingConfig);
        expect(device.lastConfigSet, isNull);

        // Reopening re-seeds from the cached config.get snapshot and submits
        // only that module.
        await controller.openSection('mqtt');
        expect(controller.editingSections, ['mqtt']);
        expect(
          (controller.drafts['mqtt'] as MqttSection).host,
          'mqtt.example.com',
        );
        await controller.submit();
        expect(controller.phase, SessionPhase.completed);
        expect(device.lastConfigSet, {
          'mqtt': {
            'enable': true,
            'host': 'mqtt.example.com',
            'port': 8883,
          },
        });
      },
    );

    test(
      'submit stores both sections then finish returns to scanning',
      () async {
        final source = FakeSource();
        final device = FakeCtDevice();
        final controller = await connectedToCaps(source, device);

        await controller.beginEditing({'wifi', 'mqtt'});
        await until(() => controller.prefillDone, 'prefill did not finish');
        controller.updateDraft(
          const WifiSection(ssid: 'Office-2.4G', password: 'example-password'),
        );
        controller.updateDraft(
          const MqttSection(enable: true, host: 'mqtt.example.com', port: 8883),
        );
        await controller.submit();

        expect(controller.phase, SessionPhase.completed);
        expect(
          controller.deliveryResult!.stored,
          containsAll(['wifi', 'mqtt']),
        );
        expect(controller.deliveryResult!.apply, 'reconnect');
        // Successful delivery immediately records a receipt for history.
        expect(controller.sessionHistory, hasLength(1));
        expect(controller.sessionHistory.single.deviceName, 'NE101-AABBCC');
        expect(controller.sessionHistory.single.model, 'NE101');
        expect(
          controller.sessionHistory.single.sections,
          containsAll(['wifi', 'mqtt']),
        );
        expect(controller.sessionHistory.single.appliedAt, isNotNull);
        expect(device.lastConfigSet, {
          'wifi': {'ssid': 'Office-2.4G', 'password': 'example-password'},
          'mqtt': {'enable': true, 'host': 'mqtt.example.com', 'port': 8883},
        });

        await controller.finishSession();
        expect(controller.phase, SessionPhase.scanning);
        expect(controller.drafts, isEmpty); // editing state cleared
        expect(controller.pageForPhase, 'scan');
      },
    );

    test('client validation blocks submit with per-field problems', () async {
      final source = FakeSource();
      final device = FakeCtDevice();
      final controller = await connectedToCaps(source, device);

      await controller.beginEditing({'wifi'});
      await until(() => controller.prefillDone, 'prefill did not finish');
      controller.updateDraft(const WifiSection(ssid: 'Net', password: 'short'));
      await controller.submit();

      // Stays on the form with the field marked; nothing reached the device.
      expect(controller.phase, SessionPhase.editingConfig);
      expect(
        controller.sectionProblems['wifi'],
        contains(
          predicate<FieldProblem>(
            (problem) =>
                problem.field == 'password' &&
                problem.code == FieldProblemCode.tooShort,
          ),
        ),
      );
      expect(device.lastConfigSet, isNull);

      controller.updateDraft(
        const WifiSection(ssid: 'Net', password: 'example-password'),
      );
      await controller.submit();
      expect(controller.phase, SessionPhase.completed);
    });

    test('undeclared field is gated client-side before config.set', () async {
      final source = FakeSource();
      final device = FakeCtDevice(); // ne101 wifi fields: ssid, password only
      final controller = await connectedToCaps(source, device);

      await controller.beginEditing({'wifi'});
      await until(() => controller.prefillDone, 'prefill did not finish');
      controller.updateDraft(
        const WifiSection(
          ssid: 'Net',
          password: 'example-password',
          bssid: 'aa:bb:cc:dd:ee:ff',
        ),
      );
      await controller.submit();

      expect(controller.phase, SessionPhase.editingConfig);
      expect(
        controller.sectionProblems['wifi'],
        contains(
          predicate<FieldProblem>(
            (problem) =>
                problem.field == 'bssid' &&
                problem.code == FieldProblemCode.notDeclared,
          ),
        ),
      );
      expect(device.lastConfigSet, isNull);
    });

    test(
      'device rejection keeps drafts; editAgain returns to the form',
      () async {
        final source = FakeSource();
        final device = FakeCtDevice(rejectConfigSet: 'FIELD_NOT_SUPPORTED');
        final controller = await connectedToCaps(source, device);

        await controller.beginEditing({'wifi'});
        await until(() => controller.prefillDone, 'prefill did not finish');
        controller.updateDraft(
          const WifiSection(ssid: 'Office-2.4G', password: 'example-password'),
        );
        await controller.submit();

        expect(controller.phase, SessionPhase.operationError);
        // Problems are delivered through an async stream: wait for the event.
        await until(
          () => controller.lastProblem?.reason == 'field_not_supported',
          'rejection problem not delivered',
        );
        expect(
          controller.lastProblem!.message,
          contains('FIELD_NOT_SUPPORTED'),
        );

        controller.editAgain();
        expect(controller.phase, SessionPhase.editingConfig);
        final wifi = controller.drafts['wifi'] as WifiSection;
        expect(wifi.ssid, 'Office-2.4G'); // entries preserved
        expect(wifi.password, 'example-password');
      },
    );

    test(
      'network scan pages via cursor; picking fills the ssid draft',
      () async {
        final source = FakeSource();
        final device = FakeCtDevice();
        final controller = await connectedToCaps(source, device);

        await controller.beginEditing({'wifi'});
        await until(() => controller.prefillDone, 'prefill did not finish');

        await controller.scanNetworks('wifi');
        expect(
          controller.scanItems.map((network) => network.networkId).toList(),
          ['Office-2.4G', 'CT-HaLow'],
        );
        expect(controller.scanMore, isTrue);

        await controller.loadMoreNetworks();
        expect(controller.scanItems.last.networkId, 'Neighbor-5G');
        expect(controller.scanMore, isFalse);
        expect(device.lastScanRequest, {'section': 'wifi', 'cursor': 'page-2'});

        controller.pickNetwork(controller.scanItems.first);
        expect((controller.drafts['wifi'] as WifiSection).ssid, 'Office-2.4G');
      },
    );

    test('unsupported config.get degrades to empty prefill', () async {
      final source = FakeSource();
      final device = FakeCtDevice(supportsConfigGet: false);
      final controller = await connectedToCaps(source, device);

      await controller.beginEditing({'wifi'});
      await until(() => controller.prefillDone, 'prefill did not finish');
      expect(controller.drafts['wifi'], isA<WifiSection>());
      expect((controller.drafts['wifi'] as WifiSection).ssid, isEmpty);
    });

    test('ne301 shape: comm selector gated by declared networks', () async {
      final source = FakeSource();
      final device = FakeCtDevice(capsShape: 'ne301');
      final controller = await connectedToCaps(source, device);

      expect(controller.declaredNetworks, {'wifi', 'cellular', 'ethernet'});
      await controller.beginEditing({'comm', 'ethernet', 'webhook'});
      // Readonly ethernet is excluded from the editing round.
      expect(controller.editingSections, ['comm', 'webhook']);

      // halow is not a declared network section: client blocks the submit.
      controller.updateDraft(
        const CommSection(type: CommunicationMode.wifiHalow),
      );
      controller.updateDraft(
        const WebhookSection(
          enable: true,
          url: 'https://ops.example.com/hooks/camera',
        ),
      );
      await controller.submit();
      expect(controller.phase, SessionPhase.editingConfig);
      expect(
        controller.sectionProblems['comm'],
        contains(
          predicate<FieldProblem>(
            (problem) =>
                problem.field == 'type' &&
                problem.code == FieldProblemCode.invalidValue,
          ),
        ),
      );
      expect(device.lastConfigSet, isNull);

      // Back to a declared mode: both sections go through in one request.
      controller.updateDraft(const CommSection(type: CommunicationMode.cat1));
      await controller.submit();
      expect(controller.phase, SessionPhase.completed);
      expect(device.lastConfigSet!.keys.toSet(), {'comm', 'webhook'});
    });

    // ---- NE301 firmware shape (kNe301FirmwareCapsSections) ----

    const staticIp = EthernetSection(
      ipMode: 'static',
      ip: '192.168.50.20',
      gateway: '192.168.50.1',
      netmask: '255.255.255.0',
    );
    const staticIpWire = <String, Object?>{
      'ip_mode': 'static',
      'ip': '192.168.50.20',
      'gateway': '192.168.50.1',
      'netmask': '255.255.255.0',
    };

    test('ne301 firmware shape: what the client parses from it', () async {
      final source = FakeSource();
      final device = FakeCtDevice(capsShape: 'ne301-firmware');
      final controller = await connectedToCaps(source, device);
      final sections = controller.capabilities!.sections;

      // The firmware declares four networks and takes comm.type from them,
      // by their protocol names and nothing else.
      expect(controller.declaredNetworks, {
        'wifi',
        'cellular',
        'halow',
        'ethernet',
      });
      // Each comm option the client can offer is one of them, and none of
      // them lacks an option.
      expect({
        for (final mode in CommunicationMode.values) mode.wireName,
      }, controller.declaredNetworks);
      // The firmware sweeps Wi-Fi only and refuses a scan of any other
      // section.
      expect(
        {
          for (final section in sections)
            if (section.scannable) section.name,
        },
        {'wifi'},
      );
      // Its webhook node has no `header`.
      expect(
        sections.firstWhere((section) => section.name == 'webhook').fields,
        ['enable', 'url', 'secret'],
      );
    });

    test('ne301 firmware shape: DHCP sends the mode and no address', () async {
      final source = FakeSource();
      final device = FakeCtDevice(capsShape: 'ne301-firmware');
      final controller = await connectedToCaps(source, device);

      await controller.beginEditing({'ethernet'});
      await until(() => controller.prefillDone, 'prefill did not finish');
      // Nothing is stored for the Ethernet node: the default draft is DHCP.
      final draft = controller.drafts['ethernet'] as EthernetSection;
      expect(
        (draft.ipMode, draft.ip, draft.gateway, draft.netmask),
        ('dhcp', null, null, null),
      );

      controller.updateDraft(
        const EthernetSection(
          ipMode: 'dhcp',
          ip: '192.168.50.20',
          gateway: '192.168.50.1',
          netmask: '255.255.255.0',
        ),
      );
      await controller.submit();
      expect(controller.phase, SessionPhase.completed);
      // Addresses only travel with ip_mode=static.
      expect(device.lastConfigSet, {
        'ethernet': {'ip_mode': 'dhcp'},
      });
    });

    test(
      'ne301 firmware shape: static IP addresses reach the payload',
      () async {
        final source = FakeSource();
        final device = FakeCtDevice(capsShape: 'ne301-firmware');
        final controller = await connectedToCaps(source, device);

        await controller.beginEditing({'ethernet'});
        await until(() => controller.prefillDone, 'prefill did not finish');

        controller.updateDraft(staticIp);
        await controller.submit();
        expect(controller.phase, SessionPhase.completed);
        expect(device.lastConfigSet, {'ethernet': staticIpWire});
      },
    );

    test(
      'ne301 firmware shape: static without an address is blocked',
      () async {
        final source = FakeSource();
        final device = FakeCtDevice(capsShape: 'ne301-firmware');
        final controller = await connectedToCaps(source, device);

        await controller.beginEditing({'ethernet'});
        await until(() => controller.prefillDone, 'prefill did not finish');

        // Static mode needs all three addresses.
        controller.updateDraft(
          const EthernetSection(ipMode: 'static', ip: '192.168.50.20'),
        );
        await controller.submit();
        expect(controller.phase, SessionPhase.editingConfig);
        for (final field in ['gateway', 'netmask']) {
          expect(
            controller.sectionProblems['ethernet'],
            contains(
              predicate<FieldProblem>(
                (problem) =>
                    problem.field == field &&
                    problem.code == FieldProblemCode.required,
              ),
            ),
          );
        }
        expect(device.lastConfigSet, isNull);

        // A malformed address is refused as well.
        controller.updateDraft(
          const EthernetSection(
            ipMode: 'static',
            ip: '192.168.50.300',
            gateway: '192.168.50.1',
            netmask: '255.255.255.0',
          ),
        );
        await controller.submit();
        expect(controller.phase, SessionPhase.editingConfig);
        expect(
          controller.sectionProblems['ethernet'],
          contains(
            predicate<FieldProblem>(
              (problem) =>
                  problem.field == 'ip' &&
                  problem.code == FieldProblemCode.invalidFormat,
            ),
          ),
        );
        expect(device.lastConfigSet, isNull);

        // Complete and well-formed: the request goes out.
        controller.updateDraft(staticIp);
        await controller.submit();
        expect(controller.phase, SessionPhase.completed);
        expect(device.lastConfigSet, {'ethernet': staticIpWire});
      },
    );

    test(
      'ne301 firmware shape: ethernet form prefills the stored settings',
      () async {
        final source = FakeSource();
        // What the firmware's config.get answers after a static address was
        // delivered.
        final device = FakeCtDevice(
          capsShape: 'ne301-firmware',
          storedConfig: {'ethernet': staticIpWire},
        );
        final controller = await connectedToCaps(source, device);

        await controller.beginEditing({'ethernet'});
        await until(() => controller.prefillDone, 'prefill did not finish');
        final draft = controller.drafts['ethernet'] as EthernetSection;
        expect(
          (draft.ipMode, draft.ip, draft.gateway, draft.netmask),
          ('static', '192.168.50.20', '192.168.50.1', '255.255.255.0'),
        );

        // Submitted untouched, the read-back goes back the way it came.
        await controller.submit();
        expect(controller.phase, SessionPhase.completed);
        expect(device.lastConfigSet, {'ethernet': staticIpWire});
      },
    );

    test('ne301 firmware shape: a DHCP read-back sends no address', () async {
      final source = FakeSource();
      // The firmware lists no address fields while it is on DHCP.
      final device = FakeCtDevice(
        capsShape: 'ne301-firmware',
        storedConfig: {
          'ethernet': {'ip_mode': 'dhcp'},
        },
      );
      final controller = await connectedToCaps(source, device);

      await controller.beginEditing({'ethernet'});
      await until(() => controller.prefillDone, 'prefill did not finish');
      final draft = controller.drafts['ethernet'] as EthernetSection;
      expect(
        (draft.ipMode, draft.ip, draft.gateway, draft.netmask),
        ('dhcp', null, null, null),
      );

      await controller.submit();
      expect(controller.phase, SessionPhase.completed);
      expect(device.lastConfigSet, {
        'ethernet': {'ip_mode': 'dhcp'},
      });
    });

    test(
      'ne301 firmware shape: a bad address in the read-back is blocked',
      () async {
        final source = FakeSource();
        // A read-back is device output: what it carries into the form is
        // checked again when the form is submitted.
        final device = FakeCtDevice(
          capsShape: 'ne301-firmware',
          storedConfig: {
            'ethernet': {
              'ip_mode': 'static',
              'ip': '192.168.50.300',
              'gateway': '192.168.50.1',
              'netmask': '255.255.255.0',
            },
          },
        );
        final controller = await connectedToCaps(source, device);

        await controller.beginEditing({'ethernet'});
        await until(() => controller.prefillDone, 'prefill did not finish');

        await controller.submit();
        expect(controller.phase, SessionPhase.editingConfig);
        expect(
          controller.sectionProblems['ethernet'],
          contains(
            predicate<FieldProblem>(
              (problem) =>
                  problem.field == 'ip' &&
                  problem.code == FieldProblemCode.invalidFormat,
            ),
          ),
        );
        expect(device.lastConfigSet, isNull);
      },
    );

    test('ne301 firmware shape: one request carries the sections', () async {
      final source = FakeSource();
      final device = FakeCtDevice(capsShape: 'ne301-firmware');
      final controller = await connectedToCaps(source, device);

      await controller.beginEditing({'wifi', 'ethernet', 'comm', 'webhook'});
      await until(() => controller.prefillDone, 'prefill did not finish');

      controller.updateDraft(
        const WifiSection(ssid: 'Cafe-Guest', password: ''),
      );
      controller.updateDraft(staticIp);
      controller.updateDraft(
        const CommSection(type: CommunicationMode.ethernet),
      );
      controller.updateDraft(
        const WebhookSection(
          enable: true,
          url: 'https://ops.example.com/hooks/camera',
          header: 'X-Trace: 1',
        ),
      );
      await controller.submit();
      // The firmware's webhook node has no `header`: the client keeps a
      // field it did not declare from going out.
      expect(controller.phase, SessionPhase.editingConfig);
      expect(
        controller.sectionProblems['webhook'],
        contains(
          predicate<FieldProblem>(
            (problem) =>
                problem.field == 'header' &&
                problem.code == FieldProblemCode.notDeclared,
          ),
        ),
      );
      expect(device.lastConfigSet, isNull);

      controller.updateDraft(
        const WebhookSection(
          enable: true,
          url: 'https://ops.example.com/hooks/camera',
        ),
      );
      await controller.submit();

      expect(controller.phase, SessionPhase.completed);
      // Declared fields only, the way the firmware stores them: an open
      // network sends no password.
      expect(device.lastConfigSet, {
        'wifi': {'ssid': 'Cafe-Guest'},
        'ethernet': staticIpWire,
        'comm': {'type': 'ethernet'},
        'webhook': {
          'enable': true,
          'url': 'https://ops.example.com/hooks/camera',
        },
      });
    });

    // ---- §13.3 / §13.4 acceptance cases ----

    test('§13.3 Wi-Fi: open network omits the password field', () async {
      final source = FakeSource();
      final device = FakeCtDevice();
      final controller = await connectedToCaps(source, device);

      await controller.beginEditing({'wifi'});
      await until(() => controller.prefillDone, 'prefill did not finish');
      // A hidden SSID is typed manually through the same field.
      controller.updateDraft(
        const WifiSection(ssid: 'Cafe-Guest', password: ''),
      );
      await controller.submit();

      expect(controller.phase, SessionPhase.completed);
      // Empty password = open network: the field never reaches the wire.
      expect(device.lastConfigSet!['wifi'], {'ssid': 'Cafe-Guest'});
    });

    test(
      '§13.3 CAT1: manual apn/pin/auth submit; malformed pin blocked',
      () async {
        final source = FakeSource();
        final device =
            FakeCtDevice(); // ne101 cellular: apn/username/password/pin/auth
        final controller = await connectedToCaps(source, device);

        await controller.beginEditing({'cellular'});
        await until(() => controller.prefillDone, 'prefill did not finish');
        controller.updateDraft(
          const CellularSection(apn: 'cmiot.iot', pin: '12', auth: 'pap'),
        );
        await controller.submit();
        expect(controller.phase, SessionPhase.editingConfig);
        expect(
          controller.sectionProblems['cellular'],
          contains(
            predicate<FieldProblem>(
              (problem) =>
                  problem.field == 'pin' &&
                  problem.code == FieldProblemCode.invalidFormat,
            ),
          ),
        );
        expect(device.lastConfigSet, isNull);

        controller.updateDraft(
          const CellularSection(apn: 'cmiot.iot', pin: '1234', auth: 'pap'),
        );
        await controller.submit();
        expect(controller.phase, SessionPhase.completed);
        expect(device.lastConfigSet!['cellular'], {
          'apn': 'cmiot.iot',
          'pin': '1234',
          'auth': 'pap',
        });
      },
    );

    test(
      '§13.3 CAT1: preconfigured SIM (fields=[]) submits an empty section',
      () async {
        final source = FakeSource();
        final device = FakeCtDevice(capsShape: 'halow');
        final controller = await connectedToCaps(source, device);

        await controller.beginEditing({'cellular'});
        await until(() => controller.prefillDone, 'prefill did not finish');
        await controller.submit();

        expect(controller.phase, SessionPhase.completed);
        // {} confirms "use SIM defaults" without any field on the wire.
        expect(device.lastConfigSet!['cellular'], isEmpty);
      },
    );

    test('§13.3 HaLow: scan pick fills ssid and country', () async {
      final source = FakeSource();
      final device = FakeCtDevice(capsShape: 'halow');
      final controller = await connectedToCaps(source, device);

      await controller.beginEditing({'halow'});
      await until(() => controller.prefillDone, 'prefill did not finish');
      await controller.scanNetworks('halow');
      controller.pickNetwork(
        controller.scanItems.firstWhere(
          (network) => network.networkId == 'CT-HaLow',
        ),
      );
      final draft = controller.drafts['halow'] as HalowSection;
      expect(draft.ssid, 'CT-HaLow');
      expect(draft.country, 'CN'); // extension field applied (declared)

      await controller.submit();
      expect(controller.phase, SessionPhase.completed);
      expect(device.lastConfigSet!['halow'], {
        'ssid': 'CT-HaLow',
        'country': 'CN',
      });
    });

    test('§13.4 service-only submit works without an active network', () async {
      final source = FakeSource();
      final device = FakeCtDevice();
      final controller = await connectedToCaps(source, device);

      expect(controller.capabilities!.currentNetwork, isNull);
      await controller.beginEditing({'mqtt'});
      await until(() => controller.prefillDone, 'prefill did not finish');
      controller.updateDraft(
        const MqttSection(enable: true, host: 'mqtt.example.com', port: 1883),
      );
      await controller.submit();

      expect(controller.phase, SessionPhase.completed);
      expect(device.lastConfigSet!.keys, ['mqtt']);
    });

    test(
      '§13.4 undeclared service section is excluded from the round',
      () async {
        final source = FakeSource();
        final device = FakeCtDevice(); // ne101 declares no webhook section
        final controller = await connectedToCaps(source, device);

        await controller.beginEditing({'wifi', 'webhook'});
        expect(controller.editingSections, ['wifi']);
      },
    );
  });

  group('link loss (v7c)', () {
    test(
      'drop during editing keeps the round; reconnect resumes in place',
      () async {
        final source = FakeSource();
        final device = FakeCtDevice();
        final link = StreamController<bool>.broadcast();
        addTearDown(link.close);
        final controller = await connectedToCaps(
          source,
          device,
          linkEvents: (_) => link.stream,
        );

        await controller.openSection('wifi');
        controller.updateDraft(
          const WifiSection(ssid: 'Home-2.4G', password: 'example-password'),
        );

        link.add(false);
        await until(
          () => controller.phase == SessionPhase.linkLost,
          'drop did not fire',
        );
        expect(controller.linkLostDuringDelivery, isFalse);
        expect(controller.editingSections, ['wifi']);
        expect((controller.drafts['wifi'] as WifiSection).ssid, 'Home-2.4G');

        await controller.reconnectLink();
        expect(controller.phase, SessionPhase.editingConfig);
        expect(controller.linkReconnectFailed, isFalse);
        expect((controller.drafts['wifi'] as WifiSection).ssid, 'Home-2.4G');

        // Idempotent redelivery: submit succeeds on the restored session.
        await controller.submit();
        expect(controller.phase, SessionPhase.completed);
        expect(device.lastConfigSet!.keys, ['wifi']);
      },
    );

    test('reconnect failure stays on linkLost with the retry note', () async {
      final source = FakeSource();
      final device = FakeCtDevice();
      final link = StreamController<bool>.broadcast();
      addTearDown(link.close);
      var connects = 0;
      final controller = await connectedToCaps(
        source,
        device,
        connect: (_, __) async {
          connects++;
          // Only the FIRST reconnect attempt fails; the retry connects.
          if (connects == 2) throw Exception('device asleep');
          return device;
        },
        linkEvents: (_) => link.stream,
      );

      await controller.openSection('wifi');
      link.add(false);
      await until(
        () => controller.phase == SessionPhase.linkLost,
        'drop did not fire',
      );

      await controller.reconnectLink();
      expect(controller.phase, SessionPhase.linkLost); // not restored
      expect(controller.linkReconnectFailed, isTrue);

      // Third connect succeeds -> editing restored (retry note cleared).
      await controller.reconnectLink();
      expect(controller.phase, SessionPhase.editingConfig);
      expect(controller.linkReconnectFailed, isFalse);
    });

    test(
      'drop during delivering discards the late result (idempotent redo)',
      () async {
        final source = FakeSource();
        final device = GatedFakeCtDevice();
        final link = StreamController<bool>.broadcast();
        addTearDown(link.close);
        final controller = await connectedToCaps(
          source,
          device,
          linkEvents: (_) => link.stream,
        );

        await controller.openSection('wifi');
        controller.updateDraft(
          const WifiSection(ssid: 'Home-2.4G', password: 'example-password'),
        );
        device.armGate(); // hold config.set in flight
        unawaited(controller.submit());
        await until(
          () => controller.phase == SessionPhase.delivering,
          'submit did not reach delivering',
        );

        link.add(false);
        await until(
          () => controller.phase == SessionPhase.linkLost,
          'drop did not fire',
        );
        expect(controller.linkLostDuringDelivery, isTrue);

        // Release the held first frame: close already aborted the remaining
        // fragments, so the device never sees a complete packet — exactly the
        // idempotent-redo scenario; the late result is discarded by the phase
        // guard and the UI stays on the modal.
        device.openGate();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(controller.phase, SessionPhase.linkLost);
        expect(controller.deliveryResult, isNull);
        expect(device.lastConfigSet, isNull);
      },
    );

    test(
      'rescan from linkLost clears the round and returns to scanning',
      () async {
        final source = FakeSource();
        final device = FakeCtDevice();
        final link = StreamController<bool>.broadcast();
        addTearDown(link.close);
        final controller = await connectedToCaps(
          source,
          device,
          linkEvents: (_) => link.stream,
        );

        await controller.openSection('wifi');
        link.add(false);
        await until(
          () => controller.phase == SessionPhase.linkLost,
          'drop did not fire',
        );

        await controller.rescan();
        expect(controller.phase, SessionPhase.scanning);
        expect(controller.editingSections, isEmpty);
        expect(controller.drafts, isEmpty);
      },
    );
  });

  group('ct-probe solicitation (CT-Disc v1.2.0 §3.3)', () {
    test('each scan window re-fires the channel probe', () async {
      final source = ProbingFakeSource();
      final controller = makeController(source);
      addTearDown(controller.dispose);
      addTearDown(source.close);

      await controller.runSelfCheck();
      await until(
        () => source.startCount == 1,
        'selfcheck did not start scan',
      );
      // First window: the solicitation rides up with the source.
      await until(() => source.probeCount == 1, 'scan window did not probe');

      // Land in results, then rescan: the fresh window re-solicits even
      // though start() is idempotent by now (source never stopped).
      source.emit(sampleCandidate());
      await until(
        () => controller.phase == SessionPhase.resultsAvailable,
        'candidate did not move phase',
      );
      await controller.rescan();
      await until(
        () => source.startCount == 2,
        'rescan did not restart the scan source',
      );
      await until(() => source.probeCount == 2, 'rescan did not re-probe');
    });
  });

  group('ct-disc NIC picker (§13.1)', () {
    test('setCtDiscIncludeVirtualNics rebinds the wired ct-disc child',
        () async {
      // A fresh socket per factory call: RawDatagramSocket is a
      // single-subscription stream, so re-serving the first socket after
      // the rebind's stop() would fail the second listen() and clear
      // joinedNics — the same trap a production restart must avoid.
      final enumerationFlags = <bool>[];
      final ctSource = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async {
          enumerationFlags.add(includeVirtual);
          return [
            NicEndpoint(
              interfaceName: includeVirtual ? 'Tailscale' : 'Ethernet',
              address: InternetAddress.loopbackIPv4,
              nicClass: includeVirtual
                  ? NicClass.virtualOrVpn
                  : NicClass.physical,
            ),
          ];
        },
        socketFactory: (names) =>
            RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0),
      );
      final controller = ProvisioningController(
        environmentProbe: readyProbe(),
        discoverySource: CompositeDiscoverySource([ctSource]),
        establishPairing: (_) async {},
        connectChannel: (_, __) async => FakeCtDevice(),
        linkEvents: (_) => const Stream<bool>.empty(),
        selfCheckHold: Duration.zero,
      );
      addTearDown(controller.dispose);
      addTearDown(ctSource.stop);

      await controller.runSelfCheck();
      await until(
        () => controller.ctDiscNicLabels.isNotEmpty,
        'scan did not bind the ct-disc channel',
      );
      expect(controller.ctDiscNicLabels, ['Ethernet (127.0.0.1)']);
      expect(controller.ctDiscIncludesVirtualNics, isFalse);

      // Picker action: the channel re-enumerates with the wider pool and
      // the label list mirrors the new join set (virtual NIC visible).
      await controller.setCtDiscIncludeVirtualNics(true);
      expect(enumerationFlags, [false, true]);
      expect(controller.ctDiscIncludesVirtualNics, isTrue);
      expect(controller.ctDiscNicLabels, ['Tailscale (127.0.0.1)']);
    });

    test('picker API is a no-op without a wired ct-disc source', () async {
      final source = FakeSource();
      final controller = makeController(source);
      addTearDown(controller.dispose);
      addTearDown(source.close);

      expect(controller.ctDiscIncludesVirtualNics, isNull);
      await controller.setCtDiscIncludeVirtualNics(true); // must not throw
      expect(controller.ctDiscNicLabels, isEmpty);
    });
  });

  group('M5 three-channel scan', () {
    test(
      'AP-only rows join the softAP chain; CT-Disc-only rows fail stable',
      () async {
        final source = FakeSource();
        var connectCalls = 0;
        final joiner = FakeApJoiner();
        final transport = FakeApTransport();
        final controller = ProvisioningController(
          environmentProbe: readyProbe(),
          discoverySource: source,
          establishPairing: (_) async {},
          connectChannel: (_, __) async {
            connectCalls++;
            return FakeCtDevice();
          },
          linkEvents: (_) => const Stream<bool>.empty(),
          apJoiner: joiner,
          apTransportFactory: (_) => transport,
          selfCheckHold: Duration.zero,
        );
        addTearDown(controller.dispose);
        addTearDown(source.close);

        await controller.runSelfCheck();
        await until(
          () => source.startCount == 1,
          'selfcheck did not start scan',
        );
        // Same device seen through the AP channel only: the row now carries
        // the softAP join chain (M5) — wlanapi join, HTTP transport, and the
        // GATT face stays untouched.
        source.emit(
          sampleCandidate(
            candidateId: 'ap:CT-AP-BBC6DC',
            modelHint: 'NE101-P',
          ).copyWith(channels: const {DiscoveryChannel.accessPoint}),
        );
        await until(
          () => controller.candidates.isNotEmpty,
          'AP candidate never arrived',
        );
        expect(controller.phase, SessionPhase.resultsAvailable);

        await controller.selectCandidate(controller.candidates.single);
        await until(
          () => controller.phase == SessionPhase.choosingSections,
          'softAP chain did not reach capabilities',
        );
        expect(joiner.joins, ['CT-AP-BBC6DC']);
        // NE101-P hint: join probe and HTTP target both on 192.168.1.1.
        expect(joiner.gatewayHosts, ['192.168.1.1']);
        expect(connectCalls, 0);

        // Ending the round releases the link and restores the pre-join Wi-Fi.
        await controller.rescan();
        expect(controller.phase, SessionPhase.scanning);
        expect(joiner.restores, isNotEmpty);
        await until(
          () => source.startCount == 2,
          'rescan did not restart the scan source',
        );

        // CT-Disc-only sighting (own MAC suffix so the registry keeps it a
        // separate row): visible, but no connect chain — the NE301 Web API
        // face is future work, so it fails with a stable reason.
        source.emit(
          DiscoveryCandidate(
            candidateId: 'ctdisc:CCDDEE@Ethernet',
            macSuffix: 'CCDDEE',
            channels: const {DiscoveryChannel.ctDisc},
            provisionable: true,
            busy: false,
            lastSeen: DateTime.now(),
          ),
        );
        await until(
          () => controller.candidates.isNotEmpty,
          'ctdisc candidate never arrived',
        );
        await controller.selectCandidate(controller.candidates.single);
        await until(
          () => controller.phase == SessionPhase.connectionError,
          'guard did not fail the connect chain',
        );
        expect(controller.lastProblem?.reason, 'channel_unsupported');
        expect(connectCalls, 0);
        expect(joiner.joins, ['CT-AP-BBC6DC']); // no extra join attempt

        // The row is still there after the failure (back to the list).
        controller.switchCandidate();
        expect(controller.phase, SessionPhase.resultsAvailable);
        expect(controller.candidates.single.macSuffix, isNotNull);
      },
    );

    test(
      'NE301 AP rows target the NE301 softAP address (192.168.10.10)',
      () async {
        final source = FakeSource();
        final joiner = FakeApJoiner();
        final transport = FakeApTransport();
        final endpoints = <Uri>[];
        final controller = ProvisioningController(
          environmentProbe: readyProbe(),
          discoverySource: source,
          establishPairing: (_) async {},
          connectChannel: (_, __) async => FakeCtDevice(),
          linkEvents: (_) => const Stream<bool>.empty(),
          apJoiner: joiner,
          apTransportFactory: (endpoint) {
            endpoints.add(endpoint);
            return transport;
          },
          selfCheckHold: Duration.zero,
        );
        addTearDown(controller.dispose);
        addTearDown(source.close);

        await controller.runSelfCheck();
        await until(
          () => source.startCount == 1,
          'selfcheck did not start scan',
        );
        // Bench case that motivated the per-model table: the office NE301s
        // never answer on the NE101 address (192.168.1.1) — their softAP
        // sits on 192.168.10.10.
        source.emit(
          sampleCandidate(
            candidateId: 'ap:NE301_2A3539',
            macSuffix: '2A3539',
            modelHint: 'NE301',
          ).copyWith(channels: const {DiscoveryChannel.accessPoint}),
        );
        await until(
          () => controller.candidates.isNotEmpty,
          'AP candidate never arrived',
        );

        await controller.selectCandidate(controller.candidates.single);
        await until(
          () => controller.phase == SessionPhase.choosingSections,
          'softAP chain did not reach capabilities',
        );
        expect(joiner.gatewayHosts, ['192.168.10.10']);
        expect(endpoints.single.toString(),
            'http://192.168.10.10/api/v1/ctprov');

        await controller.rescan();
        await until(
          () => source.startCount == 2,
          'rescan did not restart the scan source',
        );
      },
    );

    test('merged BLE+AP candidate connects over the BLE chain', () async {
      final source = FakeSource();
      final device = FakeCtDevice();
      final connectIds = <String>[];
      final controller = ProvisioningController(
        environmentProbe: readyProbe(),
        discoverySource: source,
        establishPairing: (_) async {},
        connectChannel: (deviceId, _) async {
          connectIds.add(deviceId);
          return device;
        },
        linkEvents: (_) => const Stream<bool>.empty(),
        selfCheckHold: Duration.zero,
      );
      addTearDown(controller.dispose);
      addTearDown(source.close);
      addTearDown(device.close);

      await controller.runSelfCheck();
      await until(() => source.startCount == 1, 'selfcheck did not start scan');
      // Cross-channel merge: the AP sighting arrives first, then BLE — the
      // registry keeps one row carrying both channels; the merged row's id
      // is the AP one, but the GATT chain must receive the BLE platform id.
      source.emit(
        sampleCandidate(
          candidateId: 'ap:CT-AP-A1B2C3',
          modelHint: 'NE101-P',
        ).copyWith(channels: const {DiscoveryChannel.accessPoint}),
      );
      source.emit(
        sampleCandidate(candidateId: 'ble-1').copyWith(
          channels: const {DiscoveryChannel.ble, DiscoveryChannel.accessPoint},
        ),
      );
      await until(
        () => controller.candidates.isNotEmpty,
        'candidates never arrived',
      );
      expect(controller.candidates.single.candidateId, 'ap:CT-AP-A1B2C3');
      expect(
        controller.candidates.single.channels,
        containsAll(<DiscoveryChannel>{
          DiscoveryChannel.ble,
          DiscoveryChannel.accessPoint,
        }),
      );

      await controller.selectCandidate(controller.candidates.single);
      await until(
        () => controller.phase == SessionPhase.choosingSections,
        'merged candidate did not connect',
      );
      expect(connectIds, ['ble-1']);
    });
  });

  // macOS AP scans report what keeps them from seeing networks (the
  // location prompt, a denial). The sweep tick compares that blocker with
  // the last one seen and refreshes the environment report on a change, so
  // the channel strip never claims an available AP channel while gated.
  group('macOS AP scan blocker', () {
    ProvisioningController buildWithBlocker(
      FakeSource source, {
      required MacApScanBlocker? Function() macApBlocker,
      required MacLocationStatus Function() location,
      required Future<CtEnvironmentReport> Function() probeBle,
    }) =>
        ProvisioningController(
          environmentProbe: DesktopEnvironmentProbe(
            probeBle: probeBle,
            enumerateAdapters: () async =>
                '[{"Name":"Wi-Fi","Status":"Up",'
                '"PhysicalMediaType":"Native 802.11"}]',
            locationStatus: () async => location(),
            nicEnumerator: ({bool includeVirtual = false}) async => [],
          ),
          discoverySource: source,
          establishPairing: (_) async {},
          connectChannel: (_, __) async => FakeCtDevice(),
          linkEvents: (_) => const Stream<bool>.empty(),
          macApBlocker: macApBlocker,
          selfCheckHold: Duration.zero,
          sweepInterval: const Duration(milliseconds: 20),
        );

    test('a new blocker refreshes the report without leaving scanning',
        () async {
      // Arrange: the self-check lands in scanning with the location gate
      // not asked yet, so the report calls the AP channel ready.
      final source = FakeSource();
      var probes = 0;
      MacApScanBlocker? blocker;
      var location = MacLocationStatus.notRequested;
      final controller = buildWithBlocker(
        source,
        macApBlocker: () => blocker,
        location: () => location,
        probeBle: () async {
          probes++;
          return const CtEnvironmentReport(
            readiness: CtBleReadiness.ready,
            detail: 'fake ready',
          );
        },
      );
      addTearDown(controller.dispose);
      addTearDown(source.close);
      await controller.runSelfCheck();
      await until(
        () => controller.phase == SessionPhase.scanning,
        'selfcheck did not enter scanning',
      );
      final first = probes;
      ChannelReadiness? ap() =>
          controller.environmentReport?.channel(DiscoveryChannel.accessPoint);
      expect(ap()?.reason, 'ready');

      // Act: the first AP poll requests the location prompt.
      blocker = MacApScanBlocker.locationPending;
      location = MacLocationStatus.pending;
      await until(
        () => ap()?.reason == kLocationPendingReason,
        'report did not pick up the AP blocker',
      );

      // Assert
      expect(ap()?.capability, ChannelCapability.limited);
      expect(probes, first + 1);
      expect(controller.phase, SessionPhase.scanning);
      expect(source.startCount, 1);

      // The user answers the prompt: the poll gets through again.
      blocker = null;
      location = MacLocationStatus.authorized;
      await until(
        () => ap()?.reason == 'ready',
        'report did not recover after the blocker cleared',
      );
      expect(controller.phase, SessionPhase.scanning);
      expect(source.startCount, 1);
    });

    test('a change landing during a refresh is read by a follow-up one',
        () async {
      // Arrange: a refresh whose BLE leg waits on `hold`.
      final source = FakeSource();
      var probes = 0;
      MacApScanBlocker? blocker;
      var location = MacLocationStatus.notRequested;
      var hold = Completer<void>()..complete();
      final controller = buildWithBlocker(
        source,
        macApBlocker: () => blocker,
        location: () => location,
        probeBle: () async {
          probes++;
          await hold.future;
          return const CtEnvironmentReport(
            readiness: CtBleReadiness.ready,
            detail: 'fake ready',
          );
        },
      );
      addTearDown(controller.dispose);
      addTearDown(source.close);
      await controller.runSelfCheck();
      await until(
        () => controller.phase == SessionPhase.scanning,
        'selfcheck did not enter scanning',
      );
      expect(probes, 1);

      // Act: a refresh starts and hangs after reading the pending state…
      hold = Completer<void>();
      blocker = MacApScanBlocker.locationPending;
      location = MacLocationStatus.pending;
      await until(() => probes == 2, 'refresh did not start');

      // …and the blocker changes again while that refresh is in flight.
      blocker = null;
      location = MacLocationStatus.authorized;
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(probes, 2);

      // Assert: once the hung refresh settles, a follow-up one reads the
      // new state instead of leaving the report on the stale verdict.
      hold.complete();
      await until(() => probes == 3, 'no follow-up refresh');
      await until(
        () => controller.environmentReport
            ?.channel(DiscoveryChannel.accessPoint)
            ?.reason ==
        'ready',
        'report stayed on the stale verdict',
      );
    });

    test('an unchanged blocker does not re-run the probe', () async {
      // Arrange
      final source = FakeSource();
      var probes = 0;
      final controller = buildWithBlocker(
        source,
        macApBlocker: () => MacApScanBlocker.locationDenied,
        location: () => MacLocationStatus.denied,
        probeBle: () async {
          probes++;
          return const CtEnvironmentReport(
            readiness: CtBleReadiness.ready,
            detail: 'fake ready',
          );
        },
      );
      addTearDown(controller.dispose);
      addTearDown(source.close);
      await controller.runSelfCheck();
      await until(
        () => probes == 2,
        'sweep did not refresh once for the new blocker',
      );

      // Act: plenty of further sweep ticks
      await Future<void>.delayed(const Duration(milliseconds: 120));

      // Assert
      expect(probes, 2);
    });
  });

  group('P1 async hygiene', () {
    test('late config.get prefill preserves operator-edited fields', () async {
      final gate = Completer<void>();
      final source = FakeSource();
      final device = FakeCtDevice(
        storedConfig: const {
          'mqtt': {'enable': true, 'host': 'stale.example.com', 'port': 8883},
        },
        configGetGate: gate,
      );
      final controller = await connectedToCaps(source, device);

      await controller.beginEditing({'mqtt'});
      // Operator edits host before config.get returns.
      controller.updateDraft(
        const MqttSection(enable: false, host: 'typed.example.com', port: 1883),
      );
      expect(controller.prefillDone, isFalse);

      // Now config.get arrives: host stays what the user typed, while
      // untouched fields (enable, port) still prefill from the device.
      gate.complete();
      await until(() => controller.prefillDone, 'prefill did not complete');

      final mqtt = controller.drafts['mqtt'] as MqttSection;
      expect(mqtt.host, 'typed.example.com');
      expect(mqtt.enable, isTrue);
      expect(mqtt.port, 8883);
    });

    test('dispose stops active discovery sources cleanly', () async {
      final source = FakeSource();
      addTearDown(source.close);
      final controller = ProvisioningController(
        environmentProbe: readyProbe(),
        discoverySource: source,
        establishPairing: (_) async {},
        connectChannel: (_, __) async => FakeCtDevice(),
        selfCheckHold: Duration.zero,
      );
      await controller.runSelfCheck();
      await until(
        () => controller.phase == SessionPhase.scanning && source.startCount > 0,
        'did not enter scanning',
      );
      final stopsBefore = source.stopCount;

      controller.dispose();
      await Future<void>.delayed(Duration.zero);

      expect(source.stopCount, greaterThan(stopsBefore));
    });
  });

  group('cross-device adaptation', () {
    test('multi-channel merged candidate honors explicit SoftAP web selection and retry',
        () async {
      final source = FakeSource();
      final joiner = FakeApJoiner()
        ..joinError = const ApJoinException(kJoinTimeout, 'transient');
      final openedUrls = <Uri>[];
      var bleConnectCalls = 0;
      final controller = ProvisioningController(
        environmentProbe: readyProbe(),
        discoverySource: source,
        establishPairing: (_) async {},
        connectChannel: (_, __) async {
          bleConnectCalls++;
          return FakeCtDevice();
        },
        apJoiner: joiner,
        webPageOpener: (url) async {
          openedUrls.add(url);
          return true;
        },
        selfCheckHold: Duration.zero,
      );
      addTearDown(controller.dispose);
      addTearDown(source.close);

      await controller.runSelfCheck();
      await until(() => controller.phase == SessionPhase.scanning);
      source.emit(
        sampleCandidate(
          candidateId: 'ble:ne302-1',
          macSuffix: 'AABBCC',
          modelHint: 'NE302',
        ),
      );
      source.emit(
        DiscoveryCandidate(
          candidateId: 'ap:NE302_AABBCC',
          macSuffix: 'AABBCC',
          modelHint: 'NE302',
          apSsid: 'NE302_AABBCC',
          channels: const {DiscoveryChannel.accessPoint},
          provisionable: true,
          busy: false,
          lastSeen: DateTime.now(),
        ),
      );
      await until(
        () =>
            controller.candidates.length == 1 &&
            controller.candidates.single.channels.length == 2,
      );

      // Select SoftAP web mode on a candidate that also carries BLE.
      await controller.selectCandidate(
        controller.candidates.single,
        viaWeb: true,
        channel: DiscoveryChannel.accessPoint,
      );
      expect(controller.phase, SessionPhase.connectionError);
      expect(bleConnectCalls, 0);
      expect(joiner.joins, ['NE302_AABBCC']);

      // Retry preserves SoftAP web mode instead of falling back to BLE.
      joiner.joinError = null;
      await controller.retryConnect();
      expect(controller.phase, SessionPhase.webBrowsing);
      expect(bleConnectCalls, 0);
      expect(joiner.joins, ['NE302_AABBCC', 'NE302_AABBCC']);
      expect(openedUrls, [Uri.parse('http://192.168.10.10/')]);
    });

    test('configureCtDiscNetwork sends request and solicits follow-up probe',
        () async {
      final source = ProbingFakeSource();
      final sent = <CtSetNetworkRequest>[];
      final controller = ProvisioningController(
        environmentProbe: readyProbe(),
        discoverySource: source,
        establishPairing: (_) async {},
        connectChannel: (_, __) async => FakeCtDevice(),
        ctDiscSetNetwork: (request) async {
          sent.add(request);
          return 1;
        },
        selfCheckHold: Duration.zero,
      );
      addTearDown(controller.dispose);
      addTearDown(source.close);

      await controller.runSelfCheck();
      await until(
        () => controller.phase == SessionPhase.scanning && source.probeCount >= 1,
      );
      final probesBefore = source.probeCount;

      const req = CtSetNetworkRequest(
        serialNumber: 'CT503-001',
        macAddress: 'aa:bb:cc:dd:ee:ff',
        mode: CtNetworkMode.dhcp,
      );
      final count = await controller.configureCtDiscNetwork(req);
      expect(count, 1);
      expect(sent, [req]);
      expect(source.probeCount, probesBefore + 1);
    });

    test(
        'notifies listeners after async start() completes and updates live when CT-Disc recovers from join failure',
        () async {
      final startGate = Completer<void>();
      var allowJoin = false;
      final loopbackSocket = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final ctDisc = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async {
          if (!startGate.isCompleted) await startGate.future;
          return [
            NicEndpoint(
              interfaceName: 'en7',
              address: InternetAddress('169.254.10.20'),
              nicClass: NicClass.physical,
            ),
          ];
        },
        socketFactory: (_) async => loopbackSocket,
        multicastJoiner: (_, __, ___) {
          if (!allowJoin) {
            throw const SocketException(
              'No route to host',
              osError: OSError('No route to host', 65),
            );
          }
        },
        probeSender: (_, __) async {},
        reconcileInterval: Duration.zero,
      );
      final ble = FakeSource(channel: DiscoveryChannel.ble);
      final controller = ProvisioningController(
        environmentProbe: readyProbe(),
        discoverySource: CompositeDiscoverySource([ble, ctDisc]),
        establishPairing: (_) async {},
        connectChannel: (_, __) async => FakeCtDevice(),
        selfCheckHold: Duration.zero,
      );
      addTearDown(controller.dispose);
      addTearDown(ble.close);

      var notificationsAfterScan = 0;
      controller.addListener(() {
        if (controller.phase == SessionPhase.scanning) {
          notificationsAfterScan++;
        }
      });

      await controller.runSelfCheck();
      await until(() => controller.phase == SessionPhase.scanning);
      expect(controller.ctDiscJoinBlocked, isFalse);

      final beforeStartDone = notificationsAfterScan;
      startGate.complete();
      await until(
        () =>
            controller.ctDiscJoinBlocked &&
            notificationsAfterScan > beforeStartDone,
        'controller should notify once async start() finishes with joinErrors',
      );
      expect(controller.ctDiscJoinErrors.keys, ['en7']);
      expect(controller.ctDiscNicLabels, isEmpty);
      expect(controller.ctDiscHasError, isTrue);

      // Permission granted mid-scan -> reconciliation joins en7 and notifies UI.
      final beforeRecovery = notificationsAfterScan;
      allowJoin = true;
      await ctDisc.reconcileNics();

      expect(controller.ctDiscJoinBlocked, isFalse);
      expect(controller.ctDiscJoinErrors, isEmpty);
      expect(controller.ctDiscHasError, isFalse);
      expect(controller.ctDiscNicLabels, ['en7 (169.254.10.20)']);
      expect(notificationsAfterScan, greaterThan(beforeRecovery));
    });

    test('surfaces CT-Disc bind failure from CompositeDiscoverySource.startErrors',
        () async {
      final ble = FakeSource(channel: DiscoveryChannel.ble);
      final ctDisc = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async => [],
        socketFactory: (_) async => throw const SocketException('port busy'),
        reconcileInterval: Duration.zero,
      );
      final controller = ProvisioningController(
        environmentProbe: readyProbe(),
        discoverySource: CompositeDiscoverySource([ble, ctDisc]),
        establishPairing: (_) async {},
        connectChannel: (_, __) async => FakeCtDevice(),
        selfCheckHold: Duration.zero,
      );
      addTearDown(controller.dispose);
      addTearDown(ble.close);

      await controller.runSelfCheck();
      await until(() => controller.ctDiscStartError != null);

      expect(controller.ctDiscStartError, isA<SocketException>());
      expect(controller.ctDiscHasError, isTrue);
    });
  });
}
