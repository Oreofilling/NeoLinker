/// JSON request/response/event envelope codec. Enforces UTF-8 without BOM, an object
/// root, integer syntax without floating-point values, and no trailing content.
library;

import 'dart:convert' show jsonDecode, jsonEncode, utf8;

import 'ops.dart';

/// Common base for request, response, and event envelopes.
sealed class ProvEnvelope {
  const ProvEnvelope();
}

/// Request {id, op, data}; unknown operations retain their wire name with a null enum
/// mapping.
final class ProvRequest extends ProvEnvelope {
  const ProvRequest(
      {required this.id, required this.opName, required this.data});

  final int id;
  final String opName;
  final Map<String, Object?> data;

  /// Known operation enum, or null for an unknown/new operation.
  ProvOp? get op => provOpFromWire(opName);
}

/// Failed-response error object {code, message}.
final class ProvError {
  const ProvError({required this.codeName, required this.message});

  /// Raw protocol error code; unknown values pass through unchanged.
  final String codeName;
  final String message;

  /// Known error enum, or null for an unknown code.
  ProvErrorCode? get code => provErrorCodeFromWire(codeName);
}

/// Response {id, op, ok, data|error}; op always ends in .result.
final class ProvResponse extends ProvEnvelope {
  const ProvResponse({
    required this.id,
    required this.opName,
    required this.ok,
    this.data,
    this.error,
  });

  final int id;
  final String opName;
  final bool ok;
  final Map<String, Object?>? data;
  final ProvError? error;
}

/// Async event {seq, event, data}; v2.0 defines only protocol.error.
final class ProvEvent extends ProvEnvelope {
  const ProvEvent({required this.seq, required this.event, required this.data});

  final int seq;
  final String event;
  final Map<String, Object?> data;
}

/// Envelope decoding failure. reason is stable across endpoints and golden vectors:
/// bom / not_object / float_int / trailing_garbage / malformed /
/// invalid_utf8 / invalid_shape.
final class ProvEnvelopeException implements Exception {
  const ProvEnvelopeException(this.reason);

  final String reason;

  @override
  String toString() => 'ProvEnvelopeException: $reason';
}

/// Decodes one logical packet payload as a UTF-8 JSON envelope.
ProvEnvelope decodeEnvelope(List<int> wireBytes) {
  // Reject BOM at the byte layer: dart:convert utf8.decode silently strips a leading
  // BOM under WHATWG rules, so decoded text cannot detect it.
  if (wireBytes.length >= 3 &&
      wireBytes[0] == 0xEF &&
      wireBytes[1] == 0xBB &&
      wireBytes[2] == 0xBF) {
    throw const ProvEnvelopeException('bom');
  }
  final String text;
  try {
    text = utf8.decode(wireBytes);
  } on FormatException {
    throw const ProvEnvelopeException('invalid_utf8');
  }

  final start = _firstNonWhitespace(text);
  if (start < 0 || text[start] != '{') {
    // The root is not an object: array, string, number, or literal.
    throw const ProvEnvelopeException('not_object');
  }
  final end = _scanObjectEnd(text, start);
  if (end < 0) {
    throw const ProvEnvelopeException('malformed');
  }
  if (text.substring(end).trim().isNotEmpty) {
    throw const ProvEnvelopeException('trailing_garbage');
  }

  final Object? value;
  try {
    value = jsonDecode(text.substring(start, end));
  } on FormatException {
    throw const ProvEnvelopeException('malformed');
  }
  if (value is! Map<String, Object?>) {
    throw const ProvEnvelopeException('not_object');
  }

  return _decodeMap(value);
}

ProvEnvelope _decodeMap(Map<String, Object?> map) {
  // Reject floating-point representations of integers before shape checks for a precise
  // reason.
  for (final key in const ['id', 'seq']) {
    final v = map[key];
    if (v is num && v is! int) {
      throw const ProvEnvelopeException('float_int');
    }
  }

  if (map.containsKey('event')) return _decodeEvent(map);
  return _decodeRequestOrResponse(map);
}

