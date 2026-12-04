/// Sender-side fragment slicer and message ID allocator. Nonfinal fragments fill
/// payload_max and match golden vectors byte for byte.
library;

import 'dart:convert' show utf8;

import 'fragment.dart';

/// Slices a logical packet by MTU into ordered frames with five-byte headers.
///
/// Throws [ArgumentError] above 4096 bytes or 255 fragments. At MTU 23 the fragment
/// limit permits at most 3825 bytes.
List<List<int>> slicePacket({
  required int mtu,
  required ProvPacketKind kind,
  required int messageId,
  required String jsonText,
}) {
  final payloadMax = mtu - 3 - kFragmentHeaderSize;
  if (payloadMax < 1) {
    throw ArgumentError('mtu too small: $mtu (payload_max must be at least 1)');
  }
  final bytes = utf8.encode(jsonText);
  if (bytes.isEmpty) {
    throw ArgumentError('packet payload must not be empty');
  }
  if (bytes.length > kMaxLogicalPacketBytes) {
    throw ArgumentError(
        'packet exceeds limit: ${bytes.length} > $kMaxLogicalPacketBytes');
  }
  final count = (bytes.length + payloadMax - 1) ~/ payloadMax;
  if (count > 255) {
    throw ArgumentError(
        'needs $count fragments at MTU $mtu, over fragment_count limit 255');
  }
  final frames = <List<int>>[
    for (var i = 0; i < bytes.length; i += payloadMax)
      [
        kFragmentMagicVersion, kind.wireByte, messageId % 256, //
        i ~/ payloadMax,
        count,
        ...bytes.sublist(
            i, i + payloadMax > bytes.length ? bytes.length : i + payloadMax),
      ],
  ];
  return frames;
}

/// One message_id allocator per direction, incrementing modulo 256.
final class MessageIdAllocator {
  MessageIdAllocator({int start = 0}) : _next = start % 256;

  int _next;

  /// Returns the next message_id, cycling through 0..255.
  int next() {
    final id = _next;
    _next = (_next + 1) % 256;
    return id;
  }
}
