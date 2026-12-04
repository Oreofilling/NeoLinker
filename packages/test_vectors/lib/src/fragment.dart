/// GATT vectors cover five-byte headers, assembly rules, and invalid frames.
/// fragment_payload_max = ATT_MTU - 3 - 5; v2.0 has no fragment CRC.
library;

import 'dart:convert';
import 'dart:math' as math;

/// Expected fragment assembly result.
sealed class FragmentExpect {
  const FragmentExpect();
}

/// Successful assembly producing a complete JSON logical packet.
final class Reassembled extends FragmentExpect {
  const Reassembled({required this.packetKind, required this.messageId, required this.jsonText});

  /// Protocol packet kind: request, response, or event.
  final String packetKind;
  final int messageId;
  final String jsonText;
}

/// Assembly must reject and discard its buffer; reason identifies the protocol
/// termination condition.
final class Rejected extends FragmentExpect {
  const Rejected(this.reason);

  /// Stable rejection reasons cover magic, kind, order, missing/duplicate frames,
  /// header changes, the 4096-byte limit, and incomplete assembly. See vector
  /// expectations.
  final String reason;
}

/// Fragment vector with ATT write/indication frames in arrival order, including
/// five-byte headers.
final class FragmentVector {
  const FragmentVector({
    required this.id,
    required this.description,
    required this.mtu,
    required this.frames,
    required this.expect,
  });

  final String id;
  final String description;
  final int mtu;
  final List<List<int>> frames;
  final FragmentExpect expect;
}

/// Fragment header constants.
const int kFragmentMagicVersion = 0xC1;
const int kPacketKindRequest = 0x01;
const int kPacketKindResponse = 0x02;
const int kPacketKindEvent = 0x03;
const int kPacketKindProtocolError = 0x7F;
const int kFragmentHeaderSize = 5;
const int kMaxLogicalPacketBytes = 4096;

/// Slices JSON by MTU, filling payload_max for nonfinal fragments.
List<List<int>> _frames({required int mtu, required int kind, required int messageId, required String jsonText}) {
  final bytes = utf8.encode(jsonText);
  final maxPayload = mtu - 3 - kFragmentHeaderSize;
  final frames = <List<int>>[];
  for (var i = 0; i < bytes.length; i += maxPayload) {
    final end = math.min(i + maxPayload, bytes.length);
    frames.add([
      kFragmentMagicVersion, kind, messageId, frames.length, //
      (bytes.length + maxPayload - 1) ~/ maxPayload, ...bytes.sublist(i, end),
    ]);
  }
  return frames;
}

/// Builds valid ASCII config.set JSON of exactly [total] bytes, padded with A.
String _exactSizedJson(int total) {
  const head = '{"id":20,"op":"config.set","data":{"wifi":{"ssid":"';
  const tail = '"}}}';
  final pad = total - head.length - tail.length;
  assert(pad >= 1, 'total is too small: $total');
  return head + 'A' * pad + tail;
}

const String _deviceInfoReq = '{"id":1,"op":"device.info.get","data":{}}';
const String _protocolErrorEvent =
    '{"seq":2,"event":"protocol.error","data":{"code":"INVALID_MESSAGE","message":"fragment reassembly timeout"}}';

