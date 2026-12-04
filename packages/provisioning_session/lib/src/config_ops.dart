/// Result shapes for config.set, communication.scan, and config.get.
library;

import 'package:ct_prov_core/ct_prov_core.dart';

import 'session_exception.dart';

/// Stored section names and an apply hint for display only, never polling.
final class SetConfigResult {
  const SetConfigResult({required this.stored, this.apply});

  factory SetConfigResult.fromResponse(ProvResponse response) {
    if (!response.ok) {
      throw _rejected(response);
    }
    if (response.opName != '${ProvOp.configSet.wireName}.result') {
      throw ProvSessionException('config_set_op', response.opName);
    }
    final data = response.data;
    final stored = data?['stored'];
    if (stored is! List || stored.any((entry) => entry is! String)) {
      throw const ProvSessionException(
        'config_set_shape',
        'stored must be an array of strings',
      );
    }
    final apply = data?['apply'];
    if (apply is! String?) {
      throw const ProvSessionException(
        'config_set_shape',
        'apply must be a string',
      );
    }
    return SetConfigResult(stored: List<String>.from(stored), apply: apply);
  }

  final List<String> stored;
  final String? apply;
}

/// One discovered network entry.
final class ScanNetwork {
  const ScanNetwork({
    required this.networkId,
    required this.displayName,
    required this.signal,
    this.channel,
    this.extras = const {},
  });

  factory ScanNetwork.fromWire(Map<Object?, Object?> entry) {
    final networkId = entry['network_id'];
    final displayName = entry['display_name'];
    final signal = entry['signal'];
    if (networkId is! String || displayName is! String || signal is! int) {
      throw const ProvSessionException(
        'scan_shape',
        'item requires network_id/display_name strings and int signal',
      );
    }
    final channel = entry['channel'];
    if (channel is! int?) {
      throw const ProvSessionException(
        'scan_shape',
        'channel must be an int when present',
      );
    }
    return ScanNetwork(
      networkId: networkId,
      displayName: displayName,
      signal: signal,
      channel: channel,
      // Retain declared extension fields, such as HaLow country/bandwidth_khz.
      extras: Map<String, Object?>.fromEntries(
        entry.entries
            .map(
              (e) => MapEntry(
                  e.key is String ? e.key as String : '${e.key}', e.value),
            )
            .where(
              (e) =>
                  e.key != 'network_id' &&
                  e.key != 'display_name' &&
                  e.key != 'signal' &&
                  e.key != 'channel',
            ),
      ),
    );
  }

  /// network_id, such as an SSID.
  final String networkId;
  final String displayName;

  /// dBm.
  final int signal;
  final int? channel;

  /// Other declared fields, such as a HaLow entry's country.
  final Map<String, Object?> extras;
}

/// One page of communication.scan entries and its cursor.
final class ScanNetworksResult {
  const ScanNetworksResult({
    required this.section,
    required this.items,
    required this.more,
    required this.cursor,
  });

  factory ScanNetworksResult.fromResponse(ProvResponse response) {
    if (!response.ok) {
      throw _rejected(response);
    }
    if (response.opName != '${ProvOp.communicationScan.wireName}.result') {
      throw ProvSessionException('scan_op', response.opName);
    }
    final data = response.data;
    final section = data?['section'];
    final items = data?['items'];
    final more = data?['more'];
    final cursor = data?['cursor'];
    if (section is! String) {
      throw const ProvSessionException(
        'scan_shape',
        'section must be a string',
      );
    }
    if (items is! List || items.any((entry) => entry is! Map)) {
      throw const ProvSessionException(
        'scan_shape',
        'items must be an array of objects',
      );
    }
    if (more is! bool || cursor is! String) {
      throw const ProvSessionException(
        'scan_shape',
        'more must be bool and cursor must be string',
      );
    }
    return ScanNetworksResult(
      section: section,
      items: [
        for (final entry in items)
          ScanNetwork.fromWire(entry.cast<Object?, Object?>()),
      ],
      more: more,
      cursor: cursor,
    );
  }

  final String section;
  final List<ScanNetwork> items;

  /// When true, [cursor] identifies the next page; it is opaque and valid only for this
  /// connection.
  final bool more;
  final String cursor;
}

/// Maps ok:false to a lowercase snake_case reason for UI branching. Preserve the raw
/// message and uppercase device error code for diagnostics.
ProvSessionException _rejected(ProvResponse response) {
  final error = response.error;
  final code = error?.codeName ?? 'UNKNOWN';
  return ProvSessionException(
    code.toLowerCase(),
    '$code: ${error?.message ?? ''}',
  );
}