ProvEvent _decodeEvent(Map<String, Object?> map) {
  final seq = map['seq'];
  final event = map['event'];
  final data = map['data'];
  if (seq is! int ||
      seq < 0 ||
      event is! String ||
      data is! Map<String, Object?>) {
    throw const ProvEnvelopeException('invalid_shape');
  }
  return ProvEvent(seq: seq, event: event, data: data);
}

ProvEnvelope _decodeRequestOrResponse(Map<String, Object?> map) {
  final id = map['id'];
  final op = map['op'];
  if (id is! int || id < 0 || op is! String || op.isEmpty) {
    throw const ProvEnvelopeException('invalid_shape');
  }
  if (map.containsKey('ok')) return _decodeResponse(map, id, op);
  return _decodeRequest(map, id, op);
}

ProvRequest _decodeRequest(Map<String, Object?> map, int id, String op) {
  final data = map['data'];
  if (data is! Map<String, Object?>) {
    throw const ProvEnvelopeException('invalid_shape');
  }
  return ProvRequest(id: id, opName: op, data: data);
}

ProvResponse _decodeResponse(Map<String, Object?> map, int id, String op) {
  final ok = map['ok'];
  if (ok is! bool || !op.endsWith('.result')) {
    throw const ProvEnvelopeException('invalid_shape');
  }
  if (ok) {
    final data = map['data'];
    if (data != null && data is! Map<String, Object?>) {
      throw const ProvEnvelopeException('invalid_shape');
    }
    return ProvResponse(
        id: id, opName: op, ok: true, data: data as Map<String, Object?>?);
  }
  final error = map['error'];
  if (error is! Map<String, Object?>) {
    throw const ProvEnvelopeException('invalid_shape');
  }
  final code = error['code'];
  final message = error['message'];
  if (code is! String || message is! String) {
    throw const ProvEnvelopeException('invalid_shape');
  }
  return ProvResponse(
    id: id,
    opName: op,
    ok: false,
    error: ProvError(codeName: code, message: message),
  );
}

/// Index of the first non-whitespace character, or -1 for whitespace only.
int _firstNonWhitespace(String s) {
  for (var i = 0; i < s.length; i++) {
    if (s[i].trim().isNotEmpty) return i;
  }
  return -1;
}

/// Scans from an opening brace to one past its matching close. Returns -1 for
/// mismatched or unclosed brackets outside strings; escapes and quoted brackets do not
/// affect nesting.
int _scanObjectEnd(String s, int start) {
  var depth = 0;
  var inString = false;
  var escaped = false;
  for (var i = start; i < s.length; i++) {
    final c = s[i];
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (c == r'\') {
        escaped = true;
      } else if (c == '"') {
        inString = false;
      }
      continue;
    }
    if (c == '"') {
      inString = true;
    } else if (c == '{' || c == '[') {
      depth++;
    } else if (c == '}' || c == ']') {
      depth--;
      if (depth == 0) return i + 1;
      if (depth < 0) return -1;
    }
  }
  return -1;
}

/// Encodes compact request JSON in protocol key order: id, op, data.
String encodeRequest({
  required int id,
  required String op,
  required Map<String, Object?> data,
}) =>
    jsonEncode({'id': id, 'op': op, 'data': data});

/// Encodes responses: ok true includes data, defaulting to an empty object; ok false
/// requires [error]. Never emit both data and error.
String encodeResponse({
  required int id,
  required String op,
  required bool ok,
  Map<String, Object?>? data,
  ProvError? error,
}) {
  if (ok) {
    if (error != null) {
      throw ArgumentError('error must be null when ok is true');
    }
    return jsonEncode({
      'id': id, 'op': op, 'ok': true, //
      'data': data ?? const <String, Object?>{},
    });
  }
  final err = error;
  if (err == null) {
    throw ArgumentError('error is required when ok is false');
  }
  return jsonEncode({
    'id': id, 'op': op, 'ok': false, //
    'error': {'code': err.codeName, 'message': err.message},
  });
}

/// Encodes events in key order: seq, event, data.
String encodeEvent({
  required int seq,
  required String event,
  required Map<String, Object?> data,
}) =>
    jsonEncode({'seq': seq, 'event': event, 'data': data});
