import 'package:ble_adapter/ble_adapter.dart';
import 'package:test/test.dart';
import 'package:test_vectors/test_vectors.dart' as tv;

/// Golden-vector discovery tests cover the 27-byte advertisement, scan-response name,
/// and META parsing contracts.
void main() {
  test('advertisement vectors parse into the expected fields', () {
    for (final v in tv.kAdvertisingVectors) {
      final dev = parseAdvertisingData(v.advData);
      expect(dev, isNotNull, reason: '${v.id} valid advertisement must parse');
      final e = v.expect;
      expect(dev!.formatVersion, e['formatVersion'],
          reason: '${v.id} format_version');
      if (e['formatVersionSupported'] == false) {
        // Unsupported format_version stops payload interpretation.
        expect(dev.formatVersionSupported, isFalse, reason: '${v.id} unsupported format flag');
        expect(dev.payloadFieldsReliable, isFalse, reason: '${v.id} payload marked unreliable');
        expect(dev.macSuffix, isNull, reason: '${v.id} mac_suffix remains uninterpreted');
        continue;
      }
      expect(dev.formatVersionSupported, isTrue, reason: '${v.id} supported format flag');
      expect(dev.modelCode, e['modelCode'], reason: '${v.id} model_code');
      expect(dev.macSuffix, e['macSuffix'], reason: '${v.id} mac_suffix');
      if (e['modelCodeName'] != null) {
        expect(dev.modelCodeName, e['modelCodeName'], reason: '${v.id} known model name');
      } else {
        expect(dev.modelCodeKnown, isFalse, reason: '${v.id} unknown model remains accepted');
      }
      expect(dev.busy, e['busy'], reason: '${v.id} BUSY bit');
      expect(dev.provisionable, e['provisionable'],
          reason: '${v.id} PROVISIONABLE bit');
    }
  });

  test('invalid advertisement length, AD structure, or UUID returns null', () {
    expect(parseAdvertisingData([]), isNull, reason: 'empty advertisement');
    expect(parseAdvertisingData([0x02, 0x01, 0x06]), isNull, reason: 'too short');
    final baseline = tv.kAdvertisingVectors.first.advData;
    expect(parseAdvertisingData([...baseline, 0x00]), isNull, reason: 'length is not 27');
    final wrongUuid = List<int>.of(baseline)..[5] = 0xFF;
    expect(parseAdvertisingData(wrongUuid), isNull, reason: 'UUID mismatch');
  });

  test('scan-response vectors produce the expected names', () {
    for (final v in tv.kNameVectors) {
      final base = parseAdvertisingData(tv.kAdvertisingVectors.first.advData)!;
      final dev = applyScanResponse(base, v.scanResponse);
      final e = v.expect;
      if (e['name'] != null) {
        expect(dev.advertisedName, e['name'], reason: '${v.id} advertised name');
        expect(dev.nameSource, NameSource.scanResponse, reason: '${v.id} name source');
      } else {
        expect(dev.advertisedName, isNull, reason: '${v.id} no advertised name');
        expect(dev.displayName, e['tempDisplayName'], reason: '${v.id} temporary name fallback');
        expect(dev.nameSource, NameSource.derived, reason: '${v.id} name source');
      }
      // Display names stay nonempty; absent/invalid advertised names use a temporary
      // name.
      expect(dev.displayName, e['name'] ?? e['tempDisplayName'],
          reason: '${v.id} display name');
      if (e['invalidCharset'] == true) {
        expect(dev.nameInvalid, isTrue, reason: '${v.id} invalid character-set flag');
      }
    }
  });

  test('META vectors parse and check name consistency', () {
    final base = parseAdvertisingData(tv.kAdvertisingVectors.first.advData)!;
    // Each META vector has its own corresponding scan-response name.
    final rspById = {
      'meta-baseline': tv.kNameVectors[0].scanResponse,
      'meta-max-20':
          tv.kNameVectors.firstWhere((n) => n.id == 'name-max-17').scanResponse,
      'meta-name-mismatch': tv.kNameVectors[0].scanResponse,
    };
    for (final v in tv.kMetaVectors) {
      final meta = parseMeta(v.meta);
      final e = v.expect;
      expect(meta, isNotNull, reason: '${v.id} META must parse');
      expect(meta!.protocolVersion, e['protocolVersion'],
          reason: '${v.id} protocol version');
      expect(meta.busy, e['busy'], reason: '${v.id} BUSY');
      expect(meta.provisionable, e['provisionable'],
          reason: '${v.id} PROVISIONABLE');
      expect(meta.name, e['name'], reason: '${v.id} name');
      final advertisedName =
          applyScanResponse(base, rspById[v.id]).advertisedName;
      expect(meta.matches(advertisedName), e['matchesScanResponse'],
          reason: '${v.id} advertised-name consistency');
    }
  });

  test('invalid META returns null', () {
    expect(parseMeta([]), isNull, reason: 'empty');
    expect(parseMeta([0x02, 0x00, 0x01, 0x41]), isNull, reason: 'unsupported protocol version');
    expect(parseMeta([0x01, 0x00, 0x05, 0x41]), isNull,
        reason: 'name_length does not match actual length');
  });
}
