/// Discovery vectors for 27-byte advertisements, scan-response names, and META. Bytes
/// match protocol section 4 UUID order, offsets, and examples.
library;

/// Advertisement vector; expect is the client's parsed record. modelCodeName appears
/// only for registered models; unknown models remain parseable/connectable.
final class AdvertisingVector {
  const AdvertisingVector({
    required this.id,
    required this.description,
    required this.advData,
    required this.expect,
  });

  final String id;
  final String description;
  final List<int> advData;
  final Map<String, Object?> expect;
}

/// Name vector; null scanResponse simulates a missing name. expect.tempDisplayName uses
/// model_code and mac_suffix.
final class NameVector {
  const NameVector({
    required this.id,
    required this.description,
    this.scanResponse,
    required this.expect,
  });

  final String id;
  final String description;
  final List<int>? scanResponse;
  final Map<String, Object?> expect;
}

/// META binary vectors, at most 20 bytes.
final class MetaVector {
  const MetaVector({
    required this.id,
    required this.description,
    required this.meta,
    required this.expect,
  });

  final String id;
  final String description;
  final List<int> meta;
  final Map<String, Object?> expect;
}

/// Little-endian advertisement bytes for CT-Prov service UUID
/// `7B1E0001-9D5B-4B5B-8F6D-2A4C0B7E0100`.
const List<int> kServiceUuidLe = [
  0x00, 0x01, 0x7E, 0x0B, 0x4C, 0x2A, 0x6D, 0x8F, //
  0x5B, 0x4B, 0x5B, 0x9D, 0x01, 0x00, 0x1E, 0x7B,
];

/// Builds Advertising Data: flags 02 01 06, AD header 17 21, little-endian UUID, and
/// six protocol bytes.
List<int> _adv({
  required int formatVersion,
  required int modelCode,
  required List<int> macSuffix,
  required int flags,
}) => [
  0x02, 0x01, 0x06, 0x17, 0x21, ...kServiceUuidLe, //
  formatVersion, modelCode, ...macSuffix, flags,
];

/// Builds Complete Local Name scan response with length equal to one plus name bytes.
List<int> _scanRsp(String name) => [1 + name.length, 0x09, ...name.codeUnits];

/// Builds META from protocol_version, flags, name_length, and ASCII name.
List<int> _meta({required int flags, required String name}) =>
    [0x01, flags, name.length, ...name.codeUnits];

