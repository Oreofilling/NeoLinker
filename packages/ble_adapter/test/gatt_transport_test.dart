import 'dart:async';

import 'package:ble_adapter/ble_adapter.dart';
import 'package:ct_prov_core/ct_prov_core.dart';
import 'package:test/test.dart';
import 'package:test_vectors/test_vectors.dart' as tv;

/// Transport tests cover fragmentation, correlation, events, and failures with a
/// recording in-memory channel and injected indications.
void main() {
  /// Builds device.info.get from the protocol example.
  ProvRequest deviceInfoRequest() => const ProvRequest(
        id: 1,
        opName: 'device.info.get',
        data: <String, Object?>{},
      );

  /// Returns the original vector JSON.
  String jsonOf(String id) =>
      tv.kEnvelopeVectors.firstWhere((v) => v.id == id).jsonText;

  /// Slices JSON into indication frames at the supplied MTU, simulating the device.
  List<List<int>> framesOf(
    String jsonText, {
    int mtu = 23,
    required int messageId,
  }) =>
      slicePacket(
        mtu: mtu,
        kind: ProvPacketKind.response,
        messageId: messageId,
        jsonText: jsonText,
      );

  test('request frames match slicer bytes and message IDs increment', () async {
    final channel = FakeChannel();
    final transport = CtProvGattTransport(channel)..start();
    final first = transport.sendRequest(deviceInfoRequest());
    channel.respond(
      framesOf(jsonOf('env-resp-device-info-ne101'), messageId: 0),
    );
    await first;
    final second = transport.sendRequest(
      const ProvRequest(
        id: 2,
        opName: 'communication.capabilities.get',
        data: {},
      ),
    );
    channel.respond(
      framesOf(jsonOf('env-resp-capabilities-ne301'), messageId: 1),
    );
    await second;

    // Check exact protocol example bytes first, then compare written frames with slicer
    // output.
    expect(
      encodeRequest(id: 1, op: 'device.info.get', data: {}),
      jsonOf('env-req-device-info'),
    );
    final req1 = slicePacket(
      mtu: 23,
      kind: ProvPacketKind.request,
      messageId: 0,
      jsonText: jsonOf('env-req-device-info'),
    );
    final req2 = slicePacket(
      mtu: 23,
      kind: ProvPacketKind.request,
      messageId: 1,
      jsonText: encodeRequest(
        id: 2,
        op: 'communication.capabilities.get',
        data: {},
      ),
    );
    expect(req1, hasLength(3), reason: '41-byte request uses three frames at MTU 23');
    expect(req2, hasLength(4), reason: '56-byte request uses four frames');
    expect(channel.writes, [...req1, ...req2], reason: 'written frames match slicer output byte for byte');
  });

  test('close cancels pending requests without unhandled errors and rejects sends', () async {
    final channel = FakeChannel();
    final transport = CtProvGattTransport(channel)..start();
    final future = transport.sendRequest(deviceInfoRequest());
    // Attach the expectation BEFORE close: close lands between "frames
    // written" and "response arrived" — the in-flight completer has no
    // listener for a moment, and the error delivery must not escalate into
    // an unhandled async error (a dropped link is a normal path).
    final outcome = expectLater(future, throwsStateError);
    await transport.close();
    await outcome;
    // A new request after close fails immediately and writes nothing.
    final writesAfterClose = channel.writes.length;
    await expectLater(
      transport.sendRequest(deviceInfoRequest()),
      throwsStateError,
    );
    expect(channel.writes.length, writesAfterClose);
  });

  test('fragmented response reassembles and correlates by envelope ID', () async {
    final channel = FakeChannel();
    final transport = CtProvGattTransport(channel)..start();
    final future = transport.sendRequest(deviceInfoRequest());
    channel.respond(
      framesOf(jsonOf('env-resp-device-info-ne101'), messageId: 4),
    );
    final resp = await future;
    expect(resp.ok, isTrue);
    expect(resp.id, 1);
    expect((resp.data!['model'] as String), 'NE101');
  });

  test('uncorrelated responses are ignored without disturbing pending requests', () async {
    final channel = FakeChannel();
    final transport = CtProvGattTransport(channel)..start();
    final future = transport.sendRequest(deviceInfoRequest());
    channel.respond(
      framesOf(jsonOf('env-unmatched-response-id'), messageId: 2),
    );
    // Allow one event-loop turn; the pending request must neither finish nor fail.
    await Future<void>.delayed(Duration.zero);
    expect(transport.ignoredResponses, 1, reason: 'unknown ID counts as ignored');
    channel.respond(
      framesOf(jsonOf('env-resp-device-info-ne101'), messageId: 3),
    );
    final resp = await future;
    expect(resp.id, 1);
  });

  test('protocol.error uses the event stream without request correlation', () async {
    final channel = FakeChannel();
    final transport = CtProvGattTransport(channel)..start();
    final events = <ProvEvent>[];
    transport.events.listen(events.add);
    final future = transport.sendRequest(deviceInfoRequest());
    channel.respond(
      framesOf('{"seq":8,"event":"protocol.error","data":{}}', messageId: 5),
    );
    await Future<void>.delayed(Duration.zero);
    expect(events, hasLength(1));
    expect(events.first.seq, 8);
    expect(events.first.event, 'protocol.error');
    channel.respond(
      framesOf(jsonOf('env-resp-device-info-ne101'), messageId: 6),
    );
    await future;
  });

  test('fragment violations emit errors while requests remain pending', () async {
    final channel = FakeChannel();
    final transport = CtProvGattTransport(channel)..start();
    final errors = <String>[];
    transport.frameErrors.listen(errors.add);
    final future = transport.sendRequest(deviceInfoRequest());
    final bad = framesOf(jsonOf('env-resp-device-info-ne101'), messageId: 7);
    channel.respond([
      ...bad.take(1),
      [0xC0, ...bad[1].sublist(1)],
      ...bad.skip(2),
    ]);
    await Future<void>.delayed(Duration.zero);
    expect(errors, contains('bad_magic'), reason: 'invalid magic must be reported');
    channel.respond(
      framesOf(jsonOf('env-resp-device-info-ne101'), messageId: 8),
    );
    await future;
  });

  test('envelope failure emits a prefixed error while the request stays pending', () async {
    final channel = FakeChannel();
    final transport = CtProvGattTransport(channel)..start();
    final errors = <String>[];
    transport.frameErrors.listen(errors.add);
    final future = transport.sendRequest(deviceInfoRequest());
    channel.respond(framesOf(jsonOf('env-invalid-bom'), messageId: 9));
    await Future<void>.delayed(Duration.zero);
    expect(errors, contains('envelope:bom'));
    channel.respond(
      framesOf(jsonOf('env-resp-device-info-ne101'), messageId: 10),
    );
    await future;
  });

  test('response timeout throws TimeoutException and clears pending requests', () async {
    final channel = FakeChannel();
    final transport = CtProvGattTransport(channel)..start();
    await expectLater(
      transport.sendRequest(
        deviceInfoRequest(),
        timeout: const Duration(milliseconds: 10),
      ),
      throwsA(isA<TimeoutException>()),
    );
    // The pending table is clean, so the same ID can be resent immediately.
    final retry = transport.sendRequest(deviceInfoRequest());
    channel.respond(
      framesOf(jsonOf('env-resp-device-info-ne101'), messageId: 11),
    );
    await retry;
  });

  test('write failure clears the pending ID so it can be retried', () async {
    final channel = FakeChannel();
    final transport = CtProvGattTransport(channel)..start();
    final writeError = StateError('link dropped');
    channel.writeError = writeError;

    await expectLater(
      transport.sendRequest(deviceInfoRequest()),
      throwsA(same(writeError)),
    );

    channel.writeError = null;
    final retry = transport.sendRequest(deviceInfoRequest());
    channel.respond(
      framesOf(jsonOf('env-resp-device-info-ne101'), messageId: 11),
    );
    final response = await retry;
    expect(response.id, 1);
  });

  test('duplicate pending request ID is rejected', () async {
    final channel = FakeChannel();
    final transport = CtProvGattTransport(channel)..start();
    final first = transport.sendRequest(deviceInfoRequest());
    expect(
      () => transport.sendRequest(deviceInfoRequest()),
      throwsArgumentError,
      reason: 'the same pending ID must not be sent twice',
    );
    channel.respond(
      framesOf(jsonOf('env-resp-device-info-ne101'), messageId: 12),
    );
    await first;
  });

  test('MTU negotiation changes slicing and rebuilds the reassembler', () async {
    final channel = FakeChannel();
    final transport = CtProvGattTransport(channel)..start();
    channel.negotiateMtu(61);
    await Future<void>.delayed(Duration.zero);
    final future = transport.sendRequest(
      const ProvRequest(
        id: 2,
        opName: 'communication.capabilities.get',
        data: {},
      ),
    );
    // MTU 61 gives payload_max 53: a 56-byte request uses two frames (53+3), each
    // within MTU-3. The 829-byte capability response still reassembles across 16
    // frames.
    final respFrames = framesOf(
      jsonOf('env-resp-capabilities-ne301'),
      mtu: 61,
      messageId: 20,
    );
    expect(
      respFrames,
      hasLength(16),
      reason: '829-byte response uses 16 frames with payload_max 53',
    );
    expect(respFrames.first.length, 58, reason: 'first frame is 5+53=58 within MTU-3');
    channel.respond(respFrames);
    await future;
    final expectedFrames = slicePacket(
      mtu: 61,
      kind: ProvPacketKind.request,
      messageId: 0,
      jsonText: encodeRequest(
        id: 2,
        op: 'communication.capabilities.get',
        data: {},
      ),
    );
    expect(channel.writes, expectedFrames, reason: 'request frames match MTU 61 slicer output byte for byte');
    expect(channel.writes.first.length, 58, reason: 'first request frame is 5+53 bytes');
  });

  test('start initializes the reassembler with already-negotiated channel MTU', () async {
    final channel = FakeChannel().._mtu = 61;
    final transport = CtProvGattTransport(channel)..start();
    final future = transport.sendRequest(
      const ProvRequest(
        id: 2,
        opName: 'communication.capabilities.get',
        data: {},
      ),
    );
    // Without re-emitting mtuChanges, D2C frames sliced at MTU 61 must reassemble.
    channel.respond(
      framesOf(jsonOf('env-resp-capabilities-ne301'), mtu: 61, messageId: 30),
    );
    final resp = await future;
    expect(resp.id, 2);
    expect(resp.ok, isTrue);
  });

  test('concurrent sendRequest calls serialize C2D writes without interleaving', () async {
    final channel = FakeChannel();
    final writeGates = <Completer<void>>[];
    channel.onWrite = (_) {
      final gate = Completer<void>();
      writeGates.add(gate);
      return gate.future;
    };

    final transport = CtProvGattTransport(channel)..start();
    final first = transport.sendRequest(deviceInfoRequest());
    final second = transport.sendRequest(
      const ProvRequest(
        id: 2,
        opName: 'communication.capabilities.get',
        data: {},
      ),
    );

    // Release every gated write one by one so concurrent callers overlap.
    while (writeGates.length < 7) {
      await Future<void>.delayed(Duration.zero);
      for (final gate in List<Completer<void>>.of(writeGates)) {
        if (!gate.isCompleted) gate.complete();
      }
    }
    await Future<void>.delayed(Duration.zero);

    final expectedFirst = slicePacket(
      mtu: 23,
      kind: ProvPacketKind.request,
      messageId: 0,
      jsonText: encodeRequest(id: 1, op: 'device.info.get', data: {}),
    );
    final expectedSecond = slicePacket(
      mtu: 23,
      kind: ProvPacketKind.request,
      messageId: 1,
      jsonText: encodeRequest(
        id: 2,
        op: 'communication.capabilities.get',
        data: {},
      ),
    );
    expect(channel.writes, [...expectedFirst, ...expectedSecond]);

    channel.respond(
      framesOf(jsonOf('env-resp-device-info-ne101'), messageId: 31),
    );
    channel.respond(
      framesOf(jsonOf('env-resp-capabilities-ne301'), messageId: 32),
    );
    expect((await first).id, 1);
    expect((await second).id, 2);
  });

  test('timeout applies to stalled C2D writes as well as response wait', () async {
    final channel = FakeChannel();
    channel.onWrite = (_) => Completer<void>().future;
    final transport = CtProvGattTransport(channel)..start();

    await expectLater(
      transport.sendRequest(
        deviceInfoRequest(),
        timeout: const Duration(milliseconds: 20),
      ),
      throwsA(isA<TimeoutException>()),
    );

    // Pending ID must be cleared even when the write stalled.
    channel.onWrite = null;
    final retry = transport.sendRequest(deviceInfoRequest());
    channel.respond(
      framesOf(jsonOf('env-resp-device-info-ne101'), messageId: 33),
    );
    expect((await retry).id, 1);
  });
}

/// In-memory channel recording C2D writes; respond() injects d2cFrames.
class FakeChannel implements CtGattChannel {
  final List<List<int>> writes = [];
  final _d2c = StreamController<List<int>>.broadcast();
  final _mtuChanges = StreamController<int>.broadcast();
  Object? writeError;
  Future<void> Function(List<int> frame)? onWrite;

  int _mtu = 23;
  @override
  int get mtu => _mtu;

  @override
  Stream<int> get mtuChanges => _mtuChanges.stream;

  @override
  Stream<List<int>> get d2cFrames => _d2c.stream;

  @override
  Future<void> writeC2d(List<int> frame) async {
    final error = writeError;
    if (error != null) throw error;
    final hook = onWrite;
    if (hook != null) {
      await hook(frame);
    }
    writes.add(List<int>.of(frame));
  }

  /// Injects device-to-client indication frames.
  void respond(Iterable<List<int>> frames) {
    for (final f in frames) {
      _d2c.add(f);
    }
  }

  /// Emits an MTU negotiation result.
  void negotiateMtu(int value) {
    _mtu = value;
    _mtuChanges.add(value);
  }
}
