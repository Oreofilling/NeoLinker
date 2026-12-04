/// One-direction GATT reassembler validating headers, order, and total size. Feed ATT
/// writes/indications to obtain packets or rejection reasons. The protocol permits one
/// pending assembly per direction, so use a separate instance for each direction.
library;

import 'dart:convert' show utf8;

/// Fragment header constants and limits.
const int kFragmentMagicVersion = 0xC1;
const int kPacketKindRequest = 0x01;
const int kPacketKindResponse = 0x02;
const int kPacketKindEvent = 0x03;
const int kPacketKindProtocolError = 0x7F;
const int kFragmentHeaderSize = 5;
const int kMaxLogicalPacketBytes = 4096;

/// Logical packet kinds matching protocol packet_kind byte values.
enum ProvPacketKind {
  request(kPacketKindRequest),
  response(kPacketKindResponse),
  event(kPacketKindEvent),
  protocolError(kPacketKindProtocolError);

  const ProvPacketKind(this.wireByte);
  final int wireByte;

  /// Looks up a byte value; unknown values return null for reassembler rejection.
  static ProvPacketKind? fromWireByte(int byte) {
    for (final kind in ProvPacketKind.values) {
      if (kind.wireByte == byte) return kind;
    }
    return null;
  }
}

/// A reassembled logical packet; bytes excludes fragment headers.
final class ProvPacket {
  const ProvPacket({
    required this.kind,
    required this.messageId,
    required this.bytes,
  });

  final ProvPacketKind kind;

  /// Fragment message_id, distinct from the envelope request ID sequence.
  final int messageId;
  final List<int> bytes;

  /// Strict UTF-8 JSON text; invalid UTF-8 throws FormatException. Use
  /// decodeEnvelope(bytes) for classified decode failures.
  String get jsonText => utf8.decode(bytes);
}

/// Assembly state after feeding one frame.
sealed class FeedResult {
  const FeedResult();
}

/// Frame accepted; waiting for further fragments.
final class Assembling extends FeedResult {
  const Assembling();
}

/// Complete packet produced and assembly buffer reset.
final class Assembled extends FeedResult {
  const Assembled(this.packet);
  final ProvPacket packet;
}

/// Protocol violation discarding the current buffer. reason is stable across endpoints
/// and golden vectors.
final class FeedRejected extends FeedResult {
  const FeedRejected(this.reason);
  final String reason;
}

/// One-direction reassembler; feed each frame and branch on [FeedResult].
final class FragmentAssembler {
  FragmentAssembler({required this.mtu})
      : payloadMax = mtu - 3 - kFragmentHeaderSize {
    if (payloadMax < 1) {
      throw ArgumentError(
          'mtu too small: $mtu (payload_max must be at least 1)');
    }
  }

  /// Known MTU for local slicing only. Receive-side nonfinal sizes are not checked
  /// against it; see feed.
  final int mtu;
  final int payloadMax;

  int? _kindByte;
  int? _messageId;
  int? _count;
  int _expectedIndex = 0;
  final List<int> _buffer = [];

  /// Whether an incomplete assembly is buffered.
  bool get hasPartialAssembly => _kindByte != null;

  /// Feeds one frame including its five-byte header; does not retain the caller's list.
  FeedResult feed(List<int> frame) {
    if (frame.length < kFragmentHeaderSize) {
      return _reject('malformed_frame');
    }
    final magic = frame[0];
    final kindByte = frame[1];
    final messageId = frame[2];
    final index = frame[3];
    final count = frame[4];

    if (magic != kFragmentMagicVersion) return _reject('bad_magic');
    if (ProvPacketKind.fromWireByte(kindByte) == null) {
      return _reject('unknown_packet_kind');
    }

    if (_kindByte == null) {
      if (count < 1) return _reject('malformed_frame');
      if (index != 0) return _reject('out_of_order');
      _kindByte = kindByte;
      _messageId = messageId;
      _count = count;
      _expectedIndex = 0;
    } else if (kindByte != _kindByte ||
        messageId != _messageId ||
        count != _count) {
      return _reject('header_changed');
    } else if (index < _expectedIndex) {
      return _reject('duplicate_fragment');
    } else if (index > _expectedIndex) {
      return _reject('out_of_order');
    }

    _buffer.addAll(frame.sublist(kFragmentHeaderSize));
    if (_buffer.length > kMaxLogicalPacketBytes) return _reject('oversized');

    final isFinal = index == _count! - 1;
    if (!isFinal) {
      // Do not enforce nonfinal payload size against the local MTU: a failed Windows
      // query may fall back to 23 while the peer uses 256. Validate order, count, and
      // total size; filling payload_max is a sender constraint.
      _expectedIndex = index + 1;
      return const Assembling();
    }

    final packet = ProvPacket(
      kind: ProvPacketKind.fromWireByte(_kindByte!)!,
      messageId: _messageId!,
      bytes: List<int>.of(_buffer),
    );
    _reset();
    return Assembled(packet);
  }

  FeedRejected _reject(String reason) {
    _reset();
    return FeedRejected(reason);
  }

  void _reset() {
    _kindByte = null;
    _messageId = null;
    _count = null;
    _expectedIndex = 0;
    _buffer.clear();
  }
}
