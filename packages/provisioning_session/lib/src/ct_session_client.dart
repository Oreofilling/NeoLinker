/// CT-Prov session operations over an established transport. Channels own connection,
/// pairing/encryption, and D2C subscription; this layer orchestrates requests/responses
/// and validates result shapes.
library;

import 'package:ble_adapter/ble_adapter.dart';
import 'package:ct_prov_core/ct_prov_core.dart';

import 'capabilities.dart';
import 'config_ops.dart';
import 'session_exception.dart';

/// Parsed device.info.get result; invalid required field shapes throw.
final class DeviceInfoResult {
  const DeviceInfoResult({
    required this.deviceName,
    required this.serialNumber,
    required this.model,
    required this.firmware,
    required this.power,
    required this.protocolVersion,
  });

  final String deviceName;
  final String serialNumber;
  final String model;
  final String firmware;
  final List<String> power;
  final int protocolVersion;

  /// Require an ok response and validate each field. Shape deviations are protocol
  /// violations and must fail explicitly rather than silently defaulting.
  factory DeviceInfoResult.fromResponse(ProvResponse response) {
    if (!response.ok) {
      throw ProvSessionException(
        'device_info_error',
        '${response.error?.codeName}: ${response.error?.message}',
      );
    }
    // Accept both firmware response naming conventions: full request op plus .result
    // (device.info.get.result) and the protocol examples' shortened operation
    // (device.info.result), matching CapabilitiesResult.
    const acceptedOps = {
      'device.info.result',
      'device.info.get.result',
    };
    if (!acceptedOps.contains(response.opName)) {
      throw ProvSessionException('device_info_op', response.opName);
    }
    final data = response.data;
    final deviceName = data?['device_name'];
    final serialNumber = data?['serial_number'];
    final model = data?['model'];
    final firmware = data?['firmware'];
    final power = data?['power'];
    final protocolVersion = data?['protocol_version'];
    if (deviceName is! String ||
        serialNumber is! String ||
        model is! String ||
        firmware is! String) {
      throw const ProvSessionException(
        'device_info_shape',
        'device_name/serial_number/model/firmware must be strings',
      );
    }
    if (power is! List || power.any((entry) => entry is! String)) {
      throw const ProvSessionException(
        'device_info_shape',
        'power must be an array of strings',
      );
    }
    if (protocolVersion is! int || protocolVersion != 1) {
      throw ProvSessionException(
        'device_info_version',
        'protocol_version=$protocolVersion',
      );
    }
    return DeviceInfoResult(
      deviceName: deviceName,
      serialNumber: serialNumber,
      model: model,
      firmware: firmware,
      power: List<String>.from(power),
      protocolVersion: protocolVersion,
    );
  }
}

/// Session lifecycle: open, fetchDeviceInfo, closeSession, dispose. This layer
/// allocates envelope request IDs; transport allocates fragment message IDs.
///
/// The default constructor uses BLE GATT; [CtSessionClient.overTransport] adopts any
/// [ProvTransport], including softAP HTTP, with identical session semantics.
final class CtSessionClient {
  CtSessionClient(CtGattChannel channel)
      : _channel = channel,
        _preopenedTransport = null;

  /// Adopts an established transport, such as softAP HTTP. [dispose] closes it and open
  /// is idempotent; callers own lifecycle coordination.
  CtSessionClient.overTransport(ProvTransport transport)
      : _channel = null,
        _preopenedTransport = transport;

  final CtGattChannel? _channel;
  final ProvTransport? _preopenedTransport;
  ProvTransport? _transport;
  int _nextRequestId = 1;

  /// Starts transport pumping after channel connection, pairing/encryption, and D2C
  /// subscription.
  Future<void> open() async {
    if (_transport != null) return;
    final preopened = _preopenedTransport;
    if (preopened != null) {
      _transport = preopened;
      return;
    }
    final channel = _channel;
    if (channel == null) {
      throw const ProvSessionException(
        'not_open',
        'no channel and no preopened transport',
      );
    }
    final transport = CtProvGattTransport(channel);
    transport.start();
    _transport = transport;
  }

  ProvTransport _requireTransport() {
    final transport = _transport;
    if (transport == null) {
      throw const ProvSessionException(
        'not_open',
        'call open() before sending requests',
      );
    }
    return transport;
  }

