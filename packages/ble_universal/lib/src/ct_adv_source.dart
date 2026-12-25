/// Rebuilds protocol 27-byte advertisements from platform service-data values.
///
/// Android/BlueZ may prefix the 16-byte UUID; WinRT/Apple expose only data after it.
/// Normalize both into six protocol bytes and prepend flags, AD type, and little-endian
/// UUID for ble_adapter.
library;

import 'package:ble_adapter/ble_adapter.dart';

/// Rebuilds a parseable 27-byte advertisement, or null for an invalid layout.
List<int>? buildAdvertisingData(List<int> serviceDataValue) {
  List<int> payload;
  if (serviceDataValue.length == 6) {
    payload = serviceDataValue;
  } else if (serviceDataValue.length == 22 &&
      _startsWithServiceUuid(serviceDataValue)) {
    payload = serviceDataValue.sublist(16);
  } else {
    return null;
  }
  return <int>[
    0x02, 0x01, 0x06, // Flags AD structure.
    0x17, 0x21, // Service Data:Length 23 + AD Type 0x21
    ...kCtProvServiceUuidLe, // Little-endian UUID, 16 bytes.
    ...payload, // Six-byte format_version/model_code/mac_suffix/flags payload.
  ];
}

bool _startsWithServiceUuid(List<int> value) {
  for (var i = 0; i < kCtProvServiceUuidLe.length; i++) {
    if (value[i] != kCtProvServiceUuidLe[i]) return false;
  }
  return true;
}

/// Rebuilds a 0x09 Complete Local Name AD structure; missing/oversized names return
/// null. The parser validates name syntax.
List<int>? buildScanResponse(String? localName) {
  if (localName == null || localName.isEmpty) return null;
  final codes = localName.codeUnits;
  if (codes.length > 29) return null;
  return <int>[codes.length + 1, 0x09, ...codes];
}

/// device_name format: MODEL with 2-10 uppercase alphanumeric characters, hyphen, and
/// six uppercase hexadecimal digits.
final RegExp _ctNamePattern = RegExp(r'^([A-Z0-9]{2,10})-([0-9A-F]{6})$');

/// Reverse model-name lookup mirroring kModelCodeNames.
final Map<String, int> _modelNameToCode = {
  for (final entry in kModelCodeNames.entries) entry.value: entry.key,
};

/// Falls back to scan-response names when platforms omit Service Data. Extracts model
/// and MAC suffix but marks payload fields unreliable. Invalid names return null.
///
/// When [requireKnownModel] is true (used for Service-Data-less scanner fallback),
/// names whose model segment is not in [kModelCodeNames] return null so unrelated
/// third-party BLE peripherals (for example `ESP32-A1B2C3`) are ignored. When false
/// (used by [fillModelFromName] once CT-Prov Service Data has already authenticated
/// the device), unregistered model segments remain displayable with modelCode null.
CtDiscoveredDevice? ctInfoFromName(
  String? name, {
  bool requireKnownModel = false,
}) {
  if (name == null) return null;
  final match = _ctNamePattern.firstMatch(name);
  if (match == null) return null;
  final model = match.group(1)!;
  final macSuffix = match.group(2)!;
  final modelCode = _modelNameToCode[model];
  if (requireKnownModel && modelCode == null) return null;
  return CtDiscoveredDevice(
    formatVersion: 1,
    formatVersionSupported: true,
    payloadFieldsReliable: false,
    modelCode: modelCode,
    modelCodeName: model,
    macSuffix: macSuffix,
    advertisedName: name,
    displayName: name,
    nameSource: NameSource.scanResponse,
  );
}

/// Completes the display model from a valid advertised name when reliable Service Data
/// has an unregistered model_code. Returns a new record only when completion is
/// possible; a lagging registry should not hide a valid model name.
CtDiscoveredDevice fillModelFromName(CtDiscoveredDevice info, String? name) {
  if (info.modelCodeName != null) return info;
  final byName = ctInfoFromName(name);
  if (byName == null) return info;
  return CtDiscoveredDevice(
    formatVersion: info.formatVersion,
    formatVersionSupported: info.formatVersionSupported,
    payloadFieldsReliable: info.payloadFieldsReliable,
    modelCode: info.modelCode,
    modelCodeName: byName.modelCodeName,
    macSuffix: info.macSuffix,
    busy: info.busy,
    provisionable: info.provisionable,
    advertisedName: info.advertisedName,
    displayName: info.displayName,
    nameSource: info.nameSource,
    nameInvalid: info.nameInvalid,
  );
}
