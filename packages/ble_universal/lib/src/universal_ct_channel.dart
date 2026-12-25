/// universal_ble implementation of CtGattChannel: connection, discovery, MTU,
/// subscriptions, and I/O.
///
/// Complete system bonding before opening this channel on Windows to avoid PairAsync
/// racing service discovery or CCCD writes. Firmware security requests remain a
/// fallback for unpaired clients.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:ble_adapter/ble_adapter.dart';
import 'package:universal_ble/universal_ble.dart';

import 'connect_retry.dart';
import 'security_write_retry.dart';

/// Target MTU 247 fits device.info in one frame. Windows negotiates on connection;
/// requestMtu reports the effective value.
const int kCtProvTargetMtu = 247;

/// Minimum ATT MTU permitted by Bluetooth LE.
const int kMinBleMtu = 23;

/// Bound for individual GATT read/write operations on an open channel.
const Duration kCtProvIoTimeout = Duration(seconds: 10);

/// Bound for MTU query and teardown disconnect/unsubscribe calls.
const Duration kCtProvControlTimeout = Duration(seconds: 5);

/// Clamps an OS-reported ATT MTU to the Bluetooth LE minimum of 23 bytes.
int sanitizeBleMtu(int rawMtu) => rawMtu < kMinBleMtu ? kMinBleMtu : rawMtu;

/// Both spellings of a 128-bit CT-Prov UUID as seen from universal_ble.
///
/// Windows hands out GATT UUIDs as the GUID it reads off the wire: it lays a
/// GUID over the 16 wire bytes, so the first three fields come out as
/// little-endian numbers while the last 8 bytes stay in wire order. A server
/// that sends the UUID in the Bluetooth SIG byte order (NE301 does; its
/// Service Data was checked byte by byte) therefore shows up as a different
/// string than the canonical text the protocol uses, and a plain string
/// comparison reports the service as missing. Matching accepts either
/// spelling; later operations reuse the string from the discovery table,
/// which is what universal_ble expects.
Set<String> ctUuidSpellings(String canonical) {
  final lower = canonical.toLowerCase();
  final hex = lower.replaceAll('-', '');
  if (hex.length != 32) {
    return {lower};
  }
  // Wire bytes are the canonical (big-endian) byte sequence reversed.
  // Windows then reads a GUID over them: the first 4, 2 and 2 wire bytes as
  // little-endian integers (so each of those runs comes out reversed), the
  // remaining 8 bytes verbatim.
  final canonicalBytes = [
    for (var i = 0; i < 16; i++)
      int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16),
  ];
  final wire = canonicalBytes.reversed.toList();
  final windowsBytes = [
    ...wire.sublist(0, 4).reversed,
    ...wire.sublist(4, 6).reversed,
    ...wire.sublist(6, 8).reversed,
    ...wire.sublist(8, 16),
  ];
  final windowsHex = windowsBytes
      .map((v) => v.toRadixString(16).padLeft(2, '0'))
      .join();
  final windows = [
    windowsHex.substring(0, 8),
    windowsHex.substring(8, 12),
    windowsHex.substring(12, 16),
    windowsHex.substring(16, 20),
    windowsHex.substring(20, 32),
  ].join('-');
  return {lower, windows};
}

/// The CT-Prov service and its three characteristics as spelled by the
/// platform that produced the discovery table.
final class ResolvedCtUuids {
  const ResolvedCtUuids({
    required this.service,
    required this.c2d,
    required this.d2c,
    required this.meta,
  });

  final String service;
  final String c2d;
  final String d2c;
  final String meta;
}

