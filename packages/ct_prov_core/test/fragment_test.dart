import 'package:ct_prov_core/ct_prov_core.dart';
import 'package:test/test.dart';
import 'package:test_vectors/test_vectors.dart' as tv;

/// Golden fragmentation tests check complete reassembly, exact sender frames, and
/// stable rejection reasons for invalid input.
void main() {
  ProvPacketKind kindOf(String token) => switch (token) {
        'request' => ProvPacketKind.request,
        'response' => ProvPacketKind.response,
        'event' => ProvPacketKind.event,
        _ => throw ArgumentError('unknown packet_kind token: \$token'),
      };

  test('independent fragment constants match the golden vector package', () {
    expect(kFragmentMagicVersion, tv.kFragmentMagicVersion);
    expect(kFragmentHeaderSize, tv.kFragmentHeaderSize);
    expect(kMaxLogicalPacketBytes, tv.kMaxLogicalPacketBytes);
    expect(kPacketKindRequest, tv.kPacketKindRequest);
    expect(kPacketKindResponse, tv.kPacketKindResponse);
    expect(kPacketKindEvent, tv.kPacketKindEvent);
    expect(kPacketKindProtocolError, tv.kPacketKindProtocolError);
  });

  test('valid vectors reassemble into complete logical packets', () {
    for (final v in tv.kFragmentVectors) {
      final exp = v.expect;
      if (exp is! tv.Reassembled) continue;
      final assembler = FragmentAssembler(mtu: v.mtu);
      FeedResult? last;
      for (var i = 0; i < v.frames.length; i++) {
        last = assembler.feed(v.frames[i]);
        if (i < v.frames.length - 1) {
          expect(last, isA<Assembling>(), reason: '${v.id} frame $i should remain assembling');
        }
      }
      final done = last!;
      expect(done, isA<Assembled>(), reason: '${v.id} final frame must complete assembly');
      final packet = (done as Assembled).packet;
      expect(packet.kind, kindOf(exp.packetKind), reason: '${v.id} logical packet kind');
      expect(packet.messageId, exp.messageId, reason: '${v.id} message_id');
      expect(packet.jsonText, exp.jsonText, reason: '${v.id} reassembled JSON');
    }
  });

  test('invalid vectors reject with the expected reason and clear the buffer', () {
    for (final v in tv.kFragmentVectors) {
      final exp = v.expect;
      if (exp is! tv.Rejected) continue;
      // Incomplete assembly cannot reject while feeding because the final frame never
      // arrives; a dedicated test covers it.
      if (exp.reason == 'incomplete') continue;
      final assembler = FragmentAssembler(mtu: v.mtu);
      var rejected = false;
      for (final frame in v.frames) {
        final r = assembler.feed(frame);
        if (r is FeedRejected) {
          expect(r.reason, exp.reason, reason: '${v.id} rejection reason');
          rejected = true;
          break;
        }
      }
      expect(rejected, isTrue, reason: '${v.id} must be rejected');
      expect(assembler.hasPartialAssembly, isFalse,
          reason: '${v.id} rejection clears the buffer');
    }
  });

  test('missing final fragment leaves assembly incomplete', () {
    final v =
        tv.kFragmentVectors.firstWhere((e) => e.id == 'frag-missing-last');
    final assembler = FragmentAssembler(mtu: v.mtu);
    for (final frame in v.frames) {
      expect(assembler.feed(frame), isA<Assembling>(),
          reason: '${v.id} neither complete nor rejected');
    }
    expect(assembler.hasPartialAssembly, isTrue, reason: '${v.id} waits for the final fragment');
  });

  // Hardware regression: Windows falls back to local MTU 23 but receives a 608-byte
  // NE101 capability response sliced at link MTU 256 (248/248/112). Do not reject
  // nonfinal frames due to the local MTU mismatch.
  test('MTU 23 reassembler accepts frames sliced at actual link MTU 256', () {
    const jsonText =
        '{"id":2,"op":"communication.capabilities.get.result","ok":true,'
        '"data":{"sections":[{"name":"wifi","kind":"network","configurable":true,'
        '"scannable":true,"fields":["ssid","password"]},{"name":"cellular","kind":"network",'
        '"configurable":true,"scannable":false,"fields":["apn","username","password","pin","auth"]},'
        '{"name":"mqtt","kind":"service","configurable":true,"scannable":false,'
        '"fields":["enable","host","port"]},{"name":"webhook","kind":"service",'
        '"configurable":true,"scannable":false,"fields":["enable","url","header"]}],'
        '"current":{"network":null}}}';
    final frames = slicePacket(
      mtu: 256,
      kind: ProvPacketKind.response,
      messageId: 5,
      jsonText: jsonText,
    );
    expect(frames.length, greaterThan(1), reason: 'packet must have multiple frames');

    final assembler = FragmentAssembler(mtu: 23);
    FeedResult? last;
    for (var i = 0; i < frames.length; i++) {
      last = assembler.feed(frames[i]);
      if (i < frames.length - 1) {
        expect(last, isA<Assembling>(), reason: 'frame $i must not be rejected');
      }
    }
    final done = last!;
    expect(done, isA<Assembled>(), reason: 'final frame must complete assembly');
    expect((done as Assembled).packet.jsonText, jsonText);
  });

  test('MTU 247 reassembler accepts smaller frames sliced at MTU 23', () {
    final frames = slicePacket(
      mtu: 23,
      kind: ProvPacketKind.request,
      messageId: 9,
      jsonText:
          '{"id":8,"op":"config.set","data":{"wifi":{"ssid":"CT-PROV-BENCH","password":"benchpass1"}}}',
    );
    expect(frames.length, greaterThan(1), reason: 'packet must have multiple frames');

    final assembler = FragmentAssembler(mtu: 247);
    for (var i = 0; i < frames.length; i++) {
      final r = assembler.feed(frames[i]);
      if (i < frames.length - 1) {
        expect(r, isA<Assembling>(), reason: 'frame $i must not be rejected');
      }
    }
  });

  test('slicer reproduces valid golden frames byte for byte', () {
    for (final v in tv.kFragmentVectors) {
      final exp = v.expect;
      if (exp is! tv.Reassembled) continue;
      final frames = slicePacket(
        mtu: v.mtu,
        kind: kindOf(exp.packetKind),
        messageId: exp.messageId,
        jsonText: exp.jsonText,
      );
      expect(frames, v.frames, reason: '${v.id} slices match golden frames exactly');
    }
  });

  test('slicer rejects packets above 4096 bytes or 255 fragments', () {
    expect(
      () => slicePacket(
        mtu: 247,
        kind: ProvPacketKind.request,
        messageId: 1,
        jsonText: 'A' * 4302,
      ),
      throwsArgumentError,
      reason: 'logical packet exceeds 4096 bytes',
    );
    expect(
      () => slicePacket(
        mtu: 23,
        kind: ProvPacketKind.request,
        messageId: 1,
        jsonText: 'A' * 3826,
      ),
      throwsArgumentError,
      reason: '3826 bytes at MTU 23 requires 256 fragments, beyond fragment_count',
    );
  });

  test('message IDs are independent per direction and wrap modulo 256', () {
    final allocator = MessageIdAllocator(start: 254);
    expect([
      allocator.next(),
      allocator.next(),
      allocator.next(),
      allocator.next()
    ], [
      254,
      255,
      0,
      1
    ]);
  });
}
