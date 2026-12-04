/// Parsed communication.capabilities.get result.
///
/// Strict shape validation matches DeviceInfoResult: missing required fields or wrong
/// types throw protocol violations. Names pass through unchanged; the UI degrades
/// unknown sections to nonconfigurable instead of parser whitelisting.
library;

import 'package:ct_prov_core/ct_prov_core.dart';

import 'session_exception.dart';

/// Section kind values from capabilities.
enum ConfigSectionKind { network, selector, service }

/// Looks up section kind by wire name; unknown values return null for caller fallback.
ConfigSectionKind? configSectionKindFromWire(String name) {
  switch (name) {
    case 'network':
      return ConfigSectionKind.network;
    case 'selector':
      return ConfigSectionKind.selector;
    case 'service':
      return ConfigSectionKind.service;
    default:
      return null;
  }
}

/// Capability declaration for one configuration section.
final class ConfigSection {
  const ConfigSection({
    required this.name,
    required this.kind,
    required this.configurable,
    required this.scannable,
    required this.fields,
  });

  final String name;
  final ConfigSectionKind kind;

  /// False means read-only; config.set returns SECTION_NOT_SUPPORTED for writes.
  final bool configurable;

  /// True means communication.scan is supported.
  final bool scannable;

  /// Fields allowed in config.set; undeclared fields must not be submitted.
  final List<String> fields;
}

/// Capabilities: declared sections and current network section for display only.
final class CapabilitiesResult {
  const CapabilitiesResult({
    required this.sections,
    required this.currentNetwork,
  });

  final List<ConfigSection> sections;

  /// current.network; null if never configured.
  final String? currentNetwork;

  factory CapabilitiesResult.fromResponse(ProvResponse response) {
    if (!response.ok) {
      throw ProvSessionException(
        'capabilities_error',
        '${response.error?.codeName}: ${response.error?.message}',
      );
    }
    // Accept both firmware response naming conventions: full request op plus .result
    // (device.info.get.result), or the protocol examples' shortened operation
    // (communication.capabilities.result).
    const acceptedOps = {
      'communication.capabilities.result',
      'communication.capabilities.get.result',
    };
    if (!acceptedOps.contains(response.opName)) {
      throw ProvSessionException('capabilities_op', response.opName);
    }
    final sections = response.data?['sections'];
    if (sections is! List) {
      throw const ProvSessionException(
        'capabilities_shape',
        'sections must be an array',
      );
    }
    final parsed = <ConfigSection>[];
    for (final entry in sections) {
      parsed.add(_sectionFrom(entry));
    }
    String? currentNetwork;
    final current = response.data?['current'];
    if (current is Map) {
      final network = current['network'];
      if (network is! String?) {
        throw const ProvSessionException(
          'capabilities_shape',
          'current.network must be a string or null',
        );
      }
      currentNetwork = network;
    }
    return CapabilitiesResult(sections: parsed, currentNetwork: currentNetwork);
  }

  static ConfigSection _sectionFrom(Object? entry) {
    if (entry is! Map) {
      throw const ProvSessionException(
        'capabilities_shape',
        'section entry must be an object',
      );
    }
    final name = entry['name'];
    final kindName = entry['kind'];
    final configurable = entry['configurable'];
    final scannable = entry['scannable'];
    final fields = entry['fields'];
    if (name is! String || kindName is! String) {
      throw const ProvSessionException(
        'capabilities_shape',
        'section name/kind must be strings',
      );
    }
    final kind = configSectionKindFromWire(kindName);
    if (kind == null) {
      throw ProvSessionException(
          'capabilities_shape', 'unknown kind: $kindName');
    }
    if (configurable is! bool) {
      throw const ProvSessionException(
        'capabilities_shape',
        'configurable must be a boolean',
      );
    }
    if (fields == null) {
      // fields is optional, for example on read-only sections; default to an empty set.
      return ConfigSection(
        name: name,
        kind: kind,
        configurable: configurable,
        scannable: scannable is bool ? scannable : false,
        fields: const <String>[],
      );
    }
    if (fields is! List || fields.any((field) => field is! String)) {
      throw const ProvSessionException(
        'capabilities_shape',
        'fields must be an array of strings',
      );
    }
    return ConfigSection(
      name: name,
      kind: kind,
      configurable: configurable,
      scannable: scannable is bool ? scannable : false,
      fields: List<String>.from(fields),
    );
  }
}
