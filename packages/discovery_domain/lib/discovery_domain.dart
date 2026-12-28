/// Discovery domain: normalized candidates across BLE, AP, and CT-Disc.
///
/// Independent of transport implementations. Adapters implement [DiscoverySource] and
/// feed normalized [DiscoveryCandidate] records into [DiscoveryRegistry]. Discovery
/// channels must stay distinct from CommunicationMode.
library;

import 'dart:async';

export 'src/composite_discovery_source.dart';

enum DiscoveryChannel { ble, accessPoint, ctDisc }

/// Channel availability: limited means degraded capability; unavailable means the
/// channel cannot be used.
enum ChannelCapability { available, limited, unavailable }

/// Single-channel readiness. [reason] is a stable localized identifier; [detail] is a
/// raw diagnostic string displayed without localization.
final class ChannelReadiness {
  const ChannelReadiness({
    required this.channel,
    required this.capability,
    required this.reason,
    this.detail,
  });

  final DiscoveryChannel channel;
  final ChannelCapability capability;

  /// Stable identifier such as poweredOff or no_wlan_adapter; available channels
  /// typically use ready.
  final String reason;

  final String? detail;
}

/// Environment report combining channel readiness and whether scanning can proceed.
final class EnvironmentCheckReport {
  const EnvironmentCheckReport({required this.channels});

  final List<ChannelReadiness> channels;

  /// At least one fully available channel permits scanning. Other limited channels do
  /// not block it; all limited/unavailable channels leave the app on self-check.
  bool get canProceed =>
      channels.any((entry) => entry.capability == ChannelCapability.available);

  /// Looks up readiness by channel, or null if the report omits it.
  ChannelReadiness? channel(DiscoveryChannel channel) {
    for (final entry in channels) {
      if (entry.channel == channel) return entry;
    }
    return null;
  }
}

/// Temporary candidate scoped to the current scan task, never persisted across tasks.
///
/// [macSuffix] is the cross-channel merge key: the final six uppercase hexadecimal MAC
/// digits. Missing/unreliable suffixes fall back to [candidateId]. The session layer
/// keeps channel handles separately.
final class DiscoveryCandidate {
  const DiscoveryCandidate({
    required this.candidateId,
    required this.channels,
    required this.provisionable,
    required this.busy,
    required this.lastSeen,
    this.lastSeenByChannel = const {},
    this.macSuffix,
    this.macAddress,
    this.serialNumber,
    this.modelHint,
    this.host,
    this.apSsid,
    this.signal,
  });

  /// Stable per-channel ID, such as the BLE platform device ID; retain the first seen
  /// value when merging.
  final String candidateId;

  /// Final six uppercase hexadecimal MAC digits, or null for unreliable payloads.
  final String? macSuffix;

  /// Full device MAC address when announced (e.g. CT-Disc `mac`), used to target
  /// cross-subnet management commands without altering cross-channel merge keys.
  final String? macAddress;

  /// Device serial number when announced (e.g. CT-Disc `sn`).
  final String? serialNumber;

  /// LAN address as announced (CT-Disc beacon `ip`); null for the radio
  /// channels. The announced port field is unreliable (devices report a
  /// loopback-bound local port), so only the address flows — consumers
  /// pick the port for the surface they open (device console/API = 443).
  final String? host;

  /// Device softAP SSID when observed over the AP channel; preserved across
  /// cross-channel merges even when another channel (e.g. CT-Disc or BLE)
  /// supplied the initial [candidateId].
  final String? apSsid;

  /// Known model name; unknown models remain visible and connectable.
  final String? modelHint;

  /// Channels on which this candidate has appeared.
  final Set<DiscoveryChannel> channels;

  /// Whether provisioning may start; BUSY must force false.
  final bool provisionable;

  /// Whether the latest record reports BUSY.
  final bool busy;

  /// Time the latest record was received.
  final DateTime lastSeen;

  /// Per-channel last-seen timestamps. A merged row is swept only when
  /// every channel leg is past its own channel TTL (CT-Disc v1.2.0 §5),
  /// so a slow-beacon channel does not expire at the faster channels'
  /// pace. Sources predating this field leave it empty and keep the
  /// legacy single-TTL sweep against [lastSeen].
  final Map<DiscoveryChannel, DateTime> lastSeenByChannel;

