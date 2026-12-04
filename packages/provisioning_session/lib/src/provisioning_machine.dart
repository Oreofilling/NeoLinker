/// Unified provisioning session state machine.
///
/// Pure transition table: adapter callbacks publish through the machine, and injected
/// hooks stop discovery/release links on phase entry. Illegal transitions throw
/// [StateError]. The controller serializes calls and filters late events by phase.
///
/// Supports rescanning from ScanEmpty, cancelling GuideScanning, and entering Cleaning
/// from any phase for restart/exit.
library;

import 'dart:async';

/// All session phases. stored labels the Delivering-to-Completed transition rather than
/// a separate state.
enum SessionPhase {
  selfChecking,
  scanning,
  resultsAvailable,
  scanEmpty,
  guideScanning,
  showingGuide,
  connecting,
  webBrowsing,
  readingCapabilities,
  choosingSections,
  editingConfig,
  delivering,
  operationError,
  linkLost,
  connectionError,
  capabilityError,
  completed,
  cleaning,
}

/// Legal transition table mapping each source phase to its reachable phases.
const Map<SessionPhase, Set<SessionPhase>> kLegalTransitions = {
  SessionPhase.selfChecking: {
    SessionPhase.scanning,
    SessionPhase.cleaning,
  },
  SessionPhase.scanning: {
    SessionPhase.resultsAvailable,
    SessionPhase.scanEmpty,
    SessionPhase.guideScanning,
    SessionPhase.cleaning,
  },
  SessionPhase.scanEmpty: {
    SessionPhase.guideScanning,
    SessionPhase.scanning,
    SessionPhase.cleaning,
  },
  SessionPhase.guideScanning: {
    SessionPhase.showingGuide,
    SessionPhase.scanning,
    SessionPhase.cleaning,
  },
  SessionPhase.showingGuide: {
    SessionPhase.scanning,
    SessionPhase.cleaning,
  },
  SessionPhase.resultsAvailable: {
    SessionPhase.connecting,
    SessionPhase.cleaning,
  },
  SessionPhase.connecting: {
    SessionPhase.webBrowsing,
    SessionPhase.readingCapabilities,
    SessionPhase.connectionError,
    SessionPhase.cleaning,
  },
  SessionPhase.webBrowsing: {SessionPhase.cleaning},
  SessionPhase.readingCapabilities: {
    SessionPhase.choosingSections,
    SessionPhase.capabilityError,
    SessionPhase.cleaning,
  },
  SessionPhase.choosingSections: {
    SessionPhase.editingConfig,
    SessionPhase.linkLost,
    SessionPhase.cleaning,
  },
  SessionPhase.editingConfig: {
    SessionPhase.delivering,
    SessionPhase.linkLost,
    SessionPhase.cleaning,
  },
  SessionPhase.delivering: {
    SessionPhase.completed,
    SessionPhase.operationError,
    SessionPhase.linkLost,
    SessionPhase.cleaning,
  },
  SessionPhase.operationError: {
    SessionPhase.editingConfig,
    SessionPhase.linkLost,
    SessionPhase.cleaning,
  },
  SessionPhase.linkLost: {
    SessionPhase.choosingSections,
    SessionPhase.editingConfig,
    SessionPhase.cleaning,
  },
  SessionPhase.connectionError: {
    SessionPhase.resultsAvailable,
    SessionPhase.cleaning,
  },
  SessionPhase.capabilityError: {
    SessionPhase.resultsAvailable,
    SessionPhase.cleaning,
  },
  SessionPhase.completed: {SessionPhase.cleaning},
  SessionPhase.cleaning: {SessionPhase.scanning},
};

/// Problem payload: phase identifies where it occurred, reason is stable for UI
/// localization, and message carries device/diagnostic details.
final class SessionProblem {
  const SessionProblem(this.phase, this.reason, [this.message]);

  final SessionPhase phase;
  final String reason;
  final String? message;

  @override
  String toString() => message == null
      ? 'SessionProblem(${phase.name}/$reason)'
      : 'SessionProblem(${phase.name}/$reason: $message)';
}

/// Starts in selfChecking. After a session, [cleanup] resumes scanning or [dispose]
/// closes the machine.
final class ProvisioningMachine {
  ProvisioningMachine({
    Future<void> Function()? onStopSources,
    Future<void> Function()? onReleaseLink,
  })  : _stopSources = onStopSources,
        _releaseLink = onReleaseLink;

  final Future<void> Function()? _stopSources;
  final Future<void> Function()? _releaseLink;

  SessionPhase _phase = SessionPhase.selfChecking;
  final StreamController<SessionPhase> _phaseChanges =
      StreamController<SessionPhase>.broadcast();
  final StreamController<SessionProblem> _problems =
      StreamController<SessionProblem>.broadcast();

  /// Current phase.
  SessionPhase get phase => _phase;

  /// Emits phase changes only; read [phase] for the initial value.
  Stream<SessionPhase> get phaseChanges => _phaseChanges.stream;

