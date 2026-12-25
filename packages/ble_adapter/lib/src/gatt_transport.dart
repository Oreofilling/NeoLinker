/// Connects envelope requests/events to a fragment pump. Encode, slice, and write C2D
/// sequentially; reassemble D2C, decode envelopes, correlate response IDs, and publish
/// events separately.
library;

import 'dart:async';

import 'package:ct_prov_core/ct_prov_core.dart';

import 'gatt_channel.dart';

/// Default request timeout; ten seconds allows the slow scan/write device paths.
const Duration kDefaultRequestTimeout = Duration(seconds: 10);

final class CtProvGattTransport implements ProvTransport {
  CtProvGattTransport(this._channel);

  final CtGattChannel _channel;
  StreamSubscription<List<int>>? _d2cSub;
  StreamSubscription<int>? _mtuSub;

  FragmentAssembler _assembler = FragmentAssembler(mtu: 23);
  final MessageIdAllocator _messageIds = MessageIdAllocator();
  final _pending = <int, Completer<ProvResponse>>{};
  final _events = StreamController<ProvEvent>.broadcast();
  final _frameErrors = StreamController<String>.broadcast();
  Future<void>? _writeTail;
  int _ignoredResponses = 0;
  bool _closed = false;

  static int _sanitizedMtu(int raw) => raw < 23 ? 23 : raw;

  /// Device-initiated events; protocol v2.0 defines only protocol.error.
  Stream<ProvEvent> get events => _events.stream;

  /// Fragment rejection tokens, envelope-prefixed decode failures, and mtu_changed when
  /// MTU reconstruction discards an unfinished buffer.
  Stream<String> get frameErrors => _frameErrors.stream;

  /// Responses with no matching pending request; the protocol requires ignoring them.
  int get ignoredResponses => _ignoredResponses;

  /// Current MTU from the channel.
  int get mtu => _channel.mtu;

  /// Starts the pump once D2C subscription is established.
  void start() {
    if (_d2cSub != null) return;
    _assembler = FragmentAssembler(mtu: _sanitizedMtu(_channel.mtu));
    _d2cSub = _channel.d2cFrames.listen(_onFrame);
    _mtuSub = _channel.mtuChanges.listen((newMtu) {
      if (_assembler.hasPartialAssembly) {
        _frameErrors.add('mtu_changed');
      }
      _assembler = FragmentAssembler(mtu: _sanitizedMtu(newMtu));
    });
  }

  /// Stops pumping and releases stream resources.
  @override
  Future<void> close() async {
    _closed = true;
    // Cancellation and closing take effect immediately (a cancelled
    // subscription stops receiving), but their futures only settle after the
    // SDK drains internal queues — which some event loops (including the
    // fake_async test clock) never do. close() must return deterministically
    // so callers driving cleanup chains can never stall on stream teardown.
    unawaited(_d2cSub?.cancel());
    unawaited(_mtuSub?.cancel());
    _d2cSub = null;
    _mtuSub = null;
    unawaited(_events.close());
    unawaited(_frameErrors.close());
    for (final completer in _pending.values) {
      // A sender still inside the write loop has not attached a listener to
      // the completer yet; without ignore() the delivered error would surface
      // as an unhandled async error before the sender's await can catch it.
      completer.future.ignore();
      completer.completeError(
        StateError('transport closed before response arrived'),
      );
    }
    _pending.clear();
  }

  /// Sends ordered frames and awaits a reassembled response with the same envelope ID.
  /// Duplicate pending IDs throw ArgumentError.
  @override
  Future<ProvResponse> sendRequest(
    ProvRequest request, {
    Duration timeout = kDefaultRequestTimeout,
  }) async {
    if (_closed) {
      throw StateError('transport closed before request sent');
    }
    if (_pending.containsKey(request.id)) {
      throw ArgumentError('request id ${request.id} already in flight');
    }
    final completer = Completer<ProvResponse>();
    _pending[request.id] = completer;
    final writeSlot = Completer<void>();
    var writeAcquired = false;
    // One overall round-trip timer spans write-lock wait, C2D writes, and the
    // D2C response wait so a stalled write cannot hang past [timeout].
    final timer = Timer(timeout, () {
      if (!completer.isCompleted) {
        completer.completeError(
          TimeoutException('request timed out', timeout),
        );
      }
      // If this request owns the wire and stalled inside writeC2d, release the
      // write slot so retries or subsequent requests are not wedged forever.
      if (writeAcquired && !writeSlot.isCompleted) {
        if (identical(_writeTail, writeSlot.future)) {
          _writeTail = null;
        }
        writeSlot.complete();
      }
    });
    try {
      unawaited(
        _enqueueWrite(
          writeSlot,
          onAcquired: () => writeAcquired = true,
          action: () async {
            if (_closed || completer.isCompleted) return;
            final frames = slicePacket(
              mtu: _sanitizedMtu(_channel.mtu),
              kind: ProvPacketKind.request,
              messageId: _messageIds.next(),
              jsonText: encodeRequest(
                id: request.id,
                op: request.opName,
                data: request.data,
              ),
            );
            for (final frame in frames) {
              // A close mid-write (link lost) or timeout aborts the remaining
              // fragments — the device drops the incomplete packet and the caller
              // redelivers the whole config.set over a fresh link.
              if (_closed || completer.isCompleted) break;
              await _channel.writeC2d(frame);
            }
          },
        ).catchError((Object error, StackTrace stackTrace) {
          if (!completer.isCompleted) {
            completer.completeError(error, stackTrace);
          }
        }),
      );
      return await completer.future;
    } finally {
      timer.cancel();
      // A write can fail before timeout, for example after Windows removes the device.
      // Always remove pending IDs after writes, timeout, or normal response.
      if (identical(_pending[request.id], completer)) {
        _pending.remove(request.id);
      }
    }
  }

  /// Serializes multi-frame C2D writes across concurrent requests so fragments
  /// from different message IDs never interleave on the wire. On the common
  /// uncontended path [action] starts synchronously without extra microtasks.
  Future<void> _enqueueWrite(
    Completer<void> slot, {
    required void Function() onAcquired,
    required Future<void> Function() action,
  }) async {
    final previous = _writeTail;
    _writeTail = slot.future;
    try {
      if (previous != null) {
        await previous;
      }
      onAcquired();
      await action();
    } finally {
      if (identical(_writeTail, slot.future)) {
        _writeTail = null;
      }
      if (!slot.isCompleted) {
        slot.complete();
      }
    }
  }

  void _onFrame(List<int> frame) {
    switch (_assembler.feed(frame)) {
      case Assembled packet:
        _handlePacket(packet.packet);
      case FeedRejected rejection:
        _frameErrors.add(rejection.reason);
      case Assembling():
        break;
    }
  }

  void _handlePacket(ProvPacket packet) {
    final ProvEnvelope envelope;
    try {
      envelope = decodeEnvelope(packet.bytes);
    } on ProvEnvelopeException catch (e) {
      _frameErrors.add('envelope:${e.reason}');
      return;
    }
    switch (envelope) {
      case ProvResponse response:
        final completer = _pending.remove(response.id);
        if (completer == null || completer.isCompleted) {
          // Ignore responses that cannot be correlated to a pending request.
          _ignoredResponses++;
        } else {
          completer.complete(response);
        }
      case ProvEvent event:
        _events.add(event);
      case ProvRequest():
        // Requests are invalid on D2C; count as ignored and emit a diagnostic.
        _ignoredResponses++;
        _frameErrors.add('envelope:unexpected_request');
    }
  }
}
