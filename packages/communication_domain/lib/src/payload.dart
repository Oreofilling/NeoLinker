/// Builds config.set data by filtering section values against capability fields. Call
/// [validateSection] first; this layer gates and omits fields without revalidating
/// values. Undeclared fields never enter the payload.
library;

import 'sections.dart';
import 'validation.dart';

/// Single-section payload with declared, user-supplied fields only. Omit empty
/// passwords for open networks.
Map<String, Object?> buildSectionPayload(
  ConfigSection section, {
  required List<String> declaredFields,
}) {
  switch (section) {
    case WifiSection(:final ssid, :final password, :final bssid):
      return {
        if (declaredFields.contains('ssid') && ssid.isNotEmpty) 'ssid': ssid,
        if (declaredFields.contains('password') && password.isNotEmpty)
          'password': password,
        if (declaredFields.contains('bssid') &&
            bssid != null &&
            bssid.isNotEmpty)
          'bssid': bssid,
      };
    case CellularSection(
        :final apn,
        :final username,
        :final password,
        :final pin,
        :final auth,
        :final roaming,
      ):
      return {
        if (declaredFields.contains('apn') && apn.isNotEmpty) 'apn': apn,
        if (_present(username, declaredFields, 'username'))
          'username': username,
        if (_present(password, declaredFields, 'password'))
          'password': password,
        if (_present(pin, declaredFields, 'pin')) 'pin': pin,
        if (_present(auth, declaredFields, 'auth')) 'auth': auth,
        if (roaming != null && declaredFields.contains('roaming'))
          'roaming': roaming,
      };
    case HalowSection(:final ssid, :final password, :final country):
      return {
        if (declaredFields.contains('ssid') && ssid.isNotEmpty) 'ssid': ssid,
        if (declaredFields.contains('password') && password.isNotEmpty)
          'password': password,
        if (_present(country, declaredFields, 'country')) 'country': country,
      };
    // ip_mode is sent whenever the device declares it; the addresses only
    // travel with ip_mode=static.
    case EthernetSection(:final ipMode, :final ip, :final gateway, :final netmask):
      return {
        if (declaredFields.contains('ip_mode')) 'ip_mode': ipMode,
        if (ipMode == 'static') ...{
          if (declaredFields.contains('ip') && (ip?.isNotEmpty ?? false)) 'ip': ip,
          if (declaredFields.contains('gateway') && (gateway?.isNotEmpty ?? false)) 'gateway': gateway,
          if (declaredFields.contains('netmask') && (netmask?.isNotEmpty ?? false)) 'netmask': netmask,
        },
      };
    case CommSection(:final type):
      return {
        if (declaredFields.contains('type')) 'type': type.wireName,
      };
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
      return {
        if (declaredFields.contains('enable')) 'enable': enable,
        if (declaredFields.contains('host') && host.isNotEmpty) 'host': host,
        if (declaredFields.contains('port')) 'port': port,
        if (_present(clientId, declaredFields, 'client_id'))
          'client_id': clientId,
        if (_present(username, declaredFields, 'username'))
          'username': username,
        if (_present(password, declaredFields, 'password'))
          'password': password,
        if (tls != null && declaredFields.contains('tls')) 'tls': tls,
        if (_present(topic, declaredFields, 'topic')) 'topic': topic,
        if (qos != null && declaredFields.contains('qos')) 'qos': qos,
      };
    case WebhookSection(
        :final enable,
        :final url,
        :final secret,
        :final header,
      ):
      return {
        if (declaredFields.contains('enable')) 'enable': enable,
        if (declaredFields.contains('url') && url.isNotEmpty) 'url': url,
        if (_present(secret, declaredFields, 'secret')) 'secret': secret,
        if (_present(header, declaredFields, 'header')) 'header': header,
      };
  }
}

bool _present(String? value, List<String> declared, String field) =>
    value != null && value.isNotEmpty && declared.contains(field);

/// Multi-section result: payload is config.set data; problems are grouped by section
/// name, and invalid sections are omitted.
final class ConfigPayload {
  const ConfigPayload(this.payload, this.problems);
  final Map<String, Map<String, Object?>> payload;
  final List<FieldProblem> problems;
}

/// Assembles sections using the capability [sectionFields] map. Undeclared sections are
/// rejected as SECTION_NOT_SUPPORTED.
ConfigPayload assembleConfigPayload(
  Map<String, ConfigSection> sections, {
  required Map<String, List<String>> sectionFields,
}) {
  final payload = <String, Map<String, Object?>>{};
  final problems = <FieldProblem>[];
  for (final entry in sections.entries) {
    final fields = sectionFields[entry.key];
    if (fields == null) {
      problems.add(FieldProblem(entry.key, FieldProblemCode.notDeclared));
      continue;
    }
    payload[entry.key] = buildSectionPayload(
      entry.value,
      declaredFields: fields,
    );
  }
  return ConfigPayload(payload, problems);
}
