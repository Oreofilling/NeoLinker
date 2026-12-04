/// Desktop system pairing establishes the OS bond before opening GATT.
///
/// Windows uses the host runner's native pairing channel (example / desktop_app)
/// `neolinker/windows_pairing`——CustomPairAsync(ConfirmOnly, Encryption)
/// Preserves DevicePairingResultStatus and avoids universal_ble pair() clearing its
/// connection registry on failure. Missing native channels fall back to
/// UniversalBle.pair. Other platforms rely on the device's SMP security request on
/// connection.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:universal_ble/universal_ble.dart';

/// Native system pairing channel supplied by the Windows host runner.
///
/// C++ implements pair (device ID to status name) and log (diagnostic transcript in the
/// temporary directory).
const MethodChannel kWindowsPairingChannel = MethodChannel(
  'neolinker/windows_pairing',
);

/// Native system pairing failure.
final class CtPairingException implements Exception {
  const CtPairingException(this.message);

  /// Failure detail including the Windows DevicePairingResultStatus name.
  final String message;

  @override
  String toString() => 'CtPairingException: $message';
}

/// System pairing orchestrator; constructor hooks are test seams, production uses
/// defaults.
final class CtSystemPairing {
  CtSystemPairing({
    Future<bool?> Function(String deviceId)? isPaired,
    Future<String> Function(String deviceId, Duration timeout)? nativePair,
    Future<void> Function(String deviceId, Duration timeout)? fallbackPair,
    bool Function()? hasSystemPairingApi,
  }) : _isPaired = isPaired ?? _defaultIsPaired,
       _nativePair = nativePair ?? _defaultNativePair,
       _fallbackPair =
           fallbackPair ??
           ((deviceId, timeout) =>
               UniversalBle.pair(deviceId, timeout: timeout)),
       _hasSystemPairingApi =
           hasSystemPairingApi ?? (() => BleCapabilities.hasSystemPairingApi);

  final Future<bool?> Function(String deviceId) _isPaired;
  final Future<String> Function(String deviceId, Duration timeout) _nativePair;
  final Future<void> Function(String deviceId, Duration timeout) _fallbackPair;
  final bool Function() _hasSystemPairingApi;

  static Future<bool?> _defaultIsPaired(String deviceId) =>
      UniversalBle.isPaired(deviceId);

  static Future<String> _defaultNativePair(String deviceId, Duration timeout) =>
      kWindowsPairingChannel
          .invokeMethod<String>('pair', deviceId)
          .timeout(timeout)
          .then((status) => status ?? 'Unknown');

  /// Ensures a system bond exists, reusing an already paired device.
  ///
  /// [onStep] reports diagnostic progress. Native failures throw [CtPairingException];
  /// fallback failures propagate the platform exception. The caller decides whether to
  /// continue opening GATT.
  Future<void> establish(
    String deviceId, {
    Duration timeout = const Duration(seconds: 15),
    void Function(String step)? onStep,
  }) async {
    final paired = await _isPaired(deviceId);
    onStep?.call('pre-open: isPaired=$paired');
    if (paired == true) return;

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
      onStep?.call('pre-open: system pairing requested');
      try {
        final status = await _nativePair(deviceId, timeout);
        onStep?.call('pre-open: Windows PairAsync status=$status');
        return;
      } on MissingPluginException {
        // The host has no native channel; fall back to universal_ble pairing.
        onStep?.call('pre-open: native channel missing; fallback');
      } on TimeoutException {
        throw const CtPairingException(
          'native PairAsync timed out without a status',
        );
      } on PlatformException catch (error) {
        throw CtPairingException(error.message ?? error.code);
      }
      await _fallbackPair(deviceId, timeout);
      return;
    }

    if (!_hasSystemPairingApi()) {
      // Without a system pairing API, firmware requests SMP security on connection and
      // the link layer completes pairing/encryption.
      onStep?.call(
        'pre-open: no system pairing API; '
        'relying on device security request',
      );
      return;
    }
    onStep?.call('pre-open: system pairing requested');
    await _fallbackPair(deviceId, timeout);
  }
}

/// Runs system pairing with default hooks; see [CtSystemPairing].
Future<void> establishSystemBond(
  String deviceId, {
  Duration timeout = const Duration(seconds: 15),
  void Function(String step)? onStep,
}) => CtSystemPairing().establish(deviceId, timeout: timeout, onStep: onStep);
