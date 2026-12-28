/// Schema validation counts UTF-8 bytes. Nonempty undeclared fields produce notDeclared
/// rather than silently discarding input.
library;

import 'dart:convert';

import 'sections.dart';

/// Field problem codes; field locates the annotation and code selects UI copy.
enum FieldProblemCode {
  /// Nonempty undeclared field; a device would reject it as FIELD_NOT_SUPPORTED.
  notDeclared,

  /// Required field is empty.
  required,

  /// Below minimum length or value.
  tooShort,

  /// Above maximum length or value.
  tooLong,

  /// Invalid format, such as bssid, country, pin, topic, URL, or header.
  invalidFormat,

  /// Outside the allowed enum or range, such as auth, port, qos, or comm.type.
  invalidValue,
}

/// One field problem with diagnostic detail about actual/expected values.
final class FieldProblem {
  const FieldProblem(this.field, this.code, [this.detail = '']);
  final String field;
  final FieldProblemCode code;
  final String detail;

  @override
  bool operator ==(Object other) =>
      other is FieldProblem &&
      other.field == field &&
      other.code == code &&
      other.detail == detail;

  @override
  int get hashCode => Object.hash(field, code, detail);

  @override
  String toString() => '$field:${code.name}$detail';
}

int _bytes(String value) => utf8.encode(value).length;

/// Embedded NUL bytes prematurely truncate C-string buffers on firmware.
FieldProblem? _nulCheck(String field, String value) =>
    value.contains('\u0000')
        ? FieldProblem(field, FieldProblemCode.invalidFormat, 'nul')
        : null;

/// Nonempty undeclared values yield notDeclared; empty values count as omitted.
List<FieldProblem> _gate(String field, String value, List<String> declared) =>
    value.isEmpty || declared.contains(field)
        ? const []
        : [FieldProblem(field, FieldProblemCode.notDeclared)];

/// Checks a nonempty string's length after declaration has been verified.
FieldProblem? _length(String field, String value, int min, int max) {
  final length = _bytes(value);
  if (length < min) {
    return FieldProblem(field, FieldProblemCode.tooShort, '$length<$min');
  }
  if (length > max) {
    return FieldProblem(field, FieldProblemCode.tooLong, '$length>$max');
  }
  return null;
}

/// Passwords: empty means omitted for open/anonymous access; otherwise 8-63 bytes.
List<FieldProblem> _wifiPassword(
  String field,
  String value,
  List<String> declared,
) =>
    _gate(field, value, declared).isNotEmpty
        ? _gate(field, value, declared)
        : [
            if (value.isNotEmpty) ...[
              if (_nulCheck(field, value) case final problem?) problem,
              if (_length(field, value, 8, 63) case final problem?) problem,
            ],
          ];

/// Optional string: omit null/empty; otherwise check declaration, NUL, and length.
List<FieldProblem> _optional(
  String field,
  String? value,
  int max,
  List<String> declared,
) =>
    value == null || value.isEmpty
        ? const []
        : [
            ..._gate(field, value, declared),
            if (declared.contains(field)) ...[
              if (_nulCheck(field, value) case final problem?) problem,
              if (_length(field, value, 1, max) case final problem?) problem,
            ],
          ];

/// Required string: empty yields required; otherwise check declaration, NUL, and length.
List<FieldProblem> _required(
  String field,
  String value,
  int max,
  List<String> declared,
) =>
    [
      if (value.isEmpty)
        FieldProblem(field, FieldProblemCode.required)
      else ...[
        ..._gate(field, value, declared),
        if (declared.contains(field)) ...[
          if (_nulCheck(field, value) case final problem?) problem,
          if (_length(field, value, 1, max) case final problem?) problem,
        ],
      ],
    ];

const _bssidPattern = r'^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$';
const _countryPattern = r'^[A-Z]{2}$';
const _pinPattern = r'^\d{4,8}$';
const _ipv4Pattern = r'^(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}$';
const _authValues = {'none', 'pap', 'chap', 'pap_or_chap'};
const _ipModeValues = {'dhcp', 'static'};

