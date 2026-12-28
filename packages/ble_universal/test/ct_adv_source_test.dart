import 'package:ble_adapter/ble_adapter.dart';
import 'package:ble_universal/src/ct_adv_source.dart';
import 'package:test/test.dart';

/// NE301 advertisement fields: format_version 0x01, model_code 0x02, MAC suffix
/// AA:BB:CC, flags 0x00.
const List<int> kNe301Payload = [0x01, 0x02, 0xAA, 0xBB, 0xCC, 0x00];

void main() {
  group('buildAdvertisingData', () {
    test('stripped value (6B) reconstructs the 27-byte layout', () {
      final adv = buildAdvertisingData(kNe301Payload);
      expect(adv, isNotNull);
      final bytes = adv!;
      expect(bytes.length, 27);
      expect(bytes.sublist(0, 5), [0x02, 0x01, 0x06, 0x17, 0x21]);
      expect(bytes.sublist(5, 21), kCtProvServiceUuidLe);
      expect(bytes.sublist(21), kNe301Payload);

      final info = parseAdvertisingData(bytes);
      expect(info, isNotNull);
      expect(info!.modelCodeName, 'NE301');
      expect(info.macSuffix?.toUpperCase(), 'AABBCC');
      expect(info.formatVersionSupported, isTrue);
    });

    test('uuid-prefixed value (22B) yields the same 27 bytes', () {
      final prefixed = [...kCtProvServiceUuidLe, ...kNe301Payload];
      expect(
        buildAdvertisingData(prefixed),
        buildAdvertisingData(kNe301Payload),
      );
    });

    test('wrong uuid prefix is rejected', () {
      final wrongUuid = [...kCtProvServiceUuidLe]..[0] ^= 0xFF;
      expect(buildAdvertisingData([...wrongUuid, ...kNe301Payload]), isNull);
    });

    test('wrong lengths are rejected', () {
      expect(buildAdvertisingData(kNe301Payload.sublist(0, 5)), isNull);
      expect(buildAdvertisingData([...kNe301Payload, 0x00]), isNull);
      expect(buildAdvertisingData(const []), isNull);
    });
  });

  group('buildScanResponse', () {
    test('wraps the local name in a 0x09 AD structure', () {
      final response = buildScanResponse('NE301-AABBCC');
      expect(response, isNotNull);
      expect(response!.length, 14);
      expect(response[0], 13); // len = type(1) + name(12)
      expect(response[1], 0x09);
      expect(String.fromCharCodes(response.sublist(2)), 'NE301-AABBCC');
    });

    test('empty names yield null', () {
      expect(buildScanResponse(null), isNull);
      expect(buildScanResponse(''), isNull);
    });

    test('round-trips through applyScanResponse', () {
      final adv = buildAdvertisingData(kNe301Payload)!;
      final info = applyScanResponse(
        parseAdvertisingData(adv)!,
        buildScanResponse('NE301-AABBCC'),
      );
      expect(info.advertisedName, 'NE301-AABBCC');
      expect(info.nameInvalid, isFalse);
    });
  });

  group('ctInfoFromName', () {
    test('derives identity from a known model name', () {
      final info = ctInfoFromName('NE101-BBC6DC');
      expect(info, isNotNull);
      expect(info!.modelCode, 0x01);
      expect(info.modelCodeName, 'NE101');
      expect(info.macSuffix, 'BBC6DC');
      expect(info.displayName, 'NE101-BBC6DC');
      expect(info.advertisedName, 'NE101-BBC6DC');
      expect(info.nameSource, NameSource.scanResponse);
      // Missing advertisement payload marks payload fields unreliable.
      expect(info.payloadFieldsReliable, isFalse);
      expect(info.busy, isNull);
      expect(info.provisionable, isNull);
    });

    test('unregistered model still surfaces the model segment', () {
      final info = ctInfoFromName('XY-112233');
      expect(info, isNotNull);
      expect(info!.modelCode, isNull);
      // Display uses the name's model segment; modelCode records registry membership.
      expect(info.modelCodeName, 'XY');
      expect(info.macSuffix, '112233');
      expect(info.displayName, 'XY-112233');
    });

    test('requireKnownModel rejects unrelated peripherals while keeping CamThink models', () {
      expect(ctInfoFromName('ESP32-A1B2C3', requireKnownModel: true), isNull);
      expect(ctInfoFromName('JBL-ABCDEF', requireKnownModel: true), isNull);
      expect(ctInfoFromName('XY-112233', requireKnownModel: true), isNull);

      final ne302 = ctInfoFromName('NE302-112233', requireKnownModel: true);
      expect(ne302, isNotNull);
      expect(ne302!.modelCode, 0x05);
      expect(ne302.modelCodeName, 'NE302');

      final ne503 = ctInfoFromName('NE503-A1B2C3', requireKnownModel: true);
      expect(ne503, isNotNull);
      expect(ne503!.modelCode, 0x03);
      expect(ne503.modelCodeName, 'NE503');

      final ek410 = ctInfoFromName('EK410-A1B2C3', requireKnownModel: true);
      expect(ek410, isNotNull);
      expect(ek410!.modelCode, 0x04);
      expect(ek410.modelCodeName, 'EK410');
    });

    test('rejects non-conforming names', () {
      expect(ctInfoFromName(null), isNull);
      expect(ctInfoFromName(''), isNull);
      expect(ctInfoFromName('ne101-bbc6dc'), isNull); // Lowercase model.
      expect(ctInfoFromName('NE101-bbc6dc'), isNull); // Lowercase suffix.
      expect(ctInfoFromName('NE101-BBC6DCX'), isNull); // Seven-digit suffix.
      expect(ctInfoFromName('NE101-BBC6D'), isNull); // Five-digit suffix.
      expect(ctInfoFromName('N-BBC6DC'), isNull); // Model segment too short.
      expect(ctInfoFromName('NE101BBC6DC'), isNull); // Missing hyphen.
      expect(ctInfoFromName('NE101-P-BBC6DC'), isNull); // Two hyphens.
    });
  });

  group('fillModelFromName', () {
    // Reliable Service Data with an unregistered model_code.
    CtDiscoveredDevice parsedWithUnknownCode() {
      final adv = <int>[
        0x02, 0x01, 0x06, 0x17, 0x21, ...kCtProvServiceUuidLe, //
        0x01, 0x3C, 0xA1, 0xB2, 0xC3, 0x02,
      ];
      final info = parseAdvertisingData(adv)!;
      expect(info.modelCodeName, isNull);
      return info;
    }

    test('fills the display model from a conforming name', () {
      final filled = fillModelFromName(parsedWithUnknownCode(), 'EK410-A1B2C3');
      expect(filled.modelCodeName, 'EK410');
      // Service Data remains authoritative for payload fields.
      expect(filled.modelCode, 0x3C);
      expect(filled.macSuffix, 'A1B2C3');
      expect(filled.payloadFieldsReliable, isTrue);
    });

    test('leaves records with a known model untouched', () {
      final adv = <int>[
        0x02, 0x01, 0x06, 0x17, 0x21, ...kCtProvServiceUuidLe, //
        0x01, 0x01, 0xA1, 0xB2, 0xC3, 0x02,
      ];
      final info = parseAdvertisingData(adv)!;
      expect(identical(fillModelFromName(info, 'EK410-A1B2C3'), info), isTrue);
    });

    test('leaves records with a non-conforming name untouched', () {
      final info = parsedWithUnknownCode();
      expect(identical(fillModelFromName(info, null), info), isTrue);
      expect(identical(fillModelFromName(info, 'random'), info), isTrue);
    });
  });
}