  /// Latest available signal hint, such as BLE RSSI in dBm; null when absent.
  final int? signal;

  /// Immutable merge/refresh copy retaining the first [candidateId].
  DiscoveryCandidate copyWith({
    String? macSuffix,
    String? macAddress,
    String? serialNumber,
    String? modelHint,
    String? host,
    String? apSsid,
    Set<DiscoveryChannel>? channels,
    bool? provisionable,
    bool? busy,
    DateTime? lastSeen,
    Map<DiscoveryChannel, DateTime>? lastSeenByChannel,
    int? signal,
  }) =>
      DiscoveryCandidate(
        candidateId: candidateId,
        macSuffix: macSuffix ?? this.macSuffix,
        macAddress: macAddress ?? this.macAddress,
        serialNumber: serialNumber ?? this.serialNumber,
        modelHint: modelHint ?? this.modelHint,
        host: host ?? this.host,
        apSsid: apSsid ?? this.apSsid,
        channels: channels ?? this.channels,
        provisionable: provisionable ?? this.provisionable,
        busy: busy ?? this.busy,
        lastSeen: lastSeen ?? this.lastSeen,
        lastSeenByChannel: lastSeenByChannel ?? this.lastSeenByChannel,
        signal: signal ?? this.signal,
      );
}

/// Shared discovery source port implemented by BLE, AP, and CT-Disc adapters and merged
/// through [DiscoveryRegistry].
abstract interface class DiscoverySource {
  /// Normalized candidate stream, one record per observation before cross-channel
  /// merge.
  Stream<DiscoveryCandidate> get candidates;

  /// Starts scanning; a no-op when already started.
  Future<void> start();

  /// Stops scanning and releases subscriptions; a no-op when already stopped.
  Future<void> stop();
}

/// A discovery source that serves exactly one [DiscoveryChannel]; every
/// channel adapter is one. [CompositeDiscoverySource] reads [channel] to
/// report a failed start per channel, so the UI can name the channel that
/// is not scanning. It is a subtype of [DiscoverySource] (a single-channel
/// source is a discovery source), which also keeps Dart's `is` promotion
/// working at call sites.
abstract interface class ChannelDiscoverySource implements DiscoverySource {
  /// The one channel this source's candidates arrive on.
  DiscoveryChannel get channel;
}

/// Merges candidates by macSuffix, falling back to candidateId. Callers drive expiry
/// through [sweepExpired] at their scan cadence.
final class DiscoveryRegistry {
  final Map<String, DiscoveryCandidate> _byKey = <String, DiscoveryCandidate>{};
  final StreamController<DiscoveryCandidate> _updates =
      StreamController<DiscoveryCandidate>.broadcast();

  /// Merged updates; each [absorb] emits the latest candidate value.
  Stream<DiscoveryCandidate> get updates => _updates.stream;

  /// Current candidates in first-seen order.
  List<DiscoveryCandidate> get snapshot =>
      List<DiscoveryCandidate>.unmodifiable(_byKey.values);

  /// Absorbs one channel record, creating a new immutable merged candidate for an
  /// existing key.
  void absorb(DiscoveryCandidate candidate) {
    final key = _keyOf(candidate);
    final existing = _byKey[key];
    final merged = existing == null ? candidate : _merge(existing, candidate);
    _byKey[key] = merged;
    _updates.add(merged);
  }

  /// Removes candidates not seen within [ttl] of [now] and returns removed records.
  /// Candidates carrying per-channel liveness expire only when every
  /// channel leg is past its own TTL — [ttlByChannel] override first,
  /// falling back to [ttl] (CT-Disc v1.2.0 §5).
  List<DiscoveryCandidate> sweepExpired(
    DateTime now, {
    Duration ttl = const Duration(seconds: 12),
    Map<DiscoveryChannel, Duration>? ttlByChannel,
  }) {
    final expired = <DiscoveryCandidate>[];
    _byKey.removeWhere((_, candidate) {
      if (_isExpired(candidate, now, ttl, ttlByChannel)) {
        expired.add(candidate);
        return true;
      }
      return false;
    });
    return expired;
  }

