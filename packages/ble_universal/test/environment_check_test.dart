import 'dart:async';

import 'package:ble_universal/src/environment_check.dart';
import 'package:test/test.dart';
import 'package:universal_ble/universal_ble.dart';

void main() {
  group('ctReadinessFrom', () {
    test('poweredOn is ready when permission is granted or not required', () {
      expect(
        ctReadinessFrom(AvailabilityState.poweredOn),
        CtBleReadiness.ready,
      );
      expect(
        ctReadinessFrom(AvailabilityState.poweredOn, permissionGranted: true),
        CtBleReadiness.ready,
      );
    });

    test('missing permission wins over radio state', () {
      expect(
        ctReadinessFrom(AvailabilityState.poweredOn, permissionGranted: false),
        CtBleReadiness.unauthorized,
      );
      expect(
        ctReadinessFrom(AvailabilityState.poweredOff, permissionGranted: false),
        CtBleReadiness.unauthorized,
      );
    });

    test('radio states map to actionable verdicts', () {
      expect(
        ctReadinessFrom(AvailabilityState.poweredOff),
        CtBleReadiness.poweredOff,
      );
      expect(
        ctReadinessFrom(AvailabilityState.unauthorized),
        CtBleReadiness.unauthorized,
      );
      expect(
        ctReadinessFrom(AvailabilityState.unsupported),
        CtBleReadiness.unsupported,
      );
    });

    test('unknown and resetting stay transient', () {
      expect(
        ctReadinessFrom(AvailabilityState.unknown),
        CtBleReadiness.transient,
      );
      expect(
        ctReadinessFrom(AvailabilityState.resetting),
        CtBleReadiness.transient,
      );
    });
  });

  test('CtEnvironmentReport.canScan only for ready', () {
    for (final readiness in CtBleReadiness.values) {
      final report = CtEnvironmentReport(readiness: readiness, detail: 'x');
      expect(report.canScan, readiness == CtBleReadiness.ready);
    }
  });

  group('UniversalCtEnvironment.probe settle retry', () {
    test('returns immediately when initial availability is already settled',
        () async {
      var calls = 0;
      final stream = StreamController<AvailabilityState>.broadcast();
      addTearDown(stream.close);

      final report = await UniversalCtEnvironment.probe(
        getAvailabilityState: () async {
          calls++;
          return AvailabilityState.poweredOn;
        },
        availabilityStream: () => stream.stream,
        requiresRuntimePermission: false,
        settleTimeout: const Duration(seconds: 2),
        pollInterval: const Duration(milliseconds: 50),
      );

      expect(calls, 1);
      expect(report.readiness, CtBleReadiness.ready);
      expect(report.detail, 'radio on');
    });

    test('waits for availabilityStream to settle after initial unknown',
        () async {
      final stream = StreamController<AvailabilityState>.broadcast();
      addTearDown(stream.close);

      Future<void>.delayed(const Duration(milliseconds: 20), () {
        stream.add(AvailabilityState.unknown);
      });
      Future<void>.delayed(const Duration(milliseconds: 45), () {
        stream.add(AvailabilityState.poweredOn);
      });

      final report = await UniversalCtEnvironment.probe(
        getAvailabilityState: () async => AvailabilityState.unknown,
        availabilityStream: () => stream.stream,
        requiresRuntimePermission: false,
        settleTimeout: const Duration(seconds: 1),
        pollInterval: const Duration(seconds: 1),
      );

      expect(report.readiness, CtBleReadiness.ready);
      expect(report.detail, 'radio on');
    });

    test('settles via retry poll when availabilityStream stays silent',
        () async {
      var calls = 0;
      final stream = StreamController<AvailabilityState>.broadcast();
      addTearDown(stream.close);

      final report = await UniversalCtEnvironment.probe(
        getAvailabilityState: () async {
          calls++;
          return calls < 3
              ? AvailabilityState.unknown
              : AvailabilityState.poweredOff;
        },
        availabilityStream: () => stream.stream,
        requiresRuntimePermission: false,
        settleTimeout: const Duration(seconds: 1),
        pollInterval: const Duration(milliseconds: 15),
      );

      expect(calls, 3);
      expect(report.readiness, CtBleReadiness.poweredOff);
      expect(report.detail, 'radio off');
    });

    test('returns transient unknown when settle window expires', () async {
      final stream = StreamController<AvailabilityState>.broadcast();
      addTearDown(stream.close);

      final report = await UniversalCtEnvironment.probe(
        getAvailabilityState: () async => AvailabilityState.unknown,
        availabilityStream: () => stream.stream,
        requiresRuntimePermission: false,
        settleTimeout: const Duration(milliseconds: 60),
        pollInterval: const Duration(milliseconds: 20),
      );

      expect(report.readiness, CtBleReadiness.transient);
      expect(report.detail, 'state unknown');
    });

    test('preserves resetting detail when resetting does not settle', () async {
      final stream = StreamController<AvailabilityState>.broadcast();
      addTearDown(stream.close);

      final report = await UniversalCtEnvironment.probe(
        getAvailabilityState: () async => AvailabilityState.resetting,
        availabilityStream: () => stream.stream,
        requiresRuntimePermission: false,
        settleTimeout: const Duration(milliseconds: 40),
        pollInterval: const Duration(milliseconds: 15),
      );

      expect(report.readiness, CtBleReadiness.transient);
      expect(report.detail, 'radio resetting');
    });

    test('converts probe exceptions into transient error detail', () async {
      final report = await UniversalCtEnvironment.probe(
        getAvailabilityState: () async => throw StateError('winrt failure'),
        availabilityStream: () => const Stream<AvailabilityState>.empty(),
        requiresRuntimePermission: false,
      );

      expect(report.readiness, CtBleReadiness.transient);
      expect(report.detail, contains('probe failed:'));
      expect(report.detail, contains('winrt failure'));
    });
  });
}