/// Locates the CT-Prov service and its three characteristics in a discovery
/// table under either UUID spelling. Returns null when the service is
/// absent; a present service with missing characteristics throws.
ResolvedCtUuids? resolveCtProvUuids(List<BleService> services) {
  final serviceSpellings = ctUuidSpellings(kCtProvServiceUuid);
  final expected = <String, Set<String>>{
    'c2d': ctUuidSpellings(kC2dCharacteristicUuid),
    'd2c': ctUuidSpellings(kD2cCharacteristicUuid),
    'meta': ctUuidSpellings(kMetaCharacteristicUuid),
  };
  for (final service in services) {
    if (!serviceSpellings.contains(service.uuid.toLowerCase())) continue;
    final resolved = <String, String>{};
    for (final characteristic in service.characteristics) {
      final uuid = characteristic.uuid.toLowerCase();
      for (final entry in expected.entries) {
        if (entry.value.contains(uuid)) {
          resolved[entry.key] = characteristic.uuid;
        }
      }
    }
    if (resolved.length < expected.length) {
      final missing = [
        for (final key in expected.keys)
          if (!resolved.containsKey(key)) key,
      ];
      throw StateError('CT-Prov characteristics missing: $missing');
    }
    return ResolvedCtUuids(
      service: service.uuid,
      c2d: resolved['c2d']!,
      d2c: resolved['d2c']!,
      meta: resolved['meta']!,
    );
  }
  return null;
}

final class UniversalCtGattChannel implements CtGattChannel {
  UniversalCtGattChannel._(
    this._deviceId,
    this._uuids,
    this._mtu,
    this.meta,
    this._onStep,
  );

  final String _deviceId;
  final ResolvedCtUuids _uuids;
  final int _mtu;
  final void Function(String step)? _onStep;
  final StreamController<int> _mtuChanges = StreamController<int>.broadcast();
  bool _closed = false;

  /// META read during open, unencrypted and used as supplementary device identity.
  final CtMetaInfo? meta;

  /// Runs the connection sequence and returns a ready channel. Any failure disconnects
  /// before rethrowing to avoid half-open links.
  ///
  /// [onStep] reports connection, discovery, META, subscription, MTU, and security
  /// progress; the last step before an exception identifies failure.
  ///
  /// Windows caches GATT at connection. Empty/stale caches cannot be repaired by
  /// rediscovery, so [runWithConnectRetry] disconnects and retries the full sequence.
  /// Each failed attempt rolls back; the device resumes advertising immediately.
  static Future<UniversalCtGattChannel> open(
    String deviceId, {
    int targetMtu = kCtProvTargetMtu,
    Duration timeout = const Duration(seconds: 15),
    void Function(String step)? onStep,
  }) {
    return runWithConnectRetry(
      () => _openOnce(
        deviceId,
        targetMtu: targetMtu,
        timeout: timeout,
        onStep: onStep,
      ),
    );
  }