  /// Expire rule: per-channel liveness requires ALL legs stale (each
  /// against its own channel TTL); the legacy rule is the overall
  /// lastSeen against [ttl].
  static bool _isExpired(
    DiscoveryCandidate candidate,
    DateTime now,
    Duration ttl,
    Map<DiscoveryChannel, Duration>? ttlByChannel,
  ) {
    if (candidate.lastSeenByChannel.isEmpty) {
      return now.difference(candidate.lastSeen) > ttl;
    }
    return candidate.lastSeenByChannel.entries.every((entry) {
      final channelTtl = ttlByChannel?[entry.key] ?? ttl;
      return now.difference(entry.value) > channelTtl;
    });
  }

  String _keyOf(DiscoveryCandidate candidate) =>
      (candidate.macSuffix ?? candidate.candidateId).toUpperCase();

  /// Merge rules: retain first nonnull candidateId/macSuffix/modelHint, union channels,
  /// and use the later lastSeen. signal/host/apSsid use the latest nonnull value so
  /// DHCP and AP sightings stay current. Only BLE observations carry authoritative
  /// BUSY/PROVISIONABLE flags: non-BLE sightings (AP/CT-Disc) never clear an existing
  /// BLE BUSY or provisionable verdict.
  DiscoveryCandidate _merge(
    DiscoveryCandidate older,
    DiscoveryCandidate newer,
  ) {
    final newerHasBle = newer.channels.contains(DiscoveryChannel.ble);
    final olderHasBle = older.channels.contains(DiscoveryChannel.ble);
    final keepOlderBleStatus = olderHasBle && !newerHasBle;
    final busy = keepOlderBleStatus ? older.busy : newer.busy;
    final provisionable = keepOlderBleStatus
        ? older.provisionable
        : (newer.busy ? false : newer.provisionable);
    return older.copyWith(
      macSuffix: older.macSuffix ?? newer.macSuffix,
      macAddress: newer.macAddress ?? older.macAddress,
      serialNumber: newer.serialNumber ?? older.serialNumber,
      modelHint: older.modelHint ?? newer.modelHint,
      host: newer.host ?? older.host,
      apSsid: newer.apSsid ?? older.apSsid,
      channels: <DiscoveryChannel>{...older.channels, ...newer.channels},
      busy: busy,
      provisionable: provisionable,
      lastSeen: newer.lastSeen.isAfter(older.lastSeen)
          ? newer.lastSeen
          : older.lastSeen,
      signal: newer.signal ?? older.signal,
      lastSeenByChannel: _mergeLastSeenByChannel(older, newer),
    );
  }

  /// Union of the two per-channel liveness maps; the newer timestamp wins per
  /// channel. When either side carries per-channel timestamps, backfill any
  /// unlabeled leg from that candidate's [DiscoveryCandidate.channels] and
  /// [DiscoveryCandidate.lastSeen] so a slow-beacon channel (CT-Disc) expiring
  /// cannot evict a live BLE or AP leg.
  static Map<DiscoveryChannel, DateTime> _mergeLastSeenByChannel(
    DiscoveryCandidate older,
    DiscoveryCandidate newer,
  ) {
    if (older.lastSeenByChannel.isEmpty && newer.lastSeenByChannel.isEmpty) {
      return const {};
    }
    final merged = <DiscoveryChannel, DateTime>{};
    void recordAll(DiscoveryCandidate candidate) {
      candidate.lastSeenByChannel.forEach((channel, seen) {
        final existing = merged[channel];
        if (existing == null || seen.isAfter(existing)) {
          merged[channel] = seen;
        }
      });
      for (final channel in candidate.channels) {
        if (candidate.lastSeenByChannel.containsKey(channel)) continue;
        final existing = merged[channel];
        if (existing == null || candidate.lastSeen.isAfter(existing)) {
          merged[channel] = candidate.lastSeen;
        }
      }
    }

    recordAll(older);
    recordAll(newer);
    return merged;
  }
}
