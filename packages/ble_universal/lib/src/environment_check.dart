/// Client environment self-check: probes Bluetooth availability and runtime
/// permissions, reporting scan readiness and repair actions.
library;

import 'dart:async';

import 'package:universal_ble/universal_ble.dart';

/// Maximum time [UniversalCtEnvironment.probe] waits for a transient
/// [AvailabilityState.unknown] / [AvailabilityState.resetting] radio state to
/// settle (for example, while Windows WinRT `Radio::GetRadiosAsync()` is still
/// completing during cold start).
const Duration kBleAvailabilitySettleTimeout = Duration(seconds: 3);

/// Polling fallback interval used while waiting for an unsettled availability
/// state to resolve.
const Duration kBleAvailabilityPollInterval = Duration(milliseconds: 150);

/// Readiness states; unknown/resetting are transient and can recover on retry.
enum CtBleReadiness {
  ready,
  poweredOff,
  unauthorized,
  unsupported,
  transient,
}

/// One self-check result with an English diagnostic detail for the hardware tool.
final class CtEnvironmentReport {
  const CtEnvironmentReport({required this.readiness, required this.detail});

  final CtBleReadiness readiness;
  final String detail;

  bool get canScan => readiness == CtBleReadiness.ready;
}

/// Pure availability/permission mapping. Missing permission takes precedence because
/// radio availability is meaningful only after authorization.
CtBleReadiness ctReadinessFrom(
  AvailabilityState state, {
  bool? permissionGranted,
}) {
  if (permissionGranted == false) return CtBleReadiness.unauthorized;
  return switch (state) {
    AvailabilityState.poweredOn => CtBleReadiness.ready,
    AvailabilityState.poweredOff => CtBleReadiness.poweredOff,
    AvailabilityState.unauthorized => CtBleReadiness.unauthorized,
    AvailabilityState.unsupported => CtBleReadiness.unsupported,
    AvailabilityState.unknown || AvailabilityState.resetting =>
      CtBleReadiness.transient,
  };
}

String _describe(AvailabilityState state) => switch (state) {
      AvailabilityState.poweredOn => 'radio on',
      AvailabilityState.poweredOff => 'radio off',
      AvailabilityState.unauthorized => 'app not authorized',
      AvailabilityState.unsupported => 'no bluetooth support',
      AvailabilityState.resetting => 'radio resetting',
      AvailabilityState.unknown => 'state unknown',
    };

bool _isUnsettled(AvailabilityState state) =>
    state == AvailabilityState.unknown || state == AvailabilityState.resetting;

Future<AvailabilityState> _resolveAvailability({
  required Future<AvailabilityState> Function() getState,
  required Stream<AvailabilityState> availabilityStream,
  required Duration settleTimeout,
  required Duration pollInterval,
}) async {
  final settled = Completer<AvailabilityState>();
  StreamSubscription<AvailabilityState>? subscription;
  Timer? timeoutTimer;
  var active = true;

  void tryComplete(AvailabilityState value) {
    if (!settled.isCompleted) {
      settled.complete(value);
    }
  }

  try {
    subscription = availabilityStream.listen(
      (event) {
        if (!_isUnsettled(event)) {
          tryComplete(event);
        }
      },
      onError: (_) {},
    );

    final initial = await getState();
    if (!_isUnsettled(initial)) {
      return initial;
    }
    if (settled.isCompleted) {
      return await settled.future;
    }
    if (settleTimeout <= Duration.zero) {
      return initial;
    }

    var lastState = initial;
    timeoutTimer = Timer(settleTimeout, () => tryComplete(lastState));

    if (pollInterval > Duration.zero) {
      unawaited(() async {
        while (active && !settled.isCompleted) {
          await Future<void>.delayed(pollInterval);
          if (!active || settled.isCompleted) break;
          try {
            final next = await getState();
            lastState = next;
            if (!_isUnsettled(next)) {
              tryComplete(next);
              break;
            }
          } catch (_) {
            break;
          }
        }
      }());
    }

    return await settled.future;
  } finally {
    active = false;
    timeoutTimer?.cancel();
    await subscription?.cancel();
  }
}

final class UniversalCtEnvironment {
  const UniversalCtEnvironment._();

  /// Probes Bluetooth and required runtime permissions. When the native adapter
  /// initially reports [AvailabilityState.unknown] or
  /// [AvailabilityState.resetting] (such as during Windows WinRT cold-start
  /// radio enumeration), waits up to [settleTimeout] for [availabilityStream]
  /// or a short retry poll to report a settled state before returning
  /// [CtBleReadiness.transient]. Probe exceptions become transient results with
  /// details.
  static Future<CtEnvironmentReport> probe({
    Future<AvailabilityState> Function()? getAvailabilityState,
    Stream<AvailabilityState> Function()? availabilityStream,
    bool? requiresRuntimePermission,
    Future<bool> Function()? hasPermissions,
    Duration settleTimeout = kBleAvailabilitySettleTimeout,
    Duration pollInterval = kBleAvailabilityPollInterval,
  }) async {
    try {
      final readState =
          getAvailabilityState ?? UniversalBle.getBluetoothAvailabilityState;
      final stream = (availabilityStream ??
          () => UniversalBle.availabilityStream)();
      final state = await _resolveAvailability(
        getState: readState,
        availabilityStream: stream,
        settleTimeout: settleTimeout,
        pollInterval: pollInterval,
      );
      bool? permission;
      final needsPerm =
          requiresRuntimePermission ?? BleCapabilities.requiresRuntimePermission;
      if (needsPerm) {
        permission = await (hasPermissions ?? UniversalBle.hasPermissions)();
      }
      return CtEnvironmentReport(
        readiness: ctReadinessFrom(state, permissionGranted: permission),
        detail: _describe(state) +
            (permission == false ? ' + permission missing' : ''),
      );
    } catch (error) {
      return CtEnvironmentReport(
        readiness: CtBleReadiness.transient,
        detail: 'probe failed: $error',
      );
    }
  }

  /// Checks, repairs permission/radio state, and rechecks. Returns reports instead of
  /// throwing.
  static Future<CtEnvironmentReport> ensureReady() async {
    var report = await probe();
    if (report.readiness == CtBleReadiness.unauthorized) {
      try {
        await UniversalBle.requestPermissions();
      } catch (_) {
        // Permission denial/failure is reflected by the repeat probe.
      }
      report = await probe();
    }
    if (report.readiness == CtBleReadiness.poweredOff &&
        BleCapabilities.supportsBluetoothEnableApi) {
      try {
        if (await UniversalBle.enableBluetooth()) {
          report = await probe();
        }
      } catch (_) {
        // A failed radio-enable attempt retains the original report.
      }
    }
    return report;
  }
}
