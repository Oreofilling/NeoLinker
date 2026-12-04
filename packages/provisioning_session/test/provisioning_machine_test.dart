import 'dart:async';

import 'package:provisioning_session/provisioning_session.dart';
import 'package:test/test.dart';

/// Creates a machine recording cleanup hook order.
(ProvisioningMachine, List<String>) makeMachine() {
  final calls = <String>[];
  final machine = ProvisioningMachine(
    onStopSources: () async => calls.add('stop_sources'),
    onReleaseLink: () async => calls.add('release_link'),
  );
  return (machine, calls);
}

/// Runs self-check, scanning, candidate selection, connection, capability reading, and
/// section selection.
ProvisioningMachine connectedMachine() {
  final (machine, _) = makeMachine();
  machine.completeSelfCheck(canProceed: true);
  machine.reportCandidate();
  machine.selectCandidate();
  machine.transportReady();
  machine.capabilitiesRead();
  return machine;
}

void main() {
  test('starts in selfChecking and phaseChanges emits later transitions only', () async {
    final (machine, _) = makeMachine();
    expect(machine.phase, SessionPhase.selfChecking);

    final emitted = machine.phaseChanges.take(2).toList();
    machine.completeSelfCheck(canProceed: true);
    machine.reportCandidate();
    expect(await emitted, [
      SessionPhase.scanning,
      SessionPhase.resultsAvailable,
    ]);
  });

  group('legal flows', () {
    test('scanning finds candidates', () {
      final (machine, _) = makeMachine();
      machine.completeSelfCheck(canProceed: true);
      machine.reportCandidate();
      expect(machine.phase, SessionPhase.resultsAvailable);
    });

    test('empty scan can rescan and find candidates', () {
      final (machine, _) = makeMachine();
      machine.completeSelfCheck(canProceed: true);
      machine.reportScanTimeout();
      machine.rescan();
      machine.reportCandidate();
      expect(machine.phase, SessionPhase.resultsAvailable);
    });

    test('guided scan shows the guide and returns to scanning', () {
      final (machine, _) = makeMachine();
      machine.completeSelfCheck(canProceed: true);
      machine.beginGuideScan();
      machine.guideParsed();
      machine.rescan();
      expect(machine.phase, SessionPhase.scanning);
    });

    test('cancelling the guide returns to scanning', () {
      final (machine, _) = makeMachine();
      machine.completeSelfCheck(canProceed: true);
      machine.beginGuideScan();
      machine.cancelGuideScan();
      expect(machine.phase, SessionPhase.scanning);
    });

    test('empty results can enter guided scanning', () {
      final (machine, _) = makeMachine();
      machine.completeSelfCheck(canProceed: true);
      machine.reportScanTimeout();
      machine.beginGuideScan();
      expect(machine.phase, SessionPhase.guideScanning);
    });

    test('connection sequence reaches section selection', () {
      final machine = connectedMachine();
      expect(machine.phase, SessionPhase.choosingSections);
    });

    test('editing delivers, completes, cleans up, and resumes scanning', () async {
      final machine = connectedMachine();
      machine.beginEditing();
      machine.beginDelivery();
      machine.deliveryStored();
      expect(machine.phase, SessionPhase.completed);
      await machine.cleanup();
      expect(machine.phase, SessionPhase.scanning);
    });

    test('failed delivery returns to editing for retry', () {
      final machine = connectedMachine();
      machine.beginEditing();
      machine.beginDelivery();
      machine.failOperation('storage_failed', 'STORAGE_FAILED');
      machine.editAgain();
      expect(machine.phase, SessionPhase.editingConfig);
    });

    test('link loss during editing resumes in place after reconnect', () {
      final machine = connectedMachine();
      machine.beginEditing();
      machine.markLinkLost();
      expect(machine.phase, SessionPhase.linkLost);
      machine.linkRestored(editing: true);
      expect(machine.phase, SessionPhase.editingConfig);
      machine.markLinkLost();
      machine.linkRestored(editing: false);
      expect(machine.phase, SessionPhase.choosingSections);
    });

    test('four session phases allow link loss and cleanup remains an escape', () async {
      // choosingSections (connectedMachine already stops there).
      final choosing = connectedMachine();
      choosing.markLinkLost();
      expect(choosing.phase, SessionPhase.linkLost);
      // Walk editingConfig -> delivering -> operationError in turn.
      final machine = connectedMachine();
      machine.beginEditing();
      machine.markLinkLost();
      machine.linkRestored(editing: true);
      machine.beginDelivery();
      machine.markLinkLost();
      expect(machine.phase, SessionPhase.linkLost);
      machine.linkRestored(editing: true);
      machine.beginDelivery();
      machine.failOperation('storage_failed');
      machine.markLinkLost();
      expect(machine.phase, SessionPhase.linkLost);
      await machine.cleanup();
      expect(machine.phase, SessionPhase.scanning);
    });

    test('completed rejects link loss because device restart is expected', () {
      final machine = connectedMachine();
      machine.beginEditing();
      machine.beginDelivery();
      machine.deliveryStored();
      expect(() => machine.markLinkLost(), throwsStateError);
    });
  });

  group('web mode holds the joined softAP link while browsing', () {
    test('connecting enters webBrowsing and cleanup releases the link', () async {
      final (machine, calls) = makeMachine();
      machine.completeSelfCheck(canProceed: true);
      machine.reportCandidate();
      await machine.selectCandidate();
      machine.webLinkReady();
      expect(machine.phase, SessionPhase.webBrowsing);

      await machine.cleanup();
      expect(machine.phase, SessionPhase.scanning);
      // The held link must go through the release hook on exit (restores
      // the pre-join Wi-Fi), same funnel as every other chain.
      expect(calls, contains('release_link'));
    });

    test('webBrowsing rejects capability transitions', () {
      final (machine, _) = makeMachine();
      machine.completeSelfCheck(canProceed: true);
      machine.reportCandidate();
      machine.selectCandidate();
      machine.webLinkReady();
      expect(
        () => machine.transportReady(),
        throwsStateError,
      );
      expect(
        () => machine.capabilitiesRead(),
        throwsStateError,
      );
    });

    test('only connecting can enter webBrowsing', () {
      final (machine, _) = makeMachine();
      machine.completeSelfCheck(canProceed: true);
      machine.reportCandidate();
      expect(() => machine.webLinkReady(), throwsStateError);
    });
  });

  group('resource cleanup hooks', () {
    test('candidate selection stops discovery without releasing the link', () async {
      final (machine, calls) = makeMachine();
      machine.completeSelfCheck(canProceed: true);
      machine.reportCandidate();
      await machine.selectCandidate();
      expect(calls, ['stop_sources']);
    });

    test('connection failure releases the link and allows candidate reselection', () async {
      final (machine, calls) = makeMachine();
      machine.completeSelfCheck(canProceed: true);
      machine.reportCandidate();
      await machine.selectCandidate();
      await machine.failConnection('connect_timeout');
      expect(calls, ['stop_sources', 'release_link']);
      expect(machine.phase, SessionPhase.connectionError);
      machine.switchCandidate();
      expect(machine.phase, SessionPhase.resultsAvailable);
    });

    test('capability failure releases the link before changing devices', () async {
      final (machine, calls) = makeMachine();
      machine.completeSelfCheck(canProceed: true);
      machine.reportCandidate();
      await machine.selectCandidate();
      machine.transportReady();
      await machine.failCapabilities('capabilities_error', 'BUSY');
      expect(calls, ['stop_sources', 'release_link']);
      machine.switchCandidate();
      expect(machine.phase, SessionPhase.resultsAvailable);
    });

    test('cleanup releases the link before stopping discovery and resumes scanning', () async {
      final (machine, calls) = makeMachine();
      machine.completeSelfCheck(canProceed: true);
      machine.reportCandidate();
      await machine.selectCandidate();
      machine.transportReady();
      await machine.cleanup();
      expect(calls, ['stop_sources', 'release_link', 'stop_sources']);
      expect(machine.phase, SessionPhase.scanning);
    });

    test('self-check can exit through cleanup', () async {
      final (machine, calls) = makeMachine();
      await machine.cleanup();
      expect(calls, ['release_link', 'stop_sources']);
      expect(machine.phase, SessionPhase.scanning);
    });

    test('concurrent cleanup releases resources once', () async {
      final (machine, calls) = makeMachine();
      machine.completeSelfCheck(canProceed: true);
      final first = machine.cleanup();
      final second = machine.cleanup();
      await Future.wait([first, second]);
      expect(calls, ['release_link', 'stop_sources']);
      expect(machine.phase, SessionPhase.scanning);
    });
  });

  group('problem stream', () {
    test('blocked self-check stays in place and publishes environment_blocked', () async {
      final (machine, _) = makeMachine();
      final emitted = machine.problems.take(1).toList();
      machine.completeSelfCheck(canProceed: false, detail: 'no radio');
      final problem = (await emitted).single;
      expect(problem.phase, SessionPhase.selfChecking);
      expect(problem.reason, 'environment_blocked');
      expect(problem.message, 'no radio');
      expect(machine.phase, SessionPhase.selfChecking);
      // A repeat self-check can proceed after repair.
      machine.completeSelfCheck(canProceed: true);
      expect(machine.phase, SessionPhase.scanning);
    });

    test('connection failure publishes its phase and reason', () async {
      final (machine, _) = makeMachine();
      machine.completeSelfCheck(canProceed: true);
      machine.reportCandidate();
      await machine.selectCandidate();
      final emitted = machine.problems.take(1).toList();
      await machine.failConnection('pairing_failed', 'timeout');
      final problem = (await emitted).single;
      expect(problem.phase, SessionPhase.connectionError);
      expect(problem.reason, 'pairing_failed');
    });

    test('reportProblem preserves the phase', () async {
      final (machine, _) = makeMachine();
      machine.completeSelfCheck(canProceed: true);
      final emitted = machine.problems.take(1).toList();
      machine.reportProblem('frame_error', 'crc mismatch');
      final problem = (await emitted).single;
      expect(problem.phase, SessionPhase.scanning);
      expect(machine.phase, SessionPhase.scanning);
    });
  });

  group('illegal transitions throw StateError', () {
    test('candidate report before self-check completion', () {
      final (machine, _) = makeMachine();
      expect(machine.reportCandidate, throwsStateError);
    });

    test('capability completion during scanning', () {
      final (machine, _) = makeMachine();
      machine.completeSelfCheck(canProceed: true);
      expect(machine.capabilitiesRead, throwsStateError);
    });

    test('candidate selection from empty results without rescanning', () {
      final (machine, _) = makeMachine();
      machine.completeSelfCheck(canProceed: true);
      machine.reportScanTimeout();
      expect(machine.selectCandidate, throwsStateError);
    });

    test('section selection during connecting', () {
      final (machine, _) = makeMachine();
      machine.completeSelfCheck(canProceed: true);
      machine.reportCandidate();
      machine.selectCandidate();
      expect(machine.capabilitiesRead, throwsStateError);
    });

    test('duplicate transportReady during readingCapabilities', () {
      final (machine, _) = makeMachine();
      machine.completeSelfCheck(canProceed: true);
      machine.reportCandidate();
      machine.selectCandidate();
      machine.transportReady();
      expect(machine.transportReady, throwsStateError);
    });

    test('completed requires cleanup before scanning', () {
      final machine = connectedMachine();
      machine.beginEditing();
      machine.beginDelivery();
      machine.deliveryStored();
      expect(machine.rescan, throwsStateError);
    });
  });

  test('dispose closes streams', () async {
    final (machine, _) = makeMachine();
    await machine.dispose();
    expect(machine.isClosed, isTrue);
  });
}