/// Validates one section against [declaredFields]. [declaredNetworks] supplies allowed
/// type values for the comm section only.
List<FieldProblem> validateSection(
  ConfigSection section, {
  required List<String> declaredFields,
  Set<String> declaredNetworks = const {},
}) {
  switch (section) {
    case WifiSection(:final ssid, :final password, :final bssid):
      return [
        ..._required('ssid', ssid, 31, declaredFields),
        ..._wifiPassword('password', password, declaredFields),
        if (bssid != null && bssid.isNotEmpty) ...[
          ..._gate('bssid', bssid, declaredFields),
          if (declaredFields.contains('bssid') &&
              !RegExp(_bssidPattern).hasMatch(bssid))
            const FieldProblem('bssid', FieldProblemCode.invalidFormat),
        ],
      ];
    case CellularSection(
        :final apn,
        :final username,
        :final password,
        :final pin,
        :final auth,
        :final roaming,
      ):
      return [
        // An undeclared APN is optional for automatic SIMs; a declared APN is required.
        // Firmware stores apn[32], username[64], password[64] with 1B NUL terminator.
        if (declaredFields.contains('apn'))
          ..._required('apn', apn, 31, declaredFields)
        else if (apn.isNotEmpty)
          ..._gate('apn', apn, declaredFields),
        ..._optional('username', username, 63, declaredFields),
        ..._optional('password', password, 63, declaredFields),
        if (pin != null && pin.isNotEmpty) ...[
          ..._gate('pin', pin, declaredFields),
          if (declaredFields.contains('pin') &&
              !RegExp(_pinPattern).hasMatch(pin))
            const FieldProblem('pin', FieldProblemCode.invalidFormat),
        ],
        if (auth != null && auth.isNotEmpty) ...[
          ..._gate('auth', auth, declaredFields),
          if (declaredFields.contains('auth') && !_authValues.contains(auth))
            const FieldProblem('auth', FieldProblemCode.invalidValue),
        ],
        if (roaming != null) ..._gate('roaming', '$roaming', declaredFields),
      ];
    case HalowSection(:final ssid, :final password, :final country):
      return [
        // Firmware stores halow_ssid[32] (31 bytes + NUL).
        ..._required('ssid', ssid, 31, declaredFields),
        ..._wifiPassword('password', password, declaredFields),
        if (country != null && country.isNotEmpty) ...[
          ..._gate('country', country, declaredFields),
          if (declaredFields.contains('country') &&
              !RegExp(_countryPattern).hasMatch(country))
            const FieldProblem('country', FieldProblemCode.invalidFormat),
        ],
      ];
    case EthernetSection(:final ipMode, :final ip, :final gateway, :final netmask):
      return [
        if (declaredFields.contains('ip_mode') && !_ipModeValues.contains(ipMode))
          const FieldProblem('ip_mode', FieldProblemCode.invalidValue),
        if (ipMode == 'static')
          // static needs all three declared addresses, each a valid dotted quad.
          for (final (field, value) in [
            ('ip', ip),
            ('gateway', gateway),
            ('netmask', netmask),
          ]) ...[
            if (value == null || value.isEmpty) ...[
              if (declaredFields.contains(field))
                FieldProblem(field, FieldProblemCode.required),
            ] else ...[
              ..._gate(field, value, declaredFields),
              if (declaredFields.contains(field)) ...[
                if (_length(field, value, 1, 15) case final problem?) problem,
                if (!RegExp(_ipv4Pattern).hasMatch(value))
                  FieldProblem(field, FieldProblemCode.invalidFormat),
              ],
            ],
          ],
      ];
    case CommSection(:final type):
      final wire = type.wireName;
      return [
        if (!declaredFields.contains('type'))
          const FieldProblem('type', FieldProblemCode.notDeclared)
        else if (!declaredNetworks.contains(wire))
          // type must name a network section declared in capabilities.
          FieldProblem('type', FieldProblemCode.invalidValue, wire),
      ];
    case MqttSection(
        :final enable,
        :final host,
        :final port,
        :final clientId,
        :final username,
        :final password,
        :final tls,
        :final topic,
        :final qos,
      ):
      return [
        if (!declaredFields.contains('enable'))
          const FieldProblem('enable', FieldProblemCode.notDeclared),
        if (enable)
          ..._required('host', host, 127, declaredFields)
        else
          ..._optional('host', host, 127, declaredFields),
        if (!declaredFields.contains('port'))
          const FieldProblem('port', FieldProblemCode.notDeclared)
        else if (port < 1 || port > 65535)
          FieldProblem('port', FieldProblemCode.invalidValue, '$port'),
        ..._optional('client_id', clientId, 63, declaredFields),
        ..._optional('username', username, 63, declaredFields),
        ..._optional('password', password, 127, declaredFields),
        if (tls != null && !declaredFields.contains('tls'))
          const FieldProblem('tls', FieldProblemCode.notDeclared),
        if (topic != null && topic.isNotEmpty) ...[
          ..._gate('topic', topic, declaredFields),
          if (declaredFields.contains('topic')) ...[
            if (_length('topic', topic, 1, 127) case final problem?) problem,
            if (_nulCheck('topic', topic) case final problem?)
              problem
            else if (topic.contains('+') || topic.contains('#'))
              const FieldProblem('topic', FieldProblemCode.invalidFormat),
          ],
        ],
        if (qos != null) ...[
          if (!declaredFields.contains('qos'))
            const FieldProblem('qos', FieldProblemCode.notDeclared)
          else if (qos < 0 || qos > 2)
            FieldProblem('qos', FieldProblemCode.invalidValue, '$qos'),
        ],
      ];
    case WebhookSection(:final enable, :final url, :final secret, :final header):
      return [
        if (!declaredFields.contains('enable'))
          const FieldProblem('enable', FieldProblemCode.notDeclared),
        if (url.isEmpty) ...[
          if (enable && declaredFields.contains('url'))
            const FieldProblem('url', FieldProblemCode.required),
        ] else ...[
          ..._gate('url', url, declaredFields),
          if (declaredFields.contains('url')) ...[
            if (_length('url', url, 1, 255) case final problem?) problem,
            if (_nulCheck('url', url) case final problem?)
              problem
            else if (!_isHttpUrl(Uri.tryParse(url)))
              const FieldProblem('url', FieldProblemCode.invalidFormat),
          ],
        ],
        ..._optional('secret', secret, 127, declaredFields),
        if (header != null && header.isNotEmpty) ...[
          ..._gate('header', header, declaredFields),
          if (declaredFields.contains('header')) ...[
            if (_length('header', header, 1, 255) case final problem?) problem,
            if (_nulCheck('header', header) case final problem?)
              problem
            else if (!header.contains(':') ||
                header.split(':').first.trim().isEmpty)
              const FieldProblem('header', FieldProblemCode.invalidFormat),
          ],
        ],
      ];
  }
}

bool _isHttpUrl(Uri? uri) =>
    uri != null &&
    (uri.isScheme('http') || uri.isScheme('https')) &&
    uri.host.isNotEmpty;
