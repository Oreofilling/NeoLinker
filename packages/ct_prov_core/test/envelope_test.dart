import 'dart:convert';

import 'package:ct_prov_core/ct_prov_core.dart';
import 'package:test/test.dart';
import 'package:test_vectors/test_vectors.dart' as tv;

/// Golden envelope tests check decoded shapes, exact decode/encode round trips, and
/// consistent reasons for invalid inputs.
void main() {
  String reencode(ProvEnvelope envelope) => switch (envelope) {
        ProvRequest r => encodeRequest(id: r.id, op: r.opName, data: r.data),
        ProvResponse r => r.ok
            ? encodeResponse(
                id: r.id, op: r.opName, ok: true, data: r.data ?? {})
            : encodeResponse(
                id: r.id, op: r.opName, ok: false, error: r.error!),
        ProvEvent e => encodeEvent(seq: e.seq, event: e.event, data: e.data),
      };

  test('valid envelopes decode into expected shapes', () {
    for (final v in tv.kEnvelopeVectors) {
      if (v.invalidReason != null) continue;
      final e = v.expect!;
      switch (decodeEnvelope(v.wireBytes)) {
        case ProvRequest r:
          expect(e['kind'], 'request', reason: '${v.id} kind');
          expect(r.id, e['id'], reason: '${v.id} id');
          expect(r.opName, e['op'], reason: '${v.id} op');
          expect(r.data, e['data'], reason: '${v.id} data');
          if (v.id == 'env-unknown-op-request') {
            expect(r.op, isNull, reason: '${v.id} unknown op maps to null');
          } else {
            expect(r.op, isNotNull, reason: '${v.id} known op maps to an enum');
          }
        case ProvResponse r:
          expect(e['kind'], 'response', reason: '${v.id} kind');
          expect(r.id, e['id'], reason: '${v.id} id');
          expect(r.opName, e['op'], reason: '${v.id} op');
          expect(r.ok, e['ok'], reason: '${v.id} ok');
          if (r.ok) {
            // Some vectors omit data, such as uncorrelated responses; compare as an
            // empty object.
            expect(r.data, e['data'] ?? const <String, Object?>{},
                reason: '${v.id} data');
          } else {
            final wireError = e['error'] as Map;
            expect(r.error, isNotNull, reason: '${v.id} failed response requires error');
            expect(r.error!.codeName, wireError['code'],
                reason: '${v.id} raw error code');
            expect(r.error!.code!.wireName, wireError['code'],
                reason: '${v.id} error-code enum mapping');
          }
        case ProvEvent ev:
          expect(e['kind'], 'event', reason: '${v.id} kind');
          expect(ev.seq, e['seq'], reason: '${v.id} seq');
          expect(ev.event, e['event'], reason: '${v.id} event');
          expect(ev.data, e['data'], reason: '${v.id} data');
      }
    }
  });

  test('valid envelopes round-trip byte for byte', () {
    for (final v in tv.kEnvelopeVectors) {
      if (v.invalidReason != null) continue;
      expect(reencode(decodeEnvelope(v.wireBytes)), v.jsonText,
          reason: '${v.id} exact encode/decode round trip');
    }
  });

  test('invalid envelope reasons match vector annotations', () {
    for (final v in tv.kEnvelopeVectors) {
      if (v.invalidReason == null) continue;
      expect(
          () => decodeEnvelope(v.wireBytes),
          throwsA(isA<ProvEnvelopeException>()
              .having((err) => err.reason, 'reason', v.invalidReason)),
          reason: '${v.id} invalid-input reason');
    }
  });

  test('rejects truncated envelopes, missing fields, and invalid response suffixes', () {
    // An unclosed root object is malformed.
    expect(
      () => decodeEnvelope(utf8.encode('{"id":1,"op":')),
      throwsA(isA<ProvEnvelopeException>()
          .having((err) => err.reason, 'reason', 'malformed')),
    );
    // A request missing data has invalid_shape.
    expect(
      () => decodeEnvelope(utf8.encode('{"id":1,"op":"device.info.get"}')),
      throwsA(isA<ProvEnvelopeException>()
          .having((err) => err.reason, 'reason', 'invalid_shape')),
    );
    // A response op without the .result suffix has invalid_shape.
    expect(
      () => decodeEnvelope(
          utf8.encode('{"id":1,"op":"device.info.get","ok":true,"data":{}}')),
      throwsA(isA<ProvEnvelopeException>()
          .having((err) => err.reason, 'reason', 'invalid_shape')),
    );
  });

  test('all nine error wire names match the protocol', () {
    const wireNames = {
      'INVALID_MESSAGE',
      'UNSUPPORTED_VERSION',
      'UNSUPPORTED_OPERATION',
      'INVALID_ARGUMENT',
      'BUSY',
      'SECTION_NOT_SUPPORTED',
      'FIELD_NOT_SUPPORTED',
      'STORAGE_FAILED',
      'INTERNAL_ERROR',
    };
    expect(ProvErrorCode.values.map((c) => c.wireName).toSet(), wireNames);
    expect(provErrorCodeFromWire('BUSY'), ProvErrorCode.busy);
    expect(provErrorCodeFromWire('NO_SUCH_CODE'), isNull);
  });
}
