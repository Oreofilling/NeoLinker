/// BLE discovery source mapping UniversalCtScanner records into domain candidates.
///
/// Implements the shared [DiscoverySource] port also used by AP and CT-Disc sources.
library;

import 'dart:async';

import 'package:discovery_domain/discovery_domain.dart';

import 'environment_check.dart';
import 'universal_ct_scanner.dart';

/// Maps BLE readiness: ready to available, transient to limited, and
/// powered-off/unauthorized/unsupported to unavailable. [CtBleReadiness] enum names are
/// stable UI reason identifiers.
ChannelReadiness bleChannelReadiness(CtEnvironmentReport report) =>
    ChannelReadiness(
      channel: DiscoveryChannel.ble,
      capability: switch (report.readiness) {
        CtBleReadiness.ready => ChannelCapability.available,
        CtBleReadiness.transient => ChannelCapability.limited,
        CtBleReadiness.poweredOff ||
        CtBleReadiness.unauthorized ||
        CtBleReadiness.unsupported => ChannelCapability.unavailable,
      },
      reason: report.readiness.name,
      detail: report.detail,
    );

/// Normalizes one BLE scan record into a discovery candidate.
///
/// Unreliable or unsupported payloads default to busy false and provisionable true:
/// unknown data must not hide or reject devices. Known BUSY always blocks provisioning.
/// [now] is injectable for tests.
DiscoveryCandidate bleCandidateFromRecord(
  CtScanRecord record, {
  DateTime Function()? now,
}) {
  final busy = record.info.busy ?? false;
  final seen = (now ?? DateTime.now)();
  return DiscoveryCandidate(
    candidateId: record.deviceId,
    macSuffix: record.info.macSuffix?.toUpperCase(),
    modelHint: record.info.modelCodeName,
    channels: const {DiscoveryChannel.ble},
    provisionable: busy ? false : (record.info.provisionable ?? true),
    busy: busy,
    lastSeen: seen,
    lastSeenByChannel: {DiscoveryChannel.ble: seen},
    signal: record.rssi,
  );
}

/// Wraps [UniversalCtScanner], mapping its record stream into candidates.
final class BleDiscoverySource implements ChannelDiscoverySource {
  BleDiscoverySource({UniversalCtScanner? scanner, DateTime Function()? now})
    : _scanner = scanner ?? UniversalCtScanner(),
      _now = now;

  final UniversalCtScanner _scanner;
  final DateTime Function()? _now;

  @override
  DiscoveryChannel get channel => DiscoveryChannel.ble;

  @override
  Stream<DiscoveryCandidate> get candidates => _scanner.records.map(
    (record) => bleCandidateFromRecord(record, now: _now),
  );

  @override
  Future<void> start() => _scanner.start();

  @override
  Future<void> stop() => _scanner.stop();
}