final List<AdvertisingVector> kAdvertisingVectors = [
  AdvertisingVector(
    id: 'adv-baseline-ne101',
    description: 'Exact protocol advertisement example: NE101 / A1B2C3 / PROVISIONABLE',
    advData: _adv(formatVersion: 0x01, modelCode: 0x01, macSuffix: [0xA1, 0xB2, 0xC3], flags: 0x02),
    expect: {
      'formatVersion': 1,
      'modelCode': 0x01,
      'modelCodeName': 'NE101',
      'macSuffix': 'A1B2C3',
      'busy': false,
      'provisionable': true,
    },
  ),
  AdvertisingVector(
    id: 'adv-ne301',
    description: 'NE301 model code / 84C102 / PROVISIONABLE',
    advData: _adv(formatVersion: 0x01, modelCode: 0x02, macSuffix: [0x84, 0xC1, 0x02], flags: 0x02),
    expect: {
      'formatVersion': 1,
      'modelCode': 0x02,
      'modelCodeName': 'NE301',
      'macSuffix': '84C102',
      'busy': false,
      'provisionable': true,
    },
  ),
  AdvertisingVector(
    id: 'adv-ne503',
    description: 'NE503 model code 0x03 / A1B2C3 / PROVISIONABLE',
    advData: _adv(formatVersion: 0x01, modelCode: 0x03, macSuffix: [0xA1, 0xB2, 0xC3], flags: 0x02),
    expect: {
      'formatVersion': 1,
      'modelCode': 0x03,
      'modelCodeName': 'NE503',
      'macSuffix': 'A1B2C3',
      'busy': false,
      'provisionable': true,
    },
  ),
  AdvertisingVector(
    id: 'adv-ek410',
    description: 'EK410 firmware CT_PROV_MODEL_CODE 0x04 / A1B2C3 / PROVISIONABLE',
    advData: _adv(formatVersion: 0x01, modelCode: 0x04, macSuffix: [0xA1, 0xB2, 0xC3], flags: 0x02),
    expect: {
      'formatVersion': 1,
      'modelCode': 0x04,
      'modelCodeName': 'EK410',
      'macSuffix': 'A1B2C3',
      'busy': false,
      'provisionable': true,
    },
  ),
  AdvertisingVector(
    id: 'adv-ne302',
    description: 'NE302 model code 0x05 / A1B2C3 / PROVISIONABLE',
    advData: _adv(formatVersion: 0x01, modelCode: 0x05, macSuffix: [0xA1, 0xB2, 0xC3], flags: 0x02),
    expect: {
      'formatVersion': 1,
      'modelCode': 0x05,
      'modelCodeName': 'NE302',
      'macSuffix': 'A1B2C3',
      'busy': false,
      'provisionable': true,
    },
  ),
  AdvertisingVector(
    id: 'adv-unknown-model',
    description: 'Unknown model_code 0x3C remains visible, parseable, and connectable',
    advData: _adv(formatVersion: 0x01, modelCode: 0x3C, macSuffix: [0xA1, 0xB2, 0xC3], flags: 0x02),
    expect: {
      'formatVersion': 1,
      'modelCode': 0x3C,
      'modelCodeKnown': false,
      'macSuffix': 'A1B2C3',
      'busy': false,
      'provisionable': true,
    },
  ),
  AdvertisingVector(
    id: 'adv-busy',
    description: 'BUSY=1 disables provisioning and automatic connection',
    advData: _adv(formatVersion: 0x01, modelCode: 0x01, macSuffix: [0xA1, 0xB2, 0xC3], flags: 0x01),
    expect: {
      'formatVersion': 1,
      'modelCode': 0x01,
      'modelCodeName': 'NE101',
      'macSuffix': 'A1B2C3',
      'busy': true,
      'provisionable': false,
    },
  ),
  AdvertisingVector(
    id: 'adv-busy-combo-invalid',
    description: 'Invalid BUSY and PROVISIONABLE combination must disable provisioning',
    advData: _adv(formatVersion: 0x01, modelCode: 0x01, macSuffix: [0xA1, 0xB2, 0xC3], flags: 0x03),
    expect: {
      'formatVersion': 1,
      'modelCode': 0x01,
      'modelCodeName': 'NE101',
      'macSuffix': 'A1B2C3',
      'busy': true,
      'provisionable': false,
      'comboViolation': true,
    },
  ),
  AdvertisingVector(
    id: 'adv-reserved-bits',
    description: 'Reserved flag bits set in 0xFE are ignored by the client',
    advData: _adv(formatVersion: 0x01, modelCode: 0x01, macSuffix: [0xA1, 0xB2, 0xC3], flags: 0xFE),
    expect: {
      'formatVersion': 1,
      'modelCode': 0x01,
      'modelCodeName': 'NE101',
      'macSuffix': 'A1B2C3',
      'busy': false,
      'provisionable': true,
      'reservedBitsIgnored': true,
    },
  ),
  AdvertisingVector(
    id: 'adv-not-provisionable',
    description: 'flags=0 is neither busy nor provisionable and remains visible',
    advData: _adv(formatVersion: 0x01, modelCode: 0x01, macSuffix: [0xA1, 0xB2, 0xC3], flags: 0x00),
    expect: {
      'formatVersion': 1,
      'modelCode': 0x01,
      'modelCodeName': 'NE101',
      'macSuffix': 'A1B2C3',
      'busy': false,
      'provisionable': false,
    },
  ),
  AdvertisingVector(
    id: 'adv-unsupported-format',
    description: 'Unsupported format 0x02 stops field parsing but allows service-based connection',
    advData: _adv(formatVersion: 0x02, modelCode: 0x01, macSuffix: [0xA1, 0xB2, 0xC3], flags: 0x02),
    expect: {
      'formatVersion': 2,
      'formatVersionSupported': false,
      'payloadFieldsReliable': false,
    },
  ),
];

