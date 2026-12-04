/// Session exceptions shared by the client and state machine.
library;

/// Session client exception: reason is stable for UI mapping and message carries device
/// details. Envelope failures indicate protocol corruption and go through transport's
/// frameErrors.
final class ProvSessionException implements Exception {
  const ProvSessionException(this.reason, [this.message]);

  final String reason;
  final String? message;

  @override
  String toString() => message == null
      ? 'ProvSessionException($reason)'
      : 'ProvSessionException($reason: $message)';
}