final List<FragmentVector> kFragmentVectors = [
  FragmentVector(
    id: 'frag-single-large-mtu',
    description: '41-byte request fits one frame at MTU 61 with payload_max 53',
    mtu: 61,
    frames: _frames(mtu: 61, kind: kPacketKindRequest, messageId: 7, jsonText: _deviceInfoReq),
    expect: Reassembled(packetKind: 'request', messageId: 7, jsonText: _deviceInfoReq),
  ),
  FragmentVector(
    id: 'frag-multi-mtu23',
    description: 'MTU 23 baseline splits 41 bytes into 15/15/11',
    mtu: 23,
    frames: _frames(mtu: 23, kind: kPacketKindRequest, messageId: 7, jsonText: _deviceInfoReq),
    expect: Reassembled(packetKind: 'request', messageId: 7, jsonText: _deviceInfoReq),
  ),
  FragmentVector(
    id: 'frag-max-3825-mtu23',
    description: 'MTU 23 limit: 255 fragments of 15 bytes, totaling 3825 bytes',
    mtu: 23,
    frames: _frames(mtu: 23, kind: kPacketKindRequest, messageId: 9, jsonText: _exactSizedJson(3825)),
    expect: Reassembled(packetKind: 'request', messageId: 9, jsonText: _exactSizedJson(3825)),
  ),
  FragmentVector(
    id: 'frag-oversize-4302',
    description: 'Reject 18 fragments of 239 bytes at MTU 247: 4302 exceeds 4096',
    mtu: 247,
    frames: _frames(mtu: 247, kind: kPacketKindRequest, messageId: 3, jsonText: _exactSizedJson(4302)),
    expect: const Rejected('oversized'),
  ),
  FragmentVector(
    id: 'frag-response-kind',
    description: 'Multi-frame RESPONSE assembly at MTU 23',
    mtu: 23,
    frames: _frames(
      mtu: 23,
      kind: kPacketKindResponse,
      messageId: 4,
      jsonText: '{"id":1,"op":"device.info.result","ok":true,"data":{"device_name":"NE101-A1B2C3",'
          '"serial_number":"NE101202610270001","model":"NE101","firmware":"1.8.0",'
          '"power":["battery"],"protocol_version":1}}',
    ),
    expect: Reassembled(
      packetKind: 'response',
      messageId: 4,
      jsonText: '{"id":1,"op":"device.info.result","ok":true,"data":{"device_name":"NE101-A1B2C3",'
          '"serial_number":"NE101202610270001","model":"NE101","firmware":"1.8.0",'
          '"power":["battery"],"protocol_version":1}}',
    ),
  ),
  FragmentVector(
    id: 'frag-event-kind',
    description: 'Single-frame protocol.error EVENT at MTU 131',
    mtu: 131,
    frames: _frames(mtu: 131, kind: kPacketKindEvent, messageId: 2, jsonText: _protocolErrorEvent),
    expect: Reassembled(packetKind: 'event', messageId: 2, jsonText: _protocolErrorEvent),
  ),
  FragmentVector(
    id: 'frag-bad-magic',
    description: 'Second-frame magic 0xC0 discards assembly and may report INVALID_MESSAGE',
    mtu: 23,
    frames: () {
      final f = _frames(mtu: 23, kind: kPacketKindRequest, messageId: 7, jsonText: _deviceInfoReq);
      f[1] = [0xC0, ...f[1].sublist(1)];
      return f;
    }(),
    expect: const Rejected('bad_magic'),
  ),
  FragmentVector(
    id: 'frag-unknown-packet-kind',
    description: 'Unknown first-frame packet kind 0x7E discards assembly',
    mtu: 23,
    frames: () {
      final f = _frames(mtu: 23, kind: kPacketKindRequest, messageId: 7, jsonText: _deviceInfoReq);
      f[0] = [kFragmentMagicVersion, 0x7E, ...f[0].sublist(2)];
      return f;
    }(),
    expect: const Rejected('unknown_packet_kind'),
  ),
  FragmentVector(
    id: 'frag-out-of-order',
    description: 'Out-of-order index 1 before 0 aborts assembly',
    mtu: 23,
    frames: () {
      final f = _frames(mtu: 23, kind: kPacketKindRequest, messageId: 7, jsonText: _deviceInfoReq);
      return [f[1], f[0], f[2]];
    }(),
    expect: const Rejected('out_of_order'),
  ),
  FragmentVector(
    id: 'frag-missing-last',
    description: 'Three-fragment message missing its final frame remains incomplete',
    mtu: 23,
    frames: () {
      final f = _frames(mtu: 23, kind: kPacketKindRequest, messageId: 7, jsonText: _deviceInfoReq);
      return f.sublist(0, 2);
    }(),
    expect: const Rejected('incomplete'),
  ),
  FragmentVector(
    id: 'frag-duplicate-index',
    description: 'Duplicate index 0 aborts assembly',
    mtu: 23,
    frames: () {
      final f = _frames(mtu: 23, kind: kPacketKindRequest, messageId: 7, jsonText: _deviceInfoReq);
      return [f[0], f[0], f[1], f[2]];
    }(),
    expect: const Rejected('duplicate_fragment'),
  ),
  FragmentVector(
    id: 'frag-header-changed',
    description: 'Changing fragment_count from 3 to 2 mid-message aborts assembly',
    mtu: 23,
    frames: () {
      final f = _frames(mtu: 23, kind: kPacketKindRequest, messageId: 7, jsonText: _deviceInfoReq);
      f[1] = [kFragmentMagicVersion, kPacketKindRequest, 7, 1, 2, ...f[1].sublist(kFragmentHeaderSize)];
      return f;
    }(),
    expect: const Rejected('header_changed'),
  ),
];
