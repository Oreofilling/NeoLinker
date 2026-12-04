/// Retries the complete connection sequence after setup failures.
///
/// On Windows, universal_ble caches services and characteristics once at connection.
/// Empty tables or stale handles make later GATT operations hang or report Unreachable;
/// rediscovery reads the same cache. Disconnect and reconnect to rebuild it. This
/// helper runs attempt, caller rollback, pause, and fresh retry.
library;

import 'dart:async';

/// Default attempt count: initial connection plus two retries.
const int kConnectRetryAttempts = 3;

/// Pause before retry so the peripheral can advertise again and the OS can release the
/// link.
const Duration kConnectRetryPause = Duration(milliseconds: 800);

/// Runs [attempt], waits [pause] after retryable failures, and throws the last error
/// when attempts are exhausted.
///
/// [retryOn] defaults to retrying all errors; callers can exclude deterministic
/// failures such as invalid arguments. [attempt] must roll back failed connections
/// itself; this helper has no connection semantics.
Future<T> runWithConnectRetry<T>(
  Future<T> Function() attempt, {
  int maxAttempts = kConnectRetryAttempts,
  Duration pause = kConnectRetryPause,
  bool Function(Object error)? retryOn,
}) async {
  if (maxAttempts < 1) {
    throw ArgumentError.value(maxAttempts, 'maxAttempts', 'must be >= 1');
  }
  Object? lastError;
  for (var attemptNo = 1; attemptNo <= maxAttempts; attemptNo++) {
    try {
      return await attempt();
    } catch (error) {
      if (retryOn != null && !retryOn(error)) {
        rethrow;
      }
      lastError = error;
      if (attemptNo < maxAttempts) {
        await Future<void>.delayed(pause);
      }
    }
  }
  throw lastError!;
}
