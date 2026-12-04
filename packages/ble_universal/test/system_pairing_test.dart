import 'dart:async';

import 'package:ble_universal/src/system_pairing.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:test/test.dart';

void main() {
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  /// Builds an orchestrator that records hook calls.
  (
    CtSystemPairing,
    List<String> steps,
    List<String> paired,
    List<String> nativeCalls,
    List<String> fallbackCalls,
  )
  makePairing({
    required bool? isPairedResult,
    Object? nativeError,
    bool hasApi = true,
  }) {
    final steps = <String>[];
    final paired = <String>[];
    final nativeCalls = <String>[];
    final fallbackCalls = <String>[];
    final pairing = CtSystemPairing(
      isPaired: (deviceId) async {
        paired.add(deviceId);
        return isPairedResult;
      },
      nativePair: (deviceId, timeout) async {
        nativeCalls.add(deviceId);
        if (nativeError != null) throw nativeError;
        return 'CustomPairAsync/Paired';
      },
      fallbackPair: (deviceId, timeout) async {
        fallbackCalls.add(deviceId);
      },
      hasSystemPairingApi: () => hasApi,
    );
    return (pairing, steps, paired, nativeCalls, fallbackCalls);
  }

  test('already paired device reuses the bond without pairing calls', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final (pairing, steps, paired, nativeCalls, fallbackCalls) = makePairing(
      isPairedResult: true,
    );

    await pairing.establish('9C:13:9E:BB:C6:DE', onStep: steps.add);

    expect(paired, hasLength(1));
    expect(nativeCalls, isEmpty);
    expect(fallbackCalls, isEmpty);
    expect(steps.last, 'pre-open: isPaired=true');
  });

  test('Windows native pairing returns status without fallback', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final (pairing, steps, _, nativeCalls, fallbackCalls) = makePairing(
      isPairedResult: false,
    );

    await pairing.establish('9C:13:9E:BB:C6:DE', onStep: steps.add);

    expect(nativeCalls, hasLength(1));
    expect(fallbackCalls, isEmpty);
    expect(
      steps.last,
      'pre-open: Windows PairAsync status=CustomPairAsync/Paired',
    );
  });

  test('missing Windows native channel falls back to universal_ble', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final (pairing, steps, _, nativeCalls, fallbackCalls) = makePairing(
      isPairedResult: false,
      nativeError: MissingPluginException(),
    );

    await pairing.establish('9C:13:9E:BB:C6:DE', onStep: steps.add);

    expect(nativeCalls, hasLength(1));
    expect(fallbackCalls, hasLength(1));
    expect(steps, contains('pre-open: native channel missing; fallback'));
  });

  test('Windows pairing failure throws CtPairingException with status', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final (pairing, _, _, _, fallbackCalls) = makePairing(
      isPairedResult: false,
      nativeError: PlatformException(
        code: 'pair-failed',
        message:
            'Windows CustomPairAsync(ConfirmOnly, Encryption) '
            'status: ConnectionRejected',
      ),
    );

    await expectLater(
      pairing.establish('9C:13:9E:BB:C6:DE'),
      throwsA(
        isA<CtPairingException>().having(
          (error) => error.message,
          'message',
          contains('ConnectionRejected'),
        ),
      ),
    );
    expect(fallbackCalls, isEmpty);
  });

  test('Windows pairing timeout becomes CtPairingException', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final (pairing, _, _, _, _) = makePairing(
      isPairedResult: false,
      nativeError: TimeoutException('15s'),
    );

    await expectLater(
      pairing.establish('9C:13:9E:BB:C6:DE'),
      throwsA(isA<CtPairingException>()),
    );
  });

  test('platform without a pairing API relies on device security requests', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final (pairing, steps, _, nativeCalls, fallbackCalls) = makePairing(
      isPairedResult: false,
      hasApi: false,
    );

    await pairing.establish('9C:13:9E:BB:C6:DE', onStep: steps.add);

    expect(nativeCalls, isEmpty);
    expect(fallbackCalls, isEmpty);
    expect(
      steps.last,
      'pre-open: no system pairing API; relying on device security request',
    );
  });

  test('non-Windows platform with a pairing API uses generic pair', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final (pairing, steps, _, nativeCalls, fallbackCalls) = makePairing(
      isPairedResult: false,
    );

    await pairing.establish('9C:13:9E:BB:C6:DE', onStep: steps.add);

    expect(nativeCalls, isEmpty);
    expect(fallbackCalls, hasLength(1));
    expect(steps, contains('pre-open: system pairing requested'));
  });
}
