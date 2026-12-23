import 'dart:convert';

import 'package:test/test.dart';
import 'package:test_vectors/test_vectors.dart';

/// Checks golden-vector structural consistency against protocol byte offsets. Codec
/// behavior is covered in ct_prov_core; these tests pin the data itself.
void main() {
  test('advertisement vectors pin 27-byte layout, AD structure, UUID order, and offsets', () {
    for (final v in kAdvertisingVectors) {
      expect(v.advData.length, 27, reason: '${v.id} length');
      expect(v.advData.sublist(0, 3), [0x02, 0x01, 0x06], reason: '${v.id} Flags');
      expect(v.advData[3], 0x17, reason: '${v.id} Service Data Length');
      expect(v.advData[4], 0x21, reason: '${v.id} AD Type');
      expect(v.advData.sublist(5, 21), kServiceUuidLe, reason: '${v.id} little-endian UUID');
      final flags = v.advData[26];
      // Flag consistency applies only to supported format versions. Invalid BUSY
      // combinations and reserved bits have separate vector semantics.
      final payloadReliable = v.expect['formatVersionSupported'] != false &&
          v.expect['comboViolation'] == null &&
          v.expect['reservedBitsIgnored'] == null;
      if (payloadReliable) {
        expect((v.expect['busy'] as bool?) ?? false, (flags & 0x01) != 0, reason: '${v.id} BUSY bit');
        expect((v.expect['provisionable'] as bool?) ?? false, (flags & 0x02) != 0,
            reason: '${v.id} PROVISIONABLE bit');
      }
    }
    // The baseline matches the protocol section 4.2.2 example byte for byte.
    expect(kAdvertisingVectors.first.advData, [
      0x02, 0x01, 0x06, 0x17, 0x21, //
      ...kServiceUuidLe, //
      0x01, 0x01, 0xA1, 0xB2, 0xC3, 0x02,
    ]);
  });

  test('name vectors pin scan-response layout, character set, lengths, and fallback', () {
    final namePattern = RegExp(r'^[A-Z0-9-]{9,17}$');
    for (final v in kNameVectors) {
      final rsp = v.scanResponse;
      if (rsp != null) {
        expect(rsp.length, lessThanOrEqualTo(31), reason: '${v.id} 31-byte limit');
        expect(rsp[1], 0x09, reason: '${v.id} AD Type');
        expect(rsp[0], 1 + rsp.length - 2, reason: '${v.id} Length=1+N');
        final name = String.fromCharCodes(rsp.sublist(2));
        if (v.expect['invalidCharset'] == true) {
          expect(namePattern.hasMatch(name), isFalse, reason: '${v.id} invalid character set');
        } else {
          expect(name, v.expect['name'], reason: '${v.id} name readback');
          expect(namePattern.hasMatch(name), isTrue, reason: '${v.id} character set and length');
        }
      } else {
        expect(v.expect['name'], isNull, reason: '${v.id} missing scan response');
        expect(v.expect['tempDisplayName'], isNotNull, reason: '${v.id} temporary name');
        expect(v.expect['source'], 'derived');
      }
    }
  });

  test('META vectors respect the 20-byte limit and protocol layout', () {
    for (final v in kMetaVectors) {
      expect(v.meta.length, lessThanOrEqualTo(20), reason: '${v.id} 20-byte limit');
      expect(v.meta[0], 0x01, reason: '${v.id} protocol_version');
      expect(v.meta[2], v.meta.length - 3, reason: '${v.id} name_length');
      expect(String.fromCharCodes(v.meta.sublist(3)), v.expect['name'], reason: '${v.id} name');
    }
  });

  test('valid fragment vectors pin headers, frame sizes, payload_max, and totals', () {
    for (final v in kFragmentVectors) {
      final exp = v.expect;
      if (exp is! Reassembled) continue;
      final bytes = utf8.encode(exp.jsonText);
      final maxPayload = v.mtu - 3 - kFragmentHeaderSize;
      expect(v.frames.length, (bytes.length + maxPayload - 1) ~/ maxPayload, reason: '${v.id} fragment count');
      var total = 0;
      for (var i = 0; i < v.frames.length; i++) {
        final f = v.frames[i];
        expect(f.length, lessThanOrEqualTo(v.mtu - 3), reason: '${v.id} frame $i fits MTU-3');
        expect(f[0], kFragmentMagicVersion, reason: '${v.id} frame $i magic');
        expect(f[3], i, reason: '${v.id} frame $i index increments');
        expect(f[4], v.frames.length, reason: '${v.id} frame $i count');
        if (i < v.frames.length - 1) {
          expect(f.length, kFragmentHeaderSize + maxPayload, reason: '${v.id} nonfinal frame fills payload_max');
        }
        total += f.length - kFragmentHeaderSize;
      }
      expect(total, bytes.length, reason: '${v.id} total payload bytes');
      expect(total, lessThanOrEqualTo(kMaxLogicalPacketBytes), reason: '${v.id} 4096-byte limit');
      // Reassembled output matches the expected packet.
      final joined = utf8.decode(
        v.frames.expand((f) => f.sublist(kFragmentHeaderSize)).toList(growable: false),
      );
      expect(joined, exp.jsonText, reason: '${v.id} assembly readback');
    }
  });

  test('MTU 23 limit is exactly 255 frames of 15 bytes, totaling 3825 bytes', () {
    final v = kFragmentVectors.firstWhere((e) => e.id == 'frag-max-3825-mtu23');
    expect(v.frames.length, 255);
    for (final f in v.frames) {
      expect(f.length, 20, reason: 'five-byte header plus 15-byte payload equals MTU-3');
    }
    final reassembled = v.expect as Reassembled;
    expect(reassembled.jsonText.length, 3825);
  });

  test('invalid fragment vectors each exhibit their declared violation', () {
    String reasonOf(FragmentVector v) => (v.expect as Rejected).reason;
    final byReason = {for (final v in kFragmentVectors) if (v.expect is Rejected) reasonOf(v): v};
    expect(byReason.keys, containsAll([
      'bad_magic', 'unknown_packet_kind', 'out_of_order', //
      'incomplete', 'duplicate_fragment', 'header_changed', 'oversized',
    ]));

    final badMagic = byReason['bad_magic']!;
    expect(badMagic.frames.any((f) => f[0] != kFragmentMagicVersion), isTrue);

    final unknownKind = byReason['unknown_packet_kind']!;
    expect(unknownKind.frames[0][1], isNot(anyOf(0x01, 0x02, 0x03, 0x7F)));

    final outOfOrder = byReason['out_of_order']!;
    expect(outOfOrder.frames[0][3], isNot(0));

    final incomplete = byReason['incomplete']!;
    expect(incomplete.frames.length, lessThan(incomplete.frames.first[4]));

    final duplicate = byReason['duplicate_fragment']!;
    final indexes = duplicate.frames.map((f) => f[3]).toList();
    expect(indexes.toSet().length, lessThan(indexes.length));

    final headerChanged = byReason['header_changed']!;
    final counts = headerChanged.frames.map((f) => f[4]).toSet();
    expect(counts.length, greaterThan(1));

    final oversized = byReason['oversized']!;
    final total = oversized.frames.fold<int>(0, (s, f) => s + f.length - kFragmentHeaderSize);
    expect(total, greaterThan(kMaxLogicalPacketBytes));
  });

  test('envelope JSON parses into expected shapes', () {
    const knownOps = {
      'device.info.get', 'communication.capabilities.get', 'communication.scan', //
      'config.set', 'config.get', 'session.close',
    };
    const errorCodes = {
      'INVALID_MESSAGE', 'UNSUPPORTED_VERSION', 'UNSUPPORTED_OPERATION', 'INVALID_ARGUMENT', //
      'BUSY', 'SECTION_NOT_SUPPORTED', 'FIELD_NOT_SUPPORTED', 'STORAGE_FAILED', 'INTERNAL_ERROR',
    };
    final requestIds = <int>{};
    for (final v in kEnvelopeVectors) {
      if (v.invalidReason != null) {
        expect(v.expect, isNull, reason: '${v.id} invalid vector has no expectation');
        continue;
      }
      final decoded = jsonDecode(v.jsonText);
      expect(decoded, isA<Map<String, Object?>>(), reason: '${v.id} object root');
      final e = v.expect!;
      switch (e['kind'] as String) {
        case 'request':
          final id = (decoded as Map)['id'] as int;
          expect(requestIds.add(id), isTrue, reason: '${v.id} unique request ID');
          expect(decoded['op'], e['op']);
        case 'response':
          final map = decoded as Map;
          expect(map['op'], e['op']);
          expect(map['op'] as String, endsWith('.result'));
          expect(map['ok'], e['ok']);
          if (map['ok'] == false) {
            expect(errorCodes, contains((map['error'] as Map)['code']), reason: '${v.id} error code belongs to the protocol set');
          }
        case 'event':
          expect((decoded as Map)['event'], 'protocol.error');
          expect(decoded['seq'], isA<int>());
      }
      // Request op is one of the six operations or the dedicated unknown-op vector.
      if (e['kind'] == 'request') {
        expect(knownOps.contains(e['op']) || v.id == 'env-unknown-op-request', isTrue,
            reason: '${v.id} unknown op appears only in its dedicated vector');
      }
    }
  });

  test('four invalid envelope input families each demonstrate their violation', () {
    final byReason = {
      for (final v in kEnvelopeVectors)
        if (v.invalidReason != null) v.invalidReason!: v,
    };
    expect(byReason.keys, {'bom', 'not_object', 'float_int', 'trailing_garbage'});

    expect(byReason['bom']!.wireBytes.sublist(0, 3), [0xEF, 0xBB, 0xBF]);
    expect(() => jsonDecode(byReason['bom']!.jsonText), throwsFormatException);

    expect(jsonDecode(byReason['not_object']!.jsonText), isA<List>());

    expect(jsonDecode(byReason['float_int']!.jsonText)['id'], isA<double>());

    expect(() => jsonDecode(byReason['trailing_garbage']!.jsonText), throwsFormatException);
  });

  test('vector family counts and IDs remain unique', () {
    expect(kAdvertisingVectors.length, 10);
    expect(kNameVectors.length, 7);
    expect(kMetaVectors.length, 3);
    expect(kFragmentVectors.length, 12);
    expect(kEnvelopeVectors.length, 32);
    final ids = [
      ...kAdvertisingVectors.map((v) => v.id), //
      ...kNameVectors.map((v) => v.id),
      ...kMetaVectors.map((v) => v.id),
      ...kFragmentVectors.map((v) => v.id),
      ...kEnvelopeVectors.map((v) => v.id),
    ];
    expect(ids.toSet().length, ids.length, reason: 'all vector IDs are unique');
  });
}
