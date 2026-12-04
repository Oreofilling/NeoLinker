/// Client environment self-check: probes Bluetooth availability and runtime
/// permissions, reporting scan readiness and repair actions.
library;

import 'package:universal_ble/universal_ble.dart';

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

final class UniversalCtEnvironment {
  const UniversalCtEnvironment._();

  /// Probes Bluetooth and required runtime permissions once. Probe exceptions become
  /// transient results with details.
  static Future<CtEnvironmentReport> probe() async {
    try {
      final state = await UniversalBle.getBluetoothAvailabilityState();
      bool? permission;
      if (BleCapabilities.requiresRuntimePermission) {
        permission = await UniversalBle.hasPermissions();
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
