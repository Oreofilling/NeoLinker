import 'dart:async';

import 'package:discovery_domain/discovery_domain.dart';
import 'package:test/test.dart';

void main() {
  final t0 = DateTime(2026, 11, 3, 12, 0, 0);

  DiscoveryCandidate bleCandidate(
    String? macSuffix, {
    String candidateId = 'dev-1',
    DateTime? lastSeen,
    bool busy = false,
    bool provisionable = true,
    int? signal = -55,
    String? modelHint = 'NE101',
    String? host,
  }) =>
      DiscoveryCandidate(
        candidateId: candidateId,
        macSuffix: macSuffix,
        modelHint: modelHint,
        host: host,
        channels: const {DiscoveryChannel.ble},
        provisionable: provisionable,
        busy: busy,
        lastSeen: lastSeen ?? t0,
        signal: signal,
      );

  test('discovery defines three channels', () {
    expect(DiscoveryChannel.values.length, 3);
  });

  group('DiscoveryRegistry cross-channel merge', () {
    test('same MAC suffix merges records using the latest time and signal', () {
      final registry = DiscoveryRegistry();
      registry.absorb(bleCandidate('A1B2C3', signal: -55));
      registry.absorb(
        bleCandidate(
          'a1b2c3',
          lastSeen: t0.add(const Duration(seconds: 3)),
          signal: -70,
        ),
      );

      expect(registry.snapshot, hasLength(1));
      final merged = registry.snapshot.single;
      expect(merged.lastSeen, t0.add(const Duration(seconds: 3)));
      expect(merged.signal, -70);
      expect(merged.candidateId, 'dev-1');
    });

    test('different MAC suffixes remain separate', () {
      final registry = DiscoveryRegistry();
      registry.absorb(bleCandidate('A1B2C3', candidateId: 'dev-1'));
      registry.absorb(bleCandidate('84C102', candidateId: 'dev-2'));

      expect(registry.snapshot, hasLength(2));
      expect(registry.snapshot.map((c) => c.macSuffix).toSet(), {
        'A1B2C3',
        '84C102',
      });
    });

    test('missing MAC suffix falls back to candidate ID', () {
      final registry = DiscoveryRegistry();
      registry.absorb(bleCandidate(null, candidateId: 'dev-1'));
      registry.absorb(bleCandidate(null, candidateId: 'dev-2'));

      expect(registry.snapshot, hasLength(2));
    });

    test('latest BUSY record forces provisioning off', () {
      final registry = DiscoveryRegistry();
      registry.absorb(bleCandidate('A1B2C3', provisionable: true));
      registry.absorb(
        bleCandidate(
          'A1B2C3',
          lastSeen: t0.add(const Duration(seconds: 1)),
          busy: true,
          provisionable: false,
        ),
      );

      final merged = registry.snapshot.single;
      expect(merged.busy, isTrue);
      expect(merged.provisionable, isFalse);
    });

    test('model uses first nonnull and signal uses latest nonnull value', () {
      final registry = DiscoveryRegistry();
      registry.absorb(bleCandidate('A1B2C3', modelHint: 'NE101', signal: -50));
      registry.absorb(
        bleCandidate(
          'A1B2C3',
          lastSeen: t0.add(const Duration(seconds: 1)),
          modelHint: null,
          signal: null,
        ),
      );

      final merged = registry.snapshot.single;
      expect(merged.modelHint, 'NE101');
      expect(merged.signal, -50);
    });

    test('host follows DHCP changes and missing values retain the previous address', () {
      final registry = DiscoveryRegistry();
      registry.absorb(bleCandidate('A1B2C3', host: '192.168.93.72'));
      registry.absorb(
        bleCandidate(
          'A1B2C3',
          lastSeen: t0.add(const Duration(seconds: 5)),
          host: '192.168.93.99',
        ),
      );
      expect(registry.snapshot.single.host, '192.168.93.99');

      // A wireless record with host=null must not erase an existing LAN endpoint.
      registry.absorb(
        bleCandidate(
          'A1B2C3',
          candidateId: 'dev-ble',
          lastSeen: t0.add(const Duration(seconds: 8)),
          host: null,
        ),
      );
      expect(registry.snapshot.single.host, '192.168.93.99');
    });

    test('macAddress and serialNumber pass through across channel merges', () {
      final registry = DiscoveryRegistry();
      registry.absorb(bleCandidate('A1B2C3', candidateId: 'ble:1'));
      registry.absorb(
        DiscoveryCandidate(
          candidateId: 'ctdisc:A1B2C3@eth0',
          macSuffix: 'A1B2C3',
          macAddress: 'aa:bb:cc:a1:b2:c3',
          serialNumber: 'CT503-2026-00001',
          modelHint: 'NE503',
          host: '192.168.93.72',
          channels: const {DiscoveryChannel.ctDisc},
          provisionable: true,
          busy: false,
          lastSeen: t0.add(const Duration(seconds: 2)),
        ),
      );
      // Subsequent BLE sighting without full MAC/SN must keep CT-Disc identity.
      registry.absorb(
        bleCandidate(
          'A1B2C3',
          candidateId: 'ble:1',
          lastSeen: t0.add(const Duration(seconds: 4)),
        ),
      );

      final merged = registry.snapshot.single;
      expect(merged.candidateId, 'ble:1');
      expect(merged.macAddress, 'aa:bb:cc:a1:b2:c3');
      expect(merged.serialNumber, 'CT503-2026-00001');
      expect(merged.host, '192.168.93.72');
      expect(
        merged.channels,
        const {DiscoveryChannel.ble, DiscoveryChannel.ctDisc},
      );
    });

    test('updates emits each merged candidate', () async {
      final registry = DiscoveryRegistry();
      // Subscribe before publishing; async broadcast events are lost to later
      // listeners.
      final emittedFuture = registry.updates.take(2).toList();
      registry.absorb(bleCandidate('A1B2C3'));
      registry.absorb(
        bleCandidate('A1B2C3', lastSeen: t0.add(const Duration(seconds: 2))),
      );
      final emitted = await emittedFuture;

      expect(emitted, hasLength(2));
      expect(emitted.last.lastSeen, t0.add(const Duration(seconds: 2)));
    });
  });

  group('DiscoveryRegistry expiry', () {
    test('removes only expired candidates and returns removed records', () {
      final registry = DiscoveryRegistry();
      registry.absorb(bleCandidate('A1B2C3', lastSeen: t0));
      registry.absorb(
        bleCandidate('84C102', lastSeen: t0.add(const Duration(seconds: 20))),
      );

      final removed = registry.sweepExpired(
        t0.add(const Duration(seconds: 30)),
        ttl: const Duration(seconds: 25),
      );

      expect(removed.map((c) => c.macSuffix), ['A1B2C3']);
      expect(registry.snapshot, hasLength(1));
      expect(registry.snapshot.single.macSuffix, '84C102');
    });

    test('recently observed candidates do not expire', () {
      final registry = DiscoveryRegistry();
      registry.absorb(
        bleCandidate('A1B2C3', lastSeen: t0.add(const Duration(seconds: 40))),
      );

      final removed = registry.sweepExpired(
        t0.add(const Duration(seconds: 50)),
      );
      expect(removed, isEmpty);
      expect(registry.snapshot, hasLength(1));
    });
  });

  group('per-channel TTL sweep (CT-Disc v1.2.0 §5)', () {
    DiscoveryCandidate candidate(
      Set<DiscoveryChannel> channels, {
      Map<DiscoveryChannel, DateTime>? lastSeenByChannel,
      DateTime? lastSeen,
    }) =>
        DiscoveryCandidate(
          candidateId: 'dev-1',
          macSuffix: 'A1B2C3',
          channels: channels,
          provisionable: true,
          busy: false,
          lastSeen: lastSeen ?? t0,
          lastSeenByChannel: lastSeenByChannel ?? const {},
        );

    test('merged row survives while any channel leg is within its own TTL',
        () {
      final registry = DiscoveryRegistry();
      // Both legs seen at t0. BLE TTL 12 s, CT-Disc TTL 30 s.
      registry.absorb(candidate(
        const {DiscoveryChannel.ble},
        lastSeenByChannel: {DiscoveryChannel.ble: t0},
      ));
      registry.absorb(candidate(
        const {DiscoveryChannel.ctDisc},
        lastSeenByChannel: {DiscoveryChannel.ctDisc: t0},
      ));

      // At t0+20s the BLE leg expired but CT-Disc is still fresh: the
      // row must stay (a global 12 s sweep would have dropped it).
      final removed = registry.sweepExpired(
        t0.add(const Duration(seconds: 20)),
        ttlByChannel: const {
          DiscoveryChannel.ctDisc: Duration(seconds: 30),
        },
      );

      expect(removed, isEmpty);
      expect(registry.snapshot, hasLength(1));
      // The merge keeps per-channel liveness, not just the overall max.
      expect(
        registry.snapshot.single.lastSeenByChannel.keys,
        const {DiscoveryChannel.ble, DiscoveryChannel.ctDisc},
      );
    });

    test('row expires only after every channel leg is past its TTL', () {
      final registry = DiscoveryRegistry();
      registry.absorb(candidate(
        const {DiscoveryChannel.ctDisc},
        lastSeenByChannel: {DiscoveryChannel.ctDisc: t0},
      ));

      final removed = registry.sweepExpired(
        t0.add(const Duration(seconds: 31)),
        ttlByChannel: const {
          DiscoveryChannel.ctDisc: Duration(seconds: 30),
        },
      );

      expect(removed.map((c) => c.macSuffix), ['A1B2C3']);
      expect(registry.snapshot, isEmpty);
    });

    test('merge takes the newer timestamp per channel', () {
      final registry = DiscoveryRegistry();
      registry.absorb(candidate(
        const {DiscoveryChannel.ctDisc},
        lastSeenByChannel: {DiscoveryChannel.ctDisc: t0},
      ));
      registry.absorb(candidate(
        const {DiscoveryChannel.ctDisc},
        lastSeenByChannel: {
          DiscoveryChannel.ctDisc: t0.add(const Duration(seconds: 5)),
        },
      ));

      expect(
        registry.snapshot.single.lastSeenByChannel[DiscoveryChannel.ctDisc],
        t0.add(const Duration(seconds: 5)),
      );
    });

    test('empty per-channel map keeps the legacy single-TTL behavior', () {
      final registry = DiscoveryRegistry();
      // Old sources (BLE/AP) build candidates without the map; a channel
      // override must not leak onto them — they keep expiring on the
      // default ttl against the overall lastSeen.
      registry.absorb(bleCandidate('A1B2C3', lastSeen: t0));

      final removed = registry.sweepExpired(
        t0.add(const Duration(seconds: 20)),
        ttlByChannel: const {
          DiscoveryChannel.ctDisc: Duration(seconds: 30),
        },
      );

      expect(removed.map((c) => c.macSuffix), ['A1B2C3']);
      expect(registry.snapshot, isEmpty);
    });

    test('live BLE leg prevents eviction after CT-Disc leg expires', () {
      final registry = DiscoveryRegistry();
      // CT-Disc seen at t0 (carries lastSeenByChannel); BLE seen at t0+35s
      // (even without lastSeenByChannel populated).
      registry.absorb(candidate(
        const {DiscoveryChannel.ctDisc},
        lastSeen: t0,
        lastSeenByChannel: {DiscoveryChannel.ctDisc: t0},
      ));
      registry.absorb(
        bleCandidate('A1B2C3', lastSeen: t0.add(const Duration(seconds: 35))),
      );

      final removed = registry.sweepExpired(
        t0.add(const Duration(seconds: 40)),
        ttl: const Duration(seconds: 12),
        ttlByChannel: const {
          DiscoveryChannel.ctDisc: Duration(seconds: 30),
        },
      );

      expect(removed, isEmpty);
      expect(registry.snapshot, hasLength(1));
      expect(
        registry.snapshot.single.lastSeenByChannel[DiscoveryChannel.ble],
        t0.add(const Duration(seconds: 35)),
      );
    });

    test('AP and CT-Disc merges do not clear BLE BUSY state', () {
      final registry = DiscoveryRegistry();
      registry.absorb(
        bleCandidate(
          'A1B2C3',
          lastSeen: t0,
          busy: true,
          provisionable: false,
        ),
      );
      registry.absorb(
        DiscoveryCandidate(
          candidateId: 'ap:NE101_A1B2C3',
          macSuffix: 'A1B2C3',
          apSsid: 'NE101_A1B2C3',
          channels: const {DiscoveryChannel.accessPoint},
          provisionable: true,
          busy: false,
          lastSeen: t0.add(const Duration(seconds: 2)),
        ),
      );
      registry.absorb(
        DiscoveryCandidate(
          candidateId: 'ctdisc:A1B2C3@eth0',
          macSuffix: 'A1B2C3',
          host: '192.168.1.50',
          channels: const {DiscoveryChannel.ctDisc},
          provisionable: true,
          busy: false,
          lastSeen: t0.add(const Duration(seconds: 3)),
        ),
      );

      final merged = registry.snapshot.single;
      expect(merged.busy, isTrue);
      expect(merged.provisionable, isFalse);
      expect(merged.apSsid, 'NE101_A1B2C3');

      // A subsequent BLE sighting with BUSY=0 clears the flag.
      registry.absorb(
        bleCandidate(
          'A1B2C3',
          lastSeen: t0.add(const Duration(seconds: 4)),
          busy: false,
          provisionable: true,
        ),
      );
      expect(registry.snapshot.single.busy, isFalse);
      expect(registry.snapshot.single.provisionable, isTrue);
    });

    test('AP SSID survives when CT-Disc discovers the device first', () {
      final registry = DiscoveryRegistry();
      registry.absorb(
        DiscoveryCandidate(
          candidateId: 'ctdisc:A1B2C3@eth0',
          macSuffix: 'A1B2C3',
          host: '192.168.1.50',
          channels: const {DiscoveryChannel.ctDisc},
          provisionable: true,
          busy: false,
          lastSeen: t0,
        ),
      );
      registry.absorb(
        DiscoveryCandidate(
          candidateId: 'ap:NE301_A1B2C3',
          macSuffix: 'A1B2C3',
          apSsid: 'NE301_A1B2C3',
          modelHint: 'NE301',
          channels: const {DiscoveryChannel.accessPoint},
          provisionable: true,
          busy: false,
          lastSeen: t0.add(const Duration(seconds: 1)),
        ),
      );

      final merged = registry.snapshot.single;
      expect(merged.candidateId, 'ctdisc:A1B2C3@eth0');
      expect(merged.apSsid, 'NE301_A1B2C3');
      expect(
        merged.channels,
        const {DiscoveryChannel.ctDisc, DiscoveryChannel.accessPoint},
      );
    });
  });

  group('environment readiness summary', () {
    ChannelReadiness readiness(
      DiscoveryChannel channel,
      ChannelCapability capability, {
      String reason = 'ready',
    }) =>
        ChannelReadiness(
          channel: channel,
          capability: capability,
          reason: reason,
        );

    test('one available channel permits scanning despite other limited channels', () {
      final report = EnvironmentCheckReport(
        channels: [
          readiness(DiscoveryChannel.ble, ChannelCapability.available),
          readiness(
            DiscoveryChannel.accessPoint,
            ChannelCapability.limited,
            reason: 'wlan_disabled',
          ),
          readiness(
            DiscoveryChannel.ctDisc,
            ChannelCapability.unavailable,
            reason: 'reserved',
          ),
        ],
      );
      expect(report.canProceed, isTrue);
    });

    test('all limited or unavailable channels prevent scanning', () {
      final report = EnvironmentCheckReport(
        channels: [
          readiness(
            DiscoveryChannel.ble,
            ChannelCapability.unavailable,
            reason: 'powered_off',
          ),
          readiness(
            DiscoveryChannel.accessPoint,
            ChannelCapability.limited,
            reason: 'wlan_disabled',
          ),
        ],
      );
      expect(report.canProceed, isFalse);
    });

    test('channel lookup returns null for missing readiness', () {
      final report = EnvironmentCheckReport(
        channels: [
          readiness(DiscoveryChannel.ble, ChannelCapability.available),
        ],
      );
      expect(
        report.channel(DiscoveryChannel.ble)?.capability,
        ChannelCapability.available,
      );
      expect(report.channel(DiscoveryChannel.ctDisc), isNull);
    });
  });

  group('CompositeDiscoverySource', () {
    // Minimal controllable source for the fan-in tests.
    StreamController<DiscoveryCandidate>? emissions;
    int startCalls = 0;
    int stopCalls = 0;
    final fake = _CountingSource.custom(
      onStart: () => startCalls++,
      onStop: () => stopCalls++,
      stream: () => emissions!.stream,
    );

    setUp(() {
      startCalls = 0;
      stopCalls = 0;
      emissions = StreamController<DiscoveryCandidate>.broadcast();
    });

    tearDown(() async {
      await emissions?.close();
      emissions = null;
    });

    test('fans in child streams and propagates start/stop', () async {
      final composite = CompositeDiscoverySource([
        fake,
        _CountingSource.custom(
          stream: () => const Stream<DiscoveryCandidate>.empty(),
        ),
      ]);
      final received = <DiscoveryCandidate>[];
      final sub = composite.candidates.listen(received.add);
      await composite.start();
      expect(startCalls, 1);

      emissions!.add(
        DiscoveryCandidate(
          candidateId: 'ap:CT-AP-BBC6DC',
          macSuffix: 'BBC6DC',
          channels: const {DiscoveryChannel.accessPoint},
          provisionable: true,
          busy: false,
          lastSeen: t0,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(received.single.macSuffix, 'BBC6DC');

      await composite.stop();
      expect(stopCalls, 1);
      await sub.cancel();
    });

    test('a failing child stream does not stop the healthy ones', () async {
      final broken = StreamController<DiscoveryCandidate>.broadcast();
      final composite = CompositeDiscoverySource([
        _CountingSource.custom(stream: () => broken.stream),
        fake,
      ]);
      final received = <DiscoveryCandidate>[];
      final sub = composite.candidates.listen(received.add);
      await composite.start();

      broken.addError(StateError('wlan stack died'));
      emissions!.add(
        DiscoveryCandidate(
          candidateId: 'ctdisc:84C102@Ethernet',
          macSuffix: '84C102',
          channels: const {DiscoveryChannel.ctDisc},
          provisionable: true,
          busy: false,
          lastSeen: t0,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(received.single.channels, const {DiscoveryChannel.ctDisc});

      await composite.stop();
      await sub.cancel();
      await broken.close();
    });

    test('start/stop are idempotent through the composite', () async {
      final composite = CompositeDiscoverySource([fake]);
      await composite.start();
      await composite.start();
      expect(startCalls, 1);
      await composite.stop();
      await composite.stop();
      expect(stopCalls, 1);

      // …and the cycle repeats: a start() with nothing left to do must not
      // leave the "start in flight" slot occupied for the next one.
      await composite.start();
      expect(startCalls, 2);
    });

    // One channel's radio must not decide for the others: a machine with
    // no Bluetooth still needs its softAP and CT-Disc channels.

    test('a child that fails to start leaves its siblings running', () async {
      final composite = CompositeDiscoverySource([
        _refusingToStart(DiscoveryChannel.ble, StateError('radio off')),
        fake,
      ]);
      final received = <DiscoveryCandidate>[];
      final sub = composite.candidates.listen(received.add);

      await composite.start();

      expect(startCalls, 1);
      expect(composite.startErrors.keys, [DiscoveryChannel.ble]);
      emissions!.add(bleCandidate('A1B2C3'));
      await Future<void>.delayed(Duration.zero);
      expect(received, hasLength(1));

      await composite.stop();
      await sub.cancel();
    });

    test('a failing child without a declared channel is not listed', () async {
      final composite = CompositeDiscoverySource([
        _CountingSource.custom(
          onStart: () => throw StateError('boom'),
          stream: _silent,
        ),
        fake,
      ]);

      await composite.start();

      expect(startCalls, 1);
      expect(composite.startErrors, isEmpty);
    });

    test('throws only when every child fails to start', () async {
      final radioOff = StateError('radio off');
      final composite = CompositeDiscoverySource([
        _refusingToStart(DiscoveryChannel.ble, radioOff),
        _refusingToStart(
          DiscoveryChannel.accessPoint,
          StateError('WLAN service unavailable'),
        ),
      ]);

      await expectLater(composite.start(), throwsA(same(radioOff)));
      expect(composite.startErrors.keys, [
        DiscoveryChannel.ble,
        DiscoveryChannel.accessPoint,
      ]);
    });

    test('a failed child is retried; running ones are not restarted', () async {
      Object? radioOff = StateError('radio off');
      var bleAttempts = 0;
      final ble = _ChannelSource(
        channel: DiscoveryChannel.ble,
        onStart: () {
          bleAttempts++;
          final error = radioOff;
          if (error != null) throw error;
        },
        stream: _silent,
      );
      final composite = CompositeDiscoverySource([ble, fake]);

      await composite.start();
      expect(composite.startErrors.keys, [DiscoveryChannel.ble]);

      // Still off: only the failed child is attempted again.
      await composite.start();
      expect(bleAttempts, 2);
      expect(startCalls, 1);

      radioOff = null;
      await composite.start();
      expect(bleAttempts, 3);
      expect(startCalls, 1);
      expect(composite.startErrors, isEmpty);
    });

    test('starts cleanly again after every child failed', () async {
      Object? outage = StateError('radio stack down');
      final composite = CompositeDiscoverySource([
        _ChannelSource(
          channel: DiscoveryChannel.ble,
          onStart: () {
            if (outage != null) throw outage;
          },
          stream: () => emissions!.stream,
        ),
      ]);
      await expectLater(composite.start(), throwsA(isA<StateError>()));

      outage = null;
      await composite.start();
      final received = <DiscoveryCandidate>[];
      final sub = composite.candidates.listen(received.add);
      emissions!.add(bleCandidate('A1B2C3'));
      await Future<void>.delayed(Duration.zero);
      expect(received, hasLength(1));

      await composite.stop();
      await sub.cancel();
    });

    test('concurrent starts share one attempt per child', () async {
      final radioReady = Completer<void>();
      var attempts = 0;
      final composite = CompositeDiscoverySource([
        _ChannelSource(
          channel: DiscoveryChannel.ble,
          onStart: () {
            attempts++;
            return radioReady.future;
          },
          stream: _silent,
        ),
      ]);

      final first = composite.start();
      final second = composite.start();
      radioReady.complete();
      await first;
      await second;

      expect(attempts, 1);
    });

    test('stop after a partial start stops every child', () async {
      var radioOffStops = 0;
      final composite = CompositeDiscoverySource([
        _ChannelSource(
          channel: DiscoveryChannel.ble,
          onStart: () => throw StateError('radio off'),
          onStop: () => radioOffStops++,
          stream: _silent,
        ),
        fake,
      ]);
      await composite.start();
      expect(composite.startErrors, isNotEmpty);

      await composite.stop();

      expect(radioOffStops, 1);
      expect(stopCalls, 1);
      expect(composite.startErrors, isEmpty);
    });

    test('a child that fails to stop keeps the others stopped', () async {
      final stuck = StateError('scan could not be stopped');
      final composite = CompositeDiscoverySource([
        _ChannelSource(
          channel: DiscoveryChannel.ble,
          onStop: () => throw stuck,
          stream: _silent,
        ),
        fake,
      ]);
      await composite.start();

      await expectLater(composite.stop(), throwsA(same(stuck)));
      expect(stopCalls, 1);

      // The failure left no residue: the next window forwards again.
      await composite.start();
      final received = <DiscoveryCandidate>[];
      final sub = composite.candidates.listen(received.add);
      emissions!.add(bleCandidate('A1B2C3'));
      await Future<void>.delayed(Duration.zero);
      expect(received, hasLength(1));
      await sub.cancel();
    });
  });
}

/// Test double implementing the port with injected behavior; the hooks may
/// be async (a start that waits on a radio).
class _CountingSource implements DiscoverySource {
  _CountingSource.custom({
    FutureOr<void> Function()? onStart,
    FutureOr<void> Function()? onStop,
    required Stream<DiscoveryCandidate> Function() stream,
  })  : _onStart = onStart,
        _onStop = onStop,
        _stream = stream;

  final FutureOr<void> Function()? _onStart;
  final FutureOr<void> Function()? _onStop;
  final Stream<DiscoveryCandidate> Function() _stream;

  @override
  Stream<DiscoveryCandidate> get candidates => _stream();

  @override
  Future<void> start() async {
    await _onStart?.call();
  }

  @override
  Future<void> stop() async {
    await _onStop?.call();
  }
}

/// [_CountingSource] bound to one channel, the way the real adapters are.
class _ChannelSource extends _CountingSource implements ChannelDiscoverySource {
  _ChannelSource({
    required this.channel,
    super.onStart,
    super.onStop,
    required super.stream,
  }) : super.custom();

  @override
  final DiscoveryChannel channel;
}

/// A candidate stream that never emits.
Stream<DiscoveryCandidate> _silent() =>
    const Stream<DiscoveryCandidate>.empty();

/// A channel-bound child whose start() always throws [error].
_ChannelSource _refusingToStart(DiscoveryChannel channel, Object error) =>
    _ChannelSource(
      channel: channel,
      onStart: () => throw error,
      stream: _silent,
    );
