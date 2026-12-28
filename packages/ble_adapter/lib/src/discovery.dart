/// Parses 27-byte advertisements, scan-response names, and META. Applies protocol
/// semantics for unknown models, BUSY, reserved bits, and unsupported format versions;
/// display and connection policy belong to callers.
library;

/// Little-endian advertising bytes for service UUID
/// `7B1E0001-9D5B-4B5B-8F6D-2A4C0B7E0100`.
const List<int> kCtProvServiceUuidLe = [
  0x00,
  0x01,
  0x7E,
  0x0B,
  0x4C,
  0x2A,
  0x6D,
  0x8F,
  0x5B,
  0x4B,
  0x5B,
  0x9D,
  0x01,
  0x00,
  0x1E,
  0x7B,
];

/// Known model_code names; unknown models remain accepted with no mapped name.
/// Follows firmware CT_PROV_MODEL_CODE assignments (0x03=NE503, 0x04=EK410,
/// 0x05=NE302).
const Map<int, String> kModelCodeNames = {
  0x01: 'NE101',
  0x02: 'NE301',
  0x03: 'NE503',
  0x04: 'EK410',
  0x05: 'NE302',
};

/// Allowed name characters: A-Z, 0-9, and hyphen; length 9 to 17 bytes.
final RegExp _namePattern = RegExp(r'^[A-Z0-9-]{9,17}$');

/// Source of the device name.
enum NameSource { scanResponse, derived }

/// Discovered CT device: advertisement payload and optional scan-response name.
final class CtDiscoveredDevice {
  const CtDiscoveredDevice({
    required this.formatVersion,
    required this.formatVersionSupported,
    required this.payloadFieldsReliable,
    this.modelCode,
    this.modelCodeName,
    this.macSuffix,
    this.busy,
    this.provisionable,
    this.advertisedName,
    this.displayName,
    this.nameSource = NameSource.derived,
    this.nameInvalid = false,
  });

  final int formatVersion;
  final bool formatVersionSupported;

  /// Do not interpret payload fields for unsupported format_version values.
  final bool payloadFieldsReliable;
  final int? modelCode;

  /// Mapped model name, or null for an unknown model.
  final String? modelCodeName;
  final String? macSuffix;
  final bool? busy;
  final bool? provisionable;

  /// Complete Local Name from scan response, or null if absent/invalid.
  final String? advertisedName;

  /// Valid advertised name, otherwise a name built from model_code and mac_suffix.
  final String? displayName;
  final NameSource nameSource;
  final bool nameInvalid;

  /// Whether the model is known; unknown models still parse and can connect.
  bool get modelCodeKnown => modelCodeName != null;
}

/// Parses Advertising Data, returning null for incorrect length, AD layout, or UUID.
/// Callers should filter by service UUID first.
CtDiscoveredDevice? parseAdvertisingData(List<int> advData) {
  if (advData.length != 27) return null;
  // Flags: 02 01 06; Service Data: length 0x17, AD type 0x21, little-endian UUID.
  if (advData[0] != 0x02 || advData[1] != 0x01 || advData[2] != 0x06) {
    return null;
  }
  if (advData[3] != 0x17 || advData[4] != 0x21) return null;
  for (var i = 0; i < kCtProvServiceUuidLe.length; i++) {
    if (advData[5 + i] != kCtProvServiceUuidLe[i]) return null;
  }

  final formatVersion = advData[21];
  final supported = formatVersion == 0x01;
  if (!supported) {
    // Unsupported format versions stop payload interpretation but still allow display
    // and connection by service UUID.
    return CtDiscoveredDevice(
      formatVersion: formatVersion,
      formatVersionSupported: false,
      payloadFieldsReliable: false,
    );
  }

  final modelCode = advData[22];
  final macSuffix = advData
      .sublist(23, 26)
      .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
      .join();
  final flags = advData[26];
  // Ignore reserved bits; BUSY overrides PROVISIONABLE even for an invalid flag
  // combination.
  final busy = (flags & 0x01) != 0;
  final provisionable = !busy && (flags & 0x02) != 0;
  final modelName = kModelCodeNames[modelCode];

  return CtDiscoveredDevice(
    formatVersion: formatVersion,
    formatVersionSupported: true,
    payloadFieldsReliable: true,
    modelCode: modelCode,
    modelCodeName: modelName,
    macSuffix: macSuffix,
    busy: busy,
    provisionable: provisionable,
    displayName: _tempName(modelName, macSuffix),
  );
}

/// Applies Complete Local Name from scan response. null keeps the temporary name.
/// Returns a new record without mutating the original.
CtDiscoveredDevice applyScanResponse(
    CtDiscoveredDevice device, List<int>? scanResponse) {
  String? name;
  var invalid = false;
  if (scanResponse != null &&
      scanResponse.length >= 2 &&
      scanResponse[1] == 0x09) {
    final candidate = String.fromCharCodes(scanResponse.sublist(2));
    if (_namePattern.hasMatch(candidate)) {
      name = candidate;
    } else {
      invalid = true;
    }
  }
  return CtDiscoveredDevice(
    formatVersion: device.formatVersion,
    formatVersionSupported: device.formatVersionSupported,
    payloadFieldsReliable: device.payloadFieldsReliable,
    modelCode: device.modelCode,
    modelCodeName: device.modelCodeName,
    macSuffix: device.macSuffix,
    busy: device.busy,
    provisionable: device.provisionable,
    advertisedName: name,
    displayName: name ?? device.displayName,
    nameSource: name == null ? NameSource.derived : NameSource.scanResponse,
    nameInvalid: invalid,
  );
}

/// META characteristic contents, at most 20 bytes (protocol section 4.3).
final class CtMetaInfo {
  const CtMetaInfo({
    required this.protocolVersion,
    required this.busy,
    required this.provisionable,
    required this.name,
  });

  final int protocolVersion;
  final bool busy;
  final bool provisionable;
  final String name;

  /// META and advertised names match only when identical, as required by the protocol.
  bool matches(String? advertisedName) => advertisedName == name;
}

/// Parses META; rejects empty data, unsupported versions, and mismatched name_length.
CtMetaInfo? parseMeta(List<int> meta) {
  if (meta.length < 3 || meta.length > 20) return null;
  if (meta[0] != 0x01) return null;
  if (meta[2] != meta.length - 3) return null;
  final flags = meta[1];
  final busy = (flags & 0x01) != 0;
  return CtMetaInfo(
    protocolVersion: meta[0],
    busy: busy,
    provisionable: !busy && (flags & 0x02) != 0,
    name: String.fromCharCodes(meta.sublist(3)),
  );
}

String _tempName(String? modelName, String macSuffix) =>
    '${modelName ?? 'NE'}-$macSuffix';
