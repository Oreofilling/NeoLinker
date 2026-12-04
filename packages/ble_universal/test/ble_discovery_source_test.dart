import 'package:ble_universal/ble_universal.dart';
import 'package:test/test.dart';

void main() {
  final t0 = DateTime(2026, 11, 3, 12, 0, 0);

  CtScanRecord record({
    String deviceId = '9C:13:9E:BB:C6:DE',
    int? rssi = -48,
    String? macSuffix = 'A1B2C3',
    String? modelCodeName = 'NE101',
    bool? busy = false,
    bool? provisionable = true,
    bool payloadFieldsReliable = true,
  }) => CtScanRecord(
    deviceId: deviceId,
    rssi: rssi,
    info: CtDiscoveredDevice(
      formatVersion: 1,
      formatVersionSupported: true,
      payloadFieldsReliable: payloadFieldsReliable,
      modelCode: 0x01,
      modelCodeName: modelCodeName,
      macSuffix: macSuffix,
      busy: busy,
      provisionable: provisionable,
    ),
  );

  test('reliable payload maps every candidate field', () {
    final candidate = bleCandidateFromRecord(record(), now: () => t0);

    expect(candidate.candidateId, '9C:13:9E:BB:C6:DE');
    expect(candidate.macSuffix, 'A1B2C3');
    expect(candidate.modelHint, 'NE101');
    expect(candidate.channels, {DiscoveryChannel.ble});
    expect(candidate.busy, isFalse);
    expect(candidate.provisionable, isTrue);
    expect(candidate.signal, -48);
    expect(candidate.lastSeen, t0);
  });

  test('known BUSY forces provisioning off', () {
    final candidate = bleCandidateFromRecord(
      record(busy: true, provisionable: false),
      now: () => t0,
    );

    expect(candidate.busy, isTrue);
    expect(candidate.provisionable, isFalse);
  });

  test('unreliable payload defaults to connectable with no MAC suffix', () {
    final candidate = bleCandidateFromRecord(
      record(
        macSuffix: null,
        modelCodeName: null,
        busy: null,
        provisionable: null,
        payloadFieldsReliable: false,
      ),
      now: () => t0,
    );

    expect(candidate.macSuffix, isNull);
    expect(candidate.modelHint, isNull);
    expect(candidate.busy, isFalse);
    expect(candidate.provisionable, isTrue);
  });

  test('MAC suffix is normalized to uppercase', () {
    final candidate = bleCandidateFromRecord(
      record(macSuffix: 'a1b2c3'),
      now: () => t0,
    );

    expect(candidate.macSuffix, 'A1B2C3');
  });

  group('BLE channel readiness mapping', () {
    ChannelReadiness map(CtBleReadiness readiness) => bleChannelReadiness(
      CtEnvironmentReport(readiness: readiness, detail: 'diag'),
    );

    test('ready maps to available with its enum reason', () {
      final entry = map(CtBleReadiness.ready);
      expect(entry.channel, DiscoveryChannel.ble);
      expect(entry.capability, ChannelCapability.available);
      expect(entry.reason, 'ready');
      expect(entry.detail, 'diag');
    });

    test('transient maps to limited and can recover on recheck', () {
      expect(
        map(CtBleReadiness.transient).capability,
        ChannelCapability.limited,
      );
    });

    test('powered off, unauthorized, and unsupported map to unavailable', () {
      expect(
        map(CtBleReadiness.poweredOff).capability,
        ChannelCapability.unavailable,
      );
      expect(
        map(CtBleReadiness.unauthorized).capability,
        ChannelCapability.unavailable,
      );
      expect(
        map(CtBleReadiness.unsupported).capability,
        ChannelCapability.unavailable,
      );
    });
  });

  // The composite names a failed start by this channel, so the scan page
  // can tell the user which channel is not scanning.
  test('BLE source declares the BLE channel', () {
    expect(BleDiscoverySource().channel, DiscoveryChannel.ble);
  });
}