  static Future<UniversalCtGattChannel> _openOnce(
    String deviceId, {
    int targetMtu = kCtProvTargetMtu,
    Duration timeout = const Duration(seconds: 15),
    void Function(String step)? onStep,
  }) async {
    try {
      await UniversalBle.connect(deviceId, timeout: timeout);
      onStep?.call('open: connected');

      final services = await UniversalBle.discoverServices(
        deviceId,
        timeout: timeout,
      );
      final gattDump = services
          .map(
            (service) => '${service.uuid}[${service.characteristics.length}]',
          )
          .join(' ');
      onStep?.call('open: gatt ${gattDump.isEmpty ? '(empty)' : gattDump}');
      final uuids = resolveCtProvUuids(services);
      if (uuids == null) {
        throw StateError('CT-Prov service not found after discovery');
      }
      onStep?.call('open: gatt ok (${services.length} services)');

      // META is readable without encryption. Read failure degrades to meta=null without
      // blocking connection.
      CtMetaInfo? meta;
      try {
        final raw = await UniversalBle.read(
          deviceId,
          uuids.service,
          uuids.meta,
          timeout: timeout,
        );
        meta = parseMeta(raw.toList());
      } catch (_) {
        meta = null;
      }
      onStep?.call(
        'open: meta=${meta == null ? 'unreadable' : meta.name}',
      );

      await UniversalBle.subscribeIndications(
        deviceId,
        uuids.service,
        uuids.d2c,
        timeout: timeout,
      );
      onStep?.call('open: D2C subscribed');

      // Windows already negotiated MTU; query its effective value. If querying fails
      // or returns an invalid value (< 23), fall back to the minimum MTU 23.
      int mtu;
      try {
        final mtuTimeout =
            timeout < kCtProvControlTimeout ? timeout : kCtProvControlTimeout;
        final negotiated = await UniversalBle.requestMtu(
          deviceId,
          targetMtu,
        ).timeout(mtuTimeout);
        mtu = sanitizeBleMtu(negotiated);
        if (mtu != negotiated) {
          onStep?.call('open: mtu=$negotiated invalid, clamped to $mtu');
        }
      } catch (error) {
        onStep?.call('open: mtu query failed ($error), fallback 23');
        mtu = kMinBleMtu;
      }
      onStep?.call('open: mtu=$mtu');

      // C2D requires an encrypted Just Works link. Windows bonds before open; firmware
      // SMP Security Request remains a fallback for other clients.
      onStep?.call('open: security uses pre-established system bond');

      final channel = UniversalCtGattChannel._(
        deviceId,
        uuids,
        mtu,
        meta,
        onStep,
      );
      // Publish the negotiated MTU immediately so transport rebuilds its reassembler.
      channel._mtuChanges.add(mtu);
      return channel;
    } catch (_) {
      try {
        await UniversalBle.disconnect(deviceId).timeout(kCtProvControlTimeout);
      } catch (_) {
        // Rollback failures must not hide the original error.
      }
      rethrow;
    }
  }

  @override
  int get mtu => _mtu;

  @override
  Stream<int> get mtuChanges => _mtuChanges.stream;

  /// C2D defaults to writes with response, matching firmware F_WRITE permissions.
  @override
  Future<void> writeC2d(List<int> frame) async {
    _ensureOpen();
    final value = Uint8List.fromList(frame);
    var securityRetries = 0;
    await writeWithSecurityRetry(
      write: () async {
        _ensureOpen();
        await UniversalBle.write(
          _deviceId,
          _uuids.service,
          _uuids.c2d,
          value,
        ).timeout(kCtProvIoTimeout);
      },
      retryOn: (error) =>
          error is UniversalBleException &&
          (error.code == UniversalBleErrorCode.insufficientAuthentication ||
              error.code == UniversalBleErrorCode.insufficientEncryption),
      onRetry: (error, retry, pause) {
        securityRetries = retry;
        final milliseconds = pause.inMilliseconds;
        _onStep?.call(
          'C2D: link security pending; retry $retry in ${milliseconds}ms',
        );
      },
    );
    if (securityRetries > 0) {
      _onStep?.call(
        'C2D: link encrypted; write resumed after $securityRetries retries',
      );
    }
  }

  /// Broadcast D2C indications, subscribed during open.
  @override
  Stream<List<int>> get d2cFrames => UniversalBle.characteristicValueStream(
        _deviceId,
        _uuids.d2c,
      ).map((bytes) => bytes.toList());

  /// Rereads META; normally the [meta] captured during open is sufficient.
  Future<CtMetaInfo?> readMeta() async {
    _ensureOpen();
    final raw = await UniversalBle.read(
      _deviceId,
      _uuids.service,
      _uuids.meta,
      timeout: kCtProvIoTimeout,
    );
    return parseMeta(raw.toList());
  }

  /// Unsubscribes D2C and disconnects idempotently.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await UniversalBle.unsubscribe(
        _deviceId,
        _uuids.service,
        _uuids.d2c,
      ).timeout(kCtProvControlTimeout);
    } catch (_) {
      // The peripheral may have disconnected already; cleanup remains idempotent.
    }
    await _mtuChanges.close();
    try {
      await UniversalBle.disconnect(_deviceId).timeout(kCtProvControlTimeout);
    } catch (_) {
      // An already disconnected device is in the expected final state.
    }
  }

  void _ensureOpen() {
    if (_closed) {
      throw StateError('CT-Prov channel already closed');
    }
  }
}