final List<NameVector> kNameVectors = [
  NameVector(
    id: 'name-baseline',
    description: 'Exact protocol name example: NE101-A1B2C3, 12 bytes',
    scanResponse: _scanRsp('NE101-A1B2C3'),
    expect: {'name': 'NE101-A1B2C3', 'modelPrefix': 'NE101', 'macSuffix': 'A1B2C3'},
  ),
  NameVector(
    id: 'name-ek410',
    description: 'EK410 advertised name uses EK410-<MAC6>',
    scanResponse: _scanRsp('EK410-A1B2C3'),
    expect: {'name': 'EK410-A1B2C3', 'modelPrefix': 'EK410', 'macSuffix': 'A1B2C3'},
  ),
  NameVector(
    id: 'name-ne302',
    description: 'NE302 advertised name uses NE302-<MAC6>',
    scanResponse: _scanRsp('NE302-A1B2C3'),
    expect: {'name': 'NE302-A1B2C3', 'modelPrefix': 'NE302', 'macSuffix': 'A1B2C3'},
  ),
  NameVector(
    id: 'name-min-9',
    description: 'Minimum nine-byte name: two model characters, hyphen, six MAC digits',
    scanResponse: _scanRsp('NE-ABCDEF'),
    expect: {'name': 'NE-ABCDEF', 'modelPrefix': 'NE', 'macSuffix': 'ABCDEF'},
  ),
  NameVector(
    id: 'name-max-17',
    description: 'Maximum 17-byte name: ten model characters, hyphen, six MAC digits',
    scanResponse: _scanRsp('NE12345678-ABCDEF'),
    expect: {'name': 'NE12345678-ABCDEF', 'modelPrefix': 'NE12345678', 'macSuffix': 'ABCDEF'},
  ),
  NameVector(
    id: 'name-missing-scanrsp',
    description: 'Missing scan response uses a derived name until an update arrives',
    scanResponse: null,
    expect: {
      'name': null,
      'tempDisplayName': 'NE101-A1B2C3',
      'source': 'derived',
    },
  ),
  NameVector(
    id: 'name-invalid-charset',
    description: 'Lowercase name violates the character set and falls back to a derived name',
    scanResponse: _scanRsp('ne101-abc123'),
    expect: {'name': null, 'tempDisplayName': 'NE101-A1B2C3', 'source': 'derived', 'invalidCharset': true},
  ),
];

final List<MetaVector> kMetaVectors = [
  MetaVector(
    id: 'meta-baseline',
    description: 'META baseline: protocol_version 1, flags, and scan-response-matching name',
    meta: _meta(flags: 0x02, name: 'NE101-A1B2C3'),
    expect: {
      'protocolVersion': 1,
      'busy': false,
      'provisionable': true,
      'name': 'NE101-A1B2C3',
      'matchesScanResponse': true,
    },
  ),
  MetaVector(
    id: 'meta-max-20',
    description: '20-byte META boundary: three header bytes and 17 name bytes fit MTU 23 read',
    meta: _meta(flags: 0x02, name: 'NE12345678-ABCDEF'),
    expect: {
      'protocolVersion': 1,
      'busy': false,
      'provisionable': true,
      'name': 'NE12345678-ABCDEF',
      'matchesScanResponse': true,
    },
  ),
  MetaVector(
    id: 'meta-name-mismatch',
    description: 'META name differing from scan response is marked as a protocol violation',
    meta: _meta(flags: 0x02, name: 'NE301-84C102'),
    expect: {
      'protocolVersion': 1,
      'busy': false,
      'provisionable': true,
      'name': 'NE301-84C102',
      'matchesScanResponse': false,
    },
  ),
];