  /// Problems from self-check, connection, capabilities, delivery, and generic protocol
  /// errors.
  Stream<SessionProblem> get problems => _problems.stream;

  /// Whether [dispose] has closed the streams.
  bool get isClosed => _phaseChanges.isClosed && _problems.isClosed;

  void _transition(SessionPhase to) {
    final legal = kLegalTransitions[_phase]!;
    if (!legal.contains(to)) {
      throw StateError('illegal transition ${_phase.name} -> ${to.name}');
    }
    _phase = to;
    _phaseChanges.add(to);
  }

  void _publish(String reason, [String? message]) {
    _problems.add(SessionProblem(_phase, reason, message));
  }

  /// Completes self-check: a usable environment enters scanning; otherwise remain and
  /// publish a problem. Can be called again after repair.
  void completeSelfCheck({required bool canProceed, String? detail}) {
    if (canProceed) {
      _transition(SessionPhase.scanning);
    } else {
      _publish('environment_blocked', detail);
    }
  }

  /// Candidates appeared during scanning.
  void reportCandidate() => _transition(SessionPhase.resultsAvailable);

  /// Scan timed out without candidates.
  void reportScanTimeout() => _transition(SessionPhase.scanEmpty);

  /// Rescans after empty results or a guide flow.
  void rescan() => _transition(SessionPhase.scanning);

  /// Enters guided QR scanning.
  void beginGuideScan() => _transition(SessionPhase.guideScanning);

  /// Guide QR parsing succeeded.
  void guideParsed() => _transition(SessionPhase.showingGuide);

  /// Cancels the guide and returns to regular scanning.
  void cancelGuideScan() => _transition(SessionPhase.scanning);

  /// Selects a candidate, transitions, then stops discovery. Retain registry entries
  /// for reselection after failure.
  Future<void> selectCandidate() async {
    _transition(SessionPhase.connecting);
    await _stopSources?.call();
  }

  /// Link setup finished: connected, paired/encrypted, subscribed to D2C, and pumping
  /// transport.
  void transportReady() => _transition(SessionPhase.readingCapabilities);

  /// softAP join succeeded in web-console mode (M5): the link is held for
  /// the device web page opened in the browser; the only way out is
  /// [cleanup], which releases the link (restoring the previous Wi-Fi)
  /// and returns to the scan loop. No capability read runs in this mode.
  void webLinkReady() => _transition(SessionPhase.webBrowsing);

  /// Capability read finished.
  void capabilitiesRead() => _transition(SessionPhase.choosingSections);

  /// Connection failed: enter connectionError and release the link.
  Future<void> failConnection(String reason, [String? message]) async {
    _transition(SessionPhase.connectionError);
    _publish(reason, message);
    await _releaseLink?.call();
  }

  /// Capability read failed: enter capabilityError and release the link.
  Future<void> failCapabilities(String reason, [String? message]) async {
    _transition(SessionPhase.capabilityError);
    _publish(reason, message);
    await _releaseLink?.call();
  }

  /// Returns to candidates after connection/capability failure; the failed link is
  /// already released.
  void switchCandidate() => _transition(SessionPhase.resultsAvailable);

  /// Selects configuration sections and enters form editing.
  void beginEditing() => _transition(SessionPhase.editingConfig);

  /// Submits the form and enters delivery.
  void beginDelivery() => _transition(SessionPhase.delivering);

  /// config.set persisted successfully.
  void deliveryStored() => _transition(SessionPhase.completed);

  /// Rejected delivery due to validation/storage enters operationError. [editAgain]
  /// returns to editing.
  void failOperation(String reason, [String? message]) {
    _transition(SessionPhase.operationError);
    _publish(reason, message);
  }

  /// Edits and retries after failed delivery.
  void editAgain() => _transition(SessionPhase.editingConfig);

  /// Link dropped mid session (BLE supervision timeout / device sleep):
  /// everything being edited is kept; a successful reconnect re-enters in
  /// place via [linkRestored]. The controller releases the link before
  /// calling (the disconnect event itself is the release signal).
  void markLinkLost() => _transition(SessionPhase.linkLost);

  /// Reconnect succeeded: back to editing when a module is open, otherwise
  /// back to module selection.
  void linkRestored({required bool editing}) => _transition(
        editing ? SessionPhase.editingConfig : SessionPhase.choosingSections,
      );

  /// Cleanup from any phase releases the link and stops discovery, then resumes
  /// scanning. Hooks must be reentrant because resources may already be
  /// stopped/disconnected.
  Future<void> cleanup() async {
    if (_phase == SessionPhase.cleaning) return;
    _transition(SessionPhase.cleaning);
    await _releaseLink?.call();
    await _stopSources?.call();
    _transition(SessionPhase.scanning);
  }

  /// Publishes a problem without changing phase, such as frame errors or late events.
  void reportProblem(String reason, [String? message]) =>
      _publish(reason, message);

  /// Closes streams without transitions or hooks; call [cleanup] before disposing.
  Future<void> dispose() async {
    await _phaseChanges.close();
    await _problems.close();
  }
}
