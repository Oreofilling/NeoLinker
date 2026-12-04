/// Protocol v2.0 operation and error enums with wire-name lookups.
library;

/// All six v2.0 operations.
enum ProvOp {
  deviceInfoGet('device.info.get'),
  communicationCapabilitiesGet('communication.capabilities.get'),
  communicationScan('communication.scan'),
  configSet('config.set'),
  configGet('config.get'),
  sessionClose('session.close');

  const ProvOp(this.wireName);
  final String wireName;
}

/// Looks up an operation by wire name; unknown operations return null and remain
/// decodable.
ProvOp? provOpFromWire(String opName) {
  for (final op in ProvOp.values) {
    if (op.wireName == opName) return op;
  }
  return null;
}

/// All nine v2.0 error codes cover validation/storage, not runtime networking failures.
enum ProvErrorCode {
  invalidMessage('INVALID_MESSAGE'),
  unsupportedVersion('UNSUPPORTED_VERSION'),
  unsupportedOperation('UNSUPPORTED_OPERATION'),
  invalidArgument('INVALID_ARGUMENT'),
  busy('BUSY'),
  sectionNotSupported('SECTION_NOT_SUPPORTED'),
  fieldNotSupported('FIELD_NOT_SUPPORTED'),
  storageFailed('STORAGE_FAILED'),
  internalError('INTERNAL_ERROR');

  const ProvErrorCode(this.wireName);
  final String wireName;
}

/// Looks up a raw error code, returning null for unknown values.
ProvErrorCode? provErrorCodeFromWire(String codeName) {
  for (final code in ProvErrorCode.values) {
    if (code.wireName == codeName) return code;
  }
  return null;
}

/// Device apply hint for display only; do not poll based on it.
enum ApplyHint { immediate, reconnect, reboot }