  /// Reads device information.
  Future<DeviceInfoResult> fetchDeviceInfo({
    Duration timeout = kDefaultRequestTimeout,
  }) async {
    final response = await _requireTransport().sendRequest(
      ProvRequest(
        id: _nextRequestId++,
        opName: ProvOp.deviceInfoGet.wireName,
        data: const {},
      ),
      timeout: timeout,
    );
    return DeviceInfoResult.fromResponse(response);
  }

  /// Reads capabilities; clients must complete this before writing configuration.
  Future<CapabilitiesResult> fetchCapabilities({
    Duration timeout = kDefaultRequestTimeout,
  }) async {
    final response = await _requireTransport().sendRequest(
      ProvRequest(
        id: _nextRequestId++,
        opName: ProvOp.communicationCapabilitiesGet.wireName,
        data: const {},
      ),
      timeout: timeout,
    );
    return CapabilitiesResult.fromResponse(response);
  }

  /// Delivers section-name-to-object [sections], including communication_domain
  /// payloads. Success means persisted, with idempotent overwrite semantics.
  Future<SetConfigResult> setConfig(
    Map<String, Map<String, Object?>> sections, {
    Duration timeout = kDefaultRequestTimeout,
  }) async {
    final response = await _requireTransport().sendRequest(
      ProvRequest(
        id: _nextRequestId++,
        opName: ProvOp.configSet.wireName,
        data: sections,
      ),
      timeout: timeout,
    );
    return SetConfigResult.fromResponse(response);
  }

  /// Scans a section declaring scannable=true. Pass the previous page's [cursor] to
  /// continue.
  ///
  /// The first page defaults to a 30 s timeout. The device sweeps the
  /// Wi-Fi channels synchronously (pausing AP and STA, restoring them once
  /// the results are in; 12-18 s measured, plus the multi-frame indication
  /// transfer), while later pages are served from the snapshot at once. The
  /// 10 s request default would turn the first page into a false timeout.
  Future<ScanNetworksResult> scanNetworks({
    required String section,
    String? cursor,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final response = await _requireTransport().sendRequest(
      ProvRequest(
        id: _nextRequestId++,
        opName: ProvOp.communicationScan.wireName,
        data: {
          'section': section,
          if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
        },
      ),
      timeout: timeout,
    );
    return ScanNetworksResult.fromResponse(response);
  }

  /// Reads optional stored configuration. UNSUPPORTED_OPERATION returns null so prefill
  /// degrades gracefully; other errors propagate.
  Future<Map<String, Map<String, Object?>>?> getConfig({
    Duration timeout = kDefaultRequestTimeout,
  }) async {
    final response = await _requireTransport().sendRequest(
      ProvRequest(
        id: _nextRequestId++,
        opName: ProvOp.configGet.wireName,
        data: const {},
      ),
      timeout: timeout,
    );
    if (!response.ok) {
      final code = response.error?.codeName ?? 'UNKNOWN';
      if (code == ProvErrorCode.unsupportedOperation.wireName) return null;
      throw ProvSessionException(
        code.toLowerCase(),
        '$code: ${response.error?.message ?? ''}',
      );
    }
    if (response.opName != '${ProvOp.configGet.wireName}.result') {
      throw ProvSessionException('config_get_op', response.opName);
    }
    final data = response.data;
    if (data == null || data.values.any((value) => value is! Map)) {
      throw const ProvSessionException(
        'config_get_shape',
        'data must be a map of section objects',
      );
    }
    return data.map(
      (key, value) => MapEntry(key, Map<String, Object?>.from(value as Map)),
    );
  }

  /// Closes the session; the device replies ok:true with empty data then disconnects.
  /// The channel close() handles link teardown without waiting here.
  Future<void> closeSession({
    Duration timeout = kDefaultRequestTimeout,
  }) async {
    final response = await _requireTransport().sendRequest(
      ProvRequest(
        id: _nextRequestId++,
        opName: ProvOp.sessionClose.wireName,
        data: const {},
      ),
      timeout: timeout,
    );
    if (!response.ok) {
      throw ProvSessionException('close_rejected', response.error?.codeName);
    }
  }

  /// Releases transport resources idempotently without touching the channel itself.
  Future<void> dispose() async {
    final transport = _transport;
    _transport = null;
    await transport?.close();
  }
}
