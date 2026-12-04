/// Minimal CT-Prov GATT primitives used by transport. ble_universal provides the
/// implementation; encrypted access, pairing, and bonding were verified on NE101 and
/// Windows.
library;

/// CT-Prov Service UUID.
const String kCtProvServiceUuid = '7B1E0001-9D5B-4B5B-8F6D-2A4C0B7E0100';

/// C2D writable characteristic for client-to-device configuration frames.
const String kC2dCharacteristicUuid = '7B1E0002-9D5B-4B5B-8F6D-2A4C0B7E0100';

/// D2C indication characteristic for responses and events.
const String kD2cCharacteristicUuid = '7B1E0003-9D5B-4B5B-8F6D-2A4C0B7E0100';

/// Read-only META characteristic.
const String kMetaCharacteristicUuid = '7B1E0004-9D5B-4B5B-8F6D-2A4C0B7E0100';

/// Connected CT-Prov GATT channel. Implementations own connection, disconnection,
/// pairing/encryption before the first request, D2C subscription, and characteristic
/// I/O.
abstract interface class CtGattChannel {
  /// Current ATT_MTU, initially 23 until negotiation finishes.
  int get mtu;

  /// MTU negotiation notifications, once per direction without mid-session fallback.
  Stream<int> get mtuChanges;

  /// Writes one C2D frame. Calls must finish in order and support per-frame awaiting.
  Future<void> writeC2d(List<int> frame);

  /// D2C indications; subscribe before sending the first request.
  Stream<List<int>> get d2cFrames;
}
