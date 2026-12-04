/// CT-Prov scan bridge from universal_ble BleDevice records to protocol parsing.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:ble_adapter/ble_adapter.dart';
import 'package:universal_ble/universal_ble.dart';

import 'ct_adv_source.dart';

/// Scan record combining protocol fields, platform device handle, and RSSI.
final class CtScanRecord {
  const CtScanRecord({
    required this.deviceId,
    required this.rssi,
    required this.info,
  });

  final String deviceId;
  final int? rssi;
  final CtDiscoveredDevice info;
}

/// Filters CT service data, rebuilds the 27-byte advertisement for ble_adapter, and
/// applies names via [buildScanResponse]. Emits one record per advertisement; callers
/// deduplicate by deviceId or use [latest].
final class UniversalCtScanner {
  final StreamController<CtScanRecord> _controller =
      StreamController<CtScanRecord>.broadcast();
  final Map<String, CtScanRecord> _latestById = <String, CtScanRecord>{};
  StreamSubscription<BleDevice>? _scanSub;
  bool _scanning = false;

  /// Broadcast scan results, one record per advertisement.
  Stream<CtScanRecord> get records => _controller.stream;

  /// Read-only snapshot of the latest record for each device.
  Map<String, CtScanRecord> get latest => Map.unmodifiable(_latestById);

  bool get isScanning => _scanning;

  Future<void> start() async {
    if (_scanning) return;
    _scanning = true;
    _scanSub = UniversalBle.scanStream.listen(_onDevice);
    try {
      // Do not use native ScanFilter: Windows does not match 128-bit Service Data and
      // would drop targets. Filter in _onDevice instead. Native filtering on other
      // platforms can be added separately.
      await UniversalBle.startScan();
    } catch (_) {
      // On startup failure, cancel subscriptions and rethrow without a half-open state.
      await _scanSub?.cancel();
      _scanSub = null;
      _scanning = false;
      rethrow;
    }
  }

  Future<void> stop() async {
    if (!_scanning) return;
    _scanning = false;
    await _scanSub?.cancel();
    _scanSub = null;
    await UniversalBle.stopScan();
  }

  /// Releases streams without stopping discovery; call stop first if scanning.
  Future<void> dispose() async {
    await stop();
    await _controller.close();
  }

  void _onDevice(BleDevice device) {
    final value = _serviceDataValue(device);
    CtDiscoveredDevice? info;
    if (value != null) {
      final advData = buildAdvertisingData(value);
      if (advData != null) {
        info = parseAdvertisingData(advData);
        if (info != null) {
          final merged = applyScanResponse(info, buildScanResponse(device.name));
          // Use a valid name to complete an unregistered display model; payload fields
          // still come from Service Data.
          info = fillModelFromName(merged, device.name);
        }
      }
    }
    // Fall back to the scan-response name when Service Data is absent or invalid.
    // Windows can omit 128-bit Service Data while names still carry identity.
    info ??= ctInfoFromName(device.name);
    if (info == null) return;
    final record = CtScanRecord(
      deviceId: device.deviceId,
      rssi: device.rssi,
      info: info,
    );
    _latestById[device.deviceId] = record;
    _controller.add(record);
  }

  /// universal_ble normalizes UUID keys to lowercase; also accept the other case
  /// spellings to avoid platform differences losing the service.
  Uint8List? _serviceDataValue(BleDevice device) {
    final serviceData = device.serviceData;
    if (serviceData.isEmpty) return null;
    return serviceData[kCtProvServiceUuid.toLowerCase()] ??
        serviceData[kCtProvServiceUuid] ??
        serviceData[kCtProvServiceUuid.toUpperCase()];
  }
}
