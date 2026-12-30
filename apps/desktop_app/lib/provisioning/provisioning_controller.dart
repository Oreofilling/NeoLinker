/// Provisioning controller combining the state machine, discovery registry and sources,
/// environment probe, and session client into a UI-observable [ChangeNotifier].
///
/// Pages use this controller to orchestrate adapters. It translates async results into
/// machine events and filters late events by phase; the machine rejects illegal
/// transitions.
library;

import 'dart:async';

import 'package:ap_discovery_adapter/ap_discovery_adapter.dart';
import 'package:ble_universal/ble_universal.dart';
import 'package:communication_domain/communication_domain.dart';
import 'package:ct_disc_adapter/ct_disc_adapter.dart';
import 'package:ct_prov_core/ct_prov_core.dart' show ProvTransport;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Widget;
// Both capability and domain packages define ConfigSection. Here it means a section
// draft; capability sections are accessed through capabilities.sections.
import 'package:provisioning_session/provisioning_session.dart'
    hide ConfigSection;
import 'package:softap_transport/softap_transport.dart';

import '../services/device_web_opener.dart';
import '../services/device_web_console.dart';
import '../services/environment_probe.dart';
import '../services/mac_wlan.dart';
import 'section_editing.dart';

/// Maps desktop environment and three-channel readiness into the session machine.
class ProvisioningController extends ChangeNotifier {
  ProvisioningController({
    DesktopEnvironmentProbe? environmentProbe,
    DiscoverySource? discoverySource,
    Future<void> Function(String deviceId)? establishPairing,
    Future<CtGattChannel> Function(
      String deviceId,
      void Function(String step) onStep,
    )?
    connectChannel,
    Stream<bool> Function(String deviceId)? linkEvents,
    MacApScanBlocker? Function()? macApBlocker,
    ApJoiner? apJoiner,
    ProvTransport Function(Uri endpoint)? apTransportFactory,
    DeviceWebOpener? webPageOpener,
    WebConsoleBuilder? webConsoleBuilder,
    Future<int> Function(CtSetNetworkRequest request)? ctDiscSetNetwork,
    this.scanTimeout = const Duration(seconds: 20),
    this.ttl = const Duration(seconds: 12),
    this.selfCheckHold = const Duration(seconds: 5),
    this.sweepInterval = const Duration(seconds: 3),
  }) : _probe = environmentProbe ??
             DesktopEnvironmentProbe(locationStatus: locationStatusForHost),
       // M5 default: the production app scans all three channels at once
       // (BLE first — the fast path users watch); tests inject their own
       // source and never touch this wiring.
       _source =
           discoverySource ??
           CompositeDiscoverySource([
             BleDiscoverySource(),
             // macOS assembly enumerates device APs over the mac_wlan
             // channel (CoreWLAN); null keeps the Windows wlanapi default.
             ApDiscoverySource(scanner: defaultMacApScanner()),
             CtDiscDiscoverySource(),
           ]),
       _pair =
           establishPairing ?? ((deviceId) => establishSystemBond(deviceId)),
       _connect =
           connectChannel ??
           ((deviceId, onStep) =>
               UniversalCtGattChannel.open(deviceId, onStep: onStep)),
       _linkEvents = linkEvents ?? universalLinkEvents,
       _macApBlocker = macApBlocker ?? defaultMacApBlocker(),
       // M5 softAP join chain: default joiner is a lazy no-op off Windows
       // (methods refuse early), so constructing here is always safe.
       _apJoiner = apJoiner ?? WinWlanJoiner(),
       // Tests drive the softAP session over a fake transport; production
       // always builds the real HTTP transport.
       _apTransportFactory = apTransportFactory,
       // Web mode launches the device console in the default browser;
       // tests inject a recorder instead of shelling out.
       _webOpener = webPageOpener ?? openDeviceWebPage,
       // Web mode's preferred surface is the embedded console. Default is
       // deliberately null (browser fallback): the production builder is
       // wired at app assembly (app.dart) so widget tests never touch a
       // real WebView2 — the suite also runs on the Windows host.
       _webConsole = webConsoleBuilder,
       _ctDiscSetNetwork = ctDiscSetNetwork {
    _machine = ProvisioningMachine(
      onStopSources: _stopSources,
      onReleaseLink: _releaseLink,
    );
    _phaseSub = _machine.phaseChanges.listen(_onPhaseChanged);
    _problemSub = _machine.problems.listen((problem) {
      lastProblem = problem;
      _notify();
    });
    _ctDiscSource?.addStateListener(_notify);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// Scan window; expiration without candidates enters scanEmpty.
  final Duration scanTimeout;

  /// Candidate expiry window, scoped to the scan task and never persisted.
  final Duration ttl;

  /// Automatic scan countdown after self-check; zero starts immediately in tests.
  final Duration selfCheckHold;

  /// Sweep tick period for candidate expiry (shortened in tests).
  final Duration sweepInterval;

  final DesktopEnvironmentProbe _probe;
  final DiscoverySource _source;
  final Future<void> Function(String deviceId) _pair;
  final Future<CtGattChannel> Function(
    String deviceId,
    void Function(String step) onStep,
  )
  _connect;
  final Stream<bool> Function(String deviceId) _linkEvents;
  // macOS AP scans report what keeps them from seeing networks (see
  // MacApScanGate); the sweep tick reads it.
  final MacApScanBlocker? Function() _macApBlocker;
  MacApScanBlocker? _lastApBlocker;

  /// A blocker change seen while a gate refresh was still running: that
  /// refresh may have read the previous state, so one more follows it.
  bool _apBlockerStale = false;
  final ApJoiner _apJoiner;
  final ProvTransport Function(Uri endpoint)? _apTransportFactory;
  final DeviceWebOpener _webOpener;

  /// Embedded console seam (web mode); null = browser behavior.
  final WebConsoleBuilder? _webConsole;

  /// Test injection for CT-Disc `ct-set-network` delivery.
  final Future<int> Function(CtSetNetworkRequest request)? _ctDiscSetNetwork;

  late final ProvisioningMachine _machine;
  late final StreamSubscription<SessionPhase> _phaseSub;
  late final StreamSubscription<SessionProblem> _problemSub;

  DiscoveryRegistry _registry = DiscoveryRegistry();
  // BLE platform device id per merge key (macSuffix). The registry keeps
  // the FIRST-seen candidateId across channels — when an AP sighting lands
  // before BLE, the merged row would otherwise carry the AP id into the
  // GATT chain. Cross-channel handles stay session-side (domain note).
  final Map<String, String> _bleDeviceIds = {};
  final Map<String, String> _apSsids = {};
  StreamSubscription<DiscoveryCandidate>? _candidateSub;
  Timer? _scanTimer;
  Timer? _sweepTimer;

  CtGattChannel? _channel;
  CtSessionClient? _session;

  /// Wi-Fi snapshot before joining a device hotspot. _apRestoreValid tracks whether
  /// this session actually changed the radio and needs restoration.
  WlanRestorePoint? _apRestore;
  bool _apRestoreValid = false;

  /// Web mode (M5): the softAP chain stops after the join and holds the
  /// link for the device web console opened in the browser. Set per
  /// [selectCandidate] call; kept across a connect retry so the failed
  /// mode is what gets retried.
  bool _webMode = false;

  /// Explicit transport channel requested for [selectedCandidate], preserved
  /// across retry and reconnect so multi-channel rows honor manual selection.
  DiscoveryChannel? _selectedChannel;

  /// Device console page opened in web mode (gateway root), for the hold
  /// panel display and the reopen action; null outside web mode.
  Uri? webPageUrl;

  /// Last launch result in web mode — false renders the "could not open"
  /// note with the reopen button instead of the URL row.
  bool webPageOpened = false;

  /// Whether the softAP join chain is wired (row actions + dialog gate).
  bool get apJoinAvailable => true;

  /// Current Wi-Fi SSID for the pre-join dialog copy; null when the
  /// machine is not connected (or the joiner cannot tell).
  Future<String?> currentWifiSsid() async {
    try {
      final point = await _apJoiner.capture();
      return (point == null || point.ssid.isEmpty) ? null : point.ssid;
    } catch (_) {
      return null;
    }
  }

  /// Link-loss subscription (attached once capabilities are read;
  /// cancelled on drop/release).
  StreamSubscription<bool>? _linkSub;

  /// Reconnect attempt in flight (drives the modal button's busy state).
  bool get reconnecting => _reconnecting;
  bool _reconnecting = false;

  /// Last reconnect attempt failed (inline note in the modal; cleared
  /// before the next attempt).
  bool linkReconnectFailed = false;

  /// Drop happened while delivering (modal copy variant: guide toward
  /// idempotent redelivery).
  bool linkLostDuringDelivery = false;

  /// Latest completed self-check report, shared across pages.
  EnvironmentCheckReport? environmentReport;

  /// Last completed self-check time. The timestamp confirms a repeat probe ran even
  /// when readiness values remain identical.
  DateTime? selfCheckAt;

  /// Whether a self-check is running, for the page loading state.
  bool get selfChecking => _selfChecking;
  bool _selfChecking = false;

  /// Countdown seconds; null means not started, held, or already entered scanning.
  int? selfCheckCountdown;

  /// The user held the self-check page, cancelling automatic scan entry.
  bool get selfCheckHeld => _selfCheckHeld;
  bool _selfCheckHeld = false;
  Timer? _selfCheckTimer;

  /// Per-channel walk (v6): after the report lands the page reveals the
  /// channels one-by-one — this is the row currently being checked,
  /// -1 = no walk in flight.
  int selfCheckWalkIndex = -1;
  Timer? _walkTimer;
  Completer<void>? _walkCompleter;
  static const Duration _walkStep = Duration(milliseconds: 600);
  bool _disposed = false;

  /// Latest connection, capability, delivery, or protocol problem.
  SessionProblem? lastProblem;

  /// Connection progress steps in arrival order, newest last.
  final List<String> connectSteps = <String>[];

  /// Wall-clock stamp per [connectSteps] entry (v7d timeline: per-step
  /// elapsed shown beside each row — the diagnostic feel the connect page
  /// now goes for). Cleared alongside connectSteps.
  final List<DateTime> connectStepTimes = <DateTime>[];

  DiscoveryCandidate? selectedCandidate;
  DeviceInfoResult? deviceInfo;
  CapabilitiesResult? capabilities;

  /// MAC-suffix highlight set by the QR guide (row-level focus marker; the
  /// scan page paints the matching row, the guide itself stays UI-only).
  String? get qrFocusSuffix => _qrFocusSuffix;
  String? _qrFocusSuffix;

  /// Completed provisioning runs (in-memory receipts for the history page;
  /// persisted storage lands with a later milestone).
  List<SessionReceipt> get sessionHistory => _sessionHistory;
  final List<SessionReceipt> _sessionHistory = [];

  SessionPhase get phase => _machine.phase;
  List<DiscoveryCandidate> get candidates => _registry.snapshot;

  /// Same merge key the registry uses (macSuffix, else candidateId), so the
  /// BLE id lookup and the registry row always agree on identity.
  static String _mergeKeyOf(DiscoveryCandidate candidate) =>
      (candidate.macSuffix ?? candidate.candidateId).toUpperCase();

  /// The wired ct-disc source — plain, or the child of the composite.
  /// Null with an injected source carrying none (picker hides itself).
  CtDiscDiscoverySource? get _ctDiscSource {
    DiscoverySource? source = _source;
    if (source is CtDiscDiscoverySource) return source;
    if (source is CompositeDiscoverySource) {
      for (final child in source.sources) {
        if (child is CtDiscDiscoverySource) return child;
      }
    }
    return null;
  }

  /// NICs the CT-Disc listener joined (interface + subnet, §13.1: the user
  /// can see which sending interfaces are in play with VPN/virtual NICs
  /// around). Empty before the scan starts or with an injected source.
  /// Virtual/VPN entries appear once the NIC picker opts them in — the
  /// list mirrors the real join set, so the toggle's effect stays visible.
  List<String> get ctDiscNicLabels => [
    for (final nic in _ctDiscSource?.joinedNics ?? const <NicEndpoint>[])
      nic.label,
  ];

  /// Latest CT-Disc bind/start or async listener socket error; null when the
  /// listener is healthy or no CT-Disc channel is wired.
  Object? get ctDiscStartError {
    final source = _source;
    if (source is CompositeDiscoverySource) {
      final startErr = source.startErrors[DiscoveryChannel.ctDisc];
      if (startErr != null) return startErr;
    }
    return _ctDiscSource?.lastSocketError;
  }

  /// Per-NIC multicast `IP_ADD_MEMBERSHIP` join failures currently reported by
  /// CT-Disc, keyed by interface name.
  Map<String, Object> get ctDiscJoinErrors =>
      _ctDiscSource?.joinErrors ?? const <String, Object>{};

  /// True when every candidate NIC failed multicast membership (e.g. macOS 15+
  /// Local Network Privacy blocked `IP_ADD_MEMBERSHIP`).
  bool get ctDiscJoinBlocked =>
      ctDiscNicLabels.isEmpty && ctDiscJoinErrors.isNotEmpty;

  /// True when CT-Disc failed to bind/start or any candidate NIC failed
  /// multicast membership.
  bool get ctDiscHasError =>
      ctDiscStartError != null || ctDiscJoinErrors.isNotEmpty;

  /// Whether the CT-Disc NIC pool includes VPN/virtual adapters; null
  /// when no ct-disc channel is wired.
  bool? get ctDiscIncludesVirtualNics => _ctDiscSource?.includeVirtualNics;

  /// NIC picker action: widen or narrow the ct-disc NIC pool. The
  /// channel rebinds on the new pool; rows only the old pool could see
  /// age out by TTL. No-op without a ct-disc source.
  Future<void> setCtDiscIncludeVirtualNics(bool includeVirtual) async {
    final source = _ctDiscSource;
    if (source == null) return;
    await source.setIncludeVirtualNics(includeVirtual);
    _notify();
  }

  /// Sends a CT-Disc `ct-set-network` multicast command across eligible NICs
  /// and triggers a `ct-probe` solicitation so updated `ct-announce` beacons
  /// refresh the candidate list quickly.
  Future<int> configureCtDiscNetwork(CtSetNetworkRequest request) async {
    final custom = _ctDiscSetNetwork;
    if (custom != null) {
      request.encodePayload();
      final sent = await custom(request);
      await _fireProbeCapableSources();
      return sent;
    }
    final source = _ctDiscSource;
    if (source != null) {
      return source.sendSetNetwork(request);
    }
    final nics = await enumerateNicEndpoints();
    final sent = await sendCtSetNetwork(request, nics);
    await _fireProbeCapableSources();
    return sent;
  }

  /// Resolves the observed SoftAP SSID for [candidate], including merged
  /// candidates whose initial [DiscoveryCandidate.candidateId] came from BLE
  /// or CT-Disc.
  String? apSsidFor(DiscoveryCandidate candidate) => _resolveApSsid(candidate);

  /// Machine phase -> flow page id (the shell switches its workspace on
  /// this; v6 interaction: scan/results share one page, capabilities and
  /// form are one config page; v7c: an empty result stays on the scan page
  /// with the inline hint and the QR entry).
  String get pageForPhase => switch (_machine.phase) {
    SessionPhase.selfChecking => 'selfcheck',
    SessionPhase.scanning ||
    SessionPhase.resultsAvailable ||
    SessionPhase.guideScanning ||
    SessionPhase.showingGuide ||
    SessionPhase.scanEmpty => 'scan',
    SessionPhase.connecting ||
    SessionPhase.webBrowsing ||
    SessionPhase.readingCapabilities ||
    SessionPhase.connectionError ||
    SessionPhase.capabilityError => 'connect',
    SessionPhase.choosingSections ||
    SessionPhase.editingConfig ||
    SessionPhase.delivering ||
    SessionPhase.operationError ||
    SessionPhase.linkLost => 'config',
    SessionPhase.completed => 'result',
    SessionPhase.cleaning => 'scan',
  };

  /// Rechecks the environment from any phase. During selfChecking, a passing result
  /// starts the cancellable scan countdown; failure stays on the page. Later visits
  /// refresh the report without transitioning.
  Future<void> runSelfCheck() async {
    if (_selfChecking) return;
    _selfChecking = true;
    _cancelSelfCheckHold();
    _notify();
    // The outer finally guarantees the in-flight flag resets even if the
    // probe layer ever throws — a stuck flag would silence the re-check
    // button forever (round-3 A2). It also spans the per-channel walk so a
    // walk cannot be re-entered while it plays.
    try {
      try {
        environmentReport = await _probe.probe();
      } finally {
        selfCheckAt = DateTime.now();
      }
      if (_disposed) return;
      final report = environmentReport!;
      if (_machine.phase != SessionPhase.selfChecking) {
        _notify();
        return;
      }
      if (!report.canProceed) {
        _selfCheckHeld = false;
        _machine.completeSelfCheck(
          canProceed: false,
          detail: report.channels
              .where((entry) => entry.capability != ChannelCapability.available)
              .map((entry) => '${entry.channel.name}: ${entry.reason}')
              .join(', '),
        );
        _notify();
        return;
      }
      if (selfCheckHold == Duration.zero) {
        _selfCheckHeld = false;
        _machine.completeSelfCheck(canProceed: true);
        _notify();
        return;
      }
      // v6 walk: reveal the channels one-by-one before arming the countdown;
      // await it so callers (and tests) observe a settled state afterwards.
      await _walkChannels(report.channels.length);
      // The walk can be cut short by a stay-click or a scan-now jump — only
      // arm the countdown while the page is still holding for it.
      if (_disposed) return;
      if (_selfCheckHeld || _machine.phase != SessionPhase.selfChecking) {
        _notify();
        return;
      }
      selfCheckCountdown = selfCheckHold.inSeconds;
      _selfCheckHeld = false;
      _notify();
      _selfCheckTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        final left = (selfCheckCountdown ?? 0) - 1;
        if (left <= 0) {
          startScanNow();
        } else {
          selfCheckCountdown = left;
          _notify();
        }
      });
    } finally {
      _selfChecking = false;
      _notify();
    }
  }

  /// Plays the one-by-one channel reveal (v6). Resolves when every row has
  /// been revealed — or early when the walk is cancelled (stay / scan-now /
  /// re-entry), so callers must re-check state after the await.
  Future<void> _walkChannels(int channelCount) async {
    if (channelCount <= 0) return;
    selfCheckWalkIndex = 0;
    _notify();
    final walked = Completer<void>();
    _walkCompleter = walked;
    _walkTimer = Timer.periodic(_walkStep, (_) {
      final next = selfCheckWalkIndex + 1;
      if (next >= channelCount) {
        _cancelChannelWalk();
      } else {
        selfCheckWalkIndex = next;
        _notify();
      }
    });
    await walked.future;
  }

  /// Holds the self-check page, cancelling countdown and channel walkthrough. All
  /// channels immediately show their final results.
  void stayOnSelfCheck() {
    if (selfCheckCountdown == null && selfCheckWalkIndex < 0) return;
    _cancelSelfCheckHold();
    _selfCheckHeld = true;
    _notify();
  }

  /// Enters scanning immediately or when the countdown expires.
  void startScanNow() {
    if (_machine.phase != SessionPhase.selfChecking) return;
    _cancelSelfCheckHold();
    _selfCheckHeld = false;
    _machine.completeSelfCheck(canProceed: true);
    _notify();
  }

  void _cancelSelfCheckHold() {
    _selfCheckTimer?.cancel();
    _selfCheckTimer = null;
    selfCheckCountdown = null;
    _cancelChannelWalk();
  }

  void _cancelChannelWalk() {
    _walkTimer?.cancel();
    _walkTimer = null;
    selfCheckWalkIndex = -1;
    final walked = _walkCompleter;
    _walkCompleter = null;
    if (walked != null && !walked.isCompleted) walked.complete();
  }

  /// Selects a candidate and runs pairing, channel setup, session setup, and capability
  /// reads. For softAP, [viaWeb] opens the device page after joining and holds the link
  /// without a CT-Prov session. Pass [channel] (or [viaWeb]: true) to explicitly target
  /// SoftAP on a multi-channel merged candidate that also advertises BLE.
  Future<void> selectCandidate(
    DiscoveryCandidate candidate, {
    bool viaWeb = false,
    DiscoveryChannel? channel,
  }) async {
    if (_machine.phase != SessionPhase.resultsAvailable) return;
    selectedCandidate = candidate;
    deviceInfo = null;
    capabilities = null;
    _webMode = viaWeb;
    _selectedChannel = channel;
    webPageUrl = null;
    webPageOpened = false;
    connectSteps.clear();
    connectStepTimes.clear();
    _notify();
    await _machine.selectCandidate();
    await _connectChain(candidate);
  }

  Future<void> _connectChain(DiscoveryCandidate candidate) async {
    void onStep(String step) {
      connectSteps.add(step);
      connectStepTimes.add(DateTime.now());
      _notify();
    }

    // Channel guard: explicit SoftAP selection or web mode routes through AP
    // even when BLE is also present on a merged candidate; default precedence
    // remains BLE > SoftAP. CT-Disc-only rows fail with a stable reason.
    final preferAp =
        _selectedChannel == DiscoveryChannel.accessPoint || _webMode;
    final viaAp = preferAp
        ? candidate.channels.contains(DiscoveryChannel.accessPoint)
        : !candidate.channels.contains(DiscoveryChannel.ble) &&
            candidate.channels.contains(DiscoveryChannel.accessPoint);
    final viaBle = !viaAp &&
        (_selectedChannel == null ||
            _selectedChannel == DiscoveryChannel.ble) &&
        candidate.channels.contains(DiscoveryChannel.ble);
    if (!viaBle && !viaAp) {
      if (_machine.phase == SessionPhase.connecting) {
        await _machine.failConnection('channel_unsupported', null);
        _notify();
      }
      return;
    }
    if (viaAp) {
      await _connectChainOverSoftAp(candidate, onStep);
      return;
    }
    // Merged rows keep the first-seen candidateId (possibly an AP id); the
    // GATT chain needs the platform device id from the BLE sighting.
    final deviceId =
        _bleDeviceIds[_mergeKeyOf(candidate)] ?? candidate.candidateId;

    // Stage one: system pairing and GATT setup; failures are connection errors.
    CtGattChannel channel;
    try {
      onStep('pairing');
      await _pair(deviceId);
      if (_machine.phase != SessionPhase.connecting) return;
      onStep('opening gatt');
      channel = await _connect(deviceId, onStep);
      if (_machine.phase != SessionPhase.connecting) {
        if (channel is UniversalCtGattChannel) {
          await channel.close();
        }
        return;
      }
      _channel = channel;
    } catch (error) {
      if (_machine.phase == SessionPhase.connecting) {
        await _machine.failConnection('connect_failed', '$error');
      }
      return;
    }
    _machine.transportReady();

    // Stage two: session, device.info, capabilities; failures are capability errors.
    final session = CtSessionClient(channel);
    _session = session;
    try {
      await session.open();
      if (_machine.phase != SessionPhase.readingCapabilities) return;
      onStep('reading device info');
      deviceInfo = await session.fetchDeviceInfo();
      if (_machine.phase != SessionPhase.readingCapabilities) return;
      onStep('reading capabilities');
      capabilities = await session.fetchCapabilities();
      if (_machine.phase != SessionPhase.readingCapabilities) return;
      _machine.capabilitiesRead();
      // Link-loss detection starts here: failures during connect or the
      // capabilities read already have their own error pages; only a drop
      // inside the config session takes the linkLost modal path.
      _subscribeLink(deviceId);
    } on ProvSessionException catch (error) {
      if (_machine.phase == SessionPhase.readingCapabilities) {
        await _machine.failCapabilities(error.reason, error.message);
      }
    } catch (error) {
      if (_machine.phase == SessionPhase.readingCapabilities) {
        await _machine.failCapabilities('capabilities_failed', '$error');
      }
    } finally {
      _notify();
    }
  }

  /// SoftAP flow: snapshot Wi-Fi, join the device hotspot using wlanapi, create HTTP
  /// transport, then use the BLE session/capability sequence. [_releaseLink] handles
  /// cleanup and Wi-Fi restoration through the machine hooks.
  Future<void> _connectChainOverSoftAp(
    DiscoveryCandidate candidate,
    void Function(String step) onStep,
  ) async {
    final ssid = _resolveApSsid(candidate);
    if (ssid == null) {
      if (_machine.phase == SessionPhase.connecting) {
        await _machine.failConnection('channel_unsupported', null);
      }
      _notify();
      return;
    }
    ProvTransport? transport;
    try {
      // Per-model softAP address: the HTTP binding sits on the device's
      // own AP address (NE101 192.168.1.1 / NE301 192.168.10.10 / NE503
      // 10.0.0.1 / EK410 192.168.4.1). Resolved from the row's model hint;
      // rows without one (CT-AP-* SSIDs) fall back to the NE101 reference
      // address. Models with a shipped WPA2 passphrase (EK410) get it
      // resolved the same way; others join open.
      final endpoint = softapEndpointForHost(
        softapHostForModel(candidate.modelHint),
      );
      onStep('joining wlan');
      // Fresh snapshot each chain run (retry after a restored failure sees
      // the same network, but truth beats caching). Reconnect after a drop
      // reuses the point captured here — mid-drop capture would snapshot
      // the broken state instead.
      _apRestore = await _apJoiner.capture();
      if (_machine.phase != SessionPhase.connecting) return;
      _apRestoreValid = true;
      await _apJoiner.join(
        ssid,
        gatewayHost: endpoint.host,
        gatewayPort: endpoint.port,
        password: softapPasswordForModel(candidate.modelHint),
        onStep: onStep,
      );
      if (_machine.phase != SessionPhase.connecting) return;
      // Web mode: the chain stops here — no CT-Prov session, no
      // capability read. The console owns the interaction; the app's job
      // narrows to holding the link (restore point stays armed) until the
      // user finishes. Works on vendor firmware too: only the web console
      // is required, not section 16.
      if (_webMode) {
        _machine.webLinkReady();
        webPageUrl = endpoint.replace(path: '/');
        onStep('opening web console');
        // Embedded console opens as the shared full-screen dialog (the
        // hold card keeps reopen / browser / disconnect); without the
        // embed seam the browser owns the page instead (legacy path).
        if (_webConsole == null) {
          await _openWebPage();
        }
        _notify();
        return;
      }
      onStep('device link');
      transport =
          _apTransportFactory?.call(endpoint) ??
          SoftapCtTransport(endpoint: endpoint);
      final session = CtSessionClient.overTransport(transport);
      _session = session;
      _machine.transportReady();

      // Same second stage as BLE: session, device.info, capabilities.
      try {
        await session.open();
        if (_machine.phase != SessionPhase.readingCapabilities) return;
        onStep('reading device info');
        deviceInfo = await session.fetchDeviceInfo();
        if (_machine.phase != SessionPhase.readingCapabilities) return;
        onStep('reading capabilities');
        capabilities = await session.fetchCapabilities();
        if (_machine.phase != SessionPhase.readingCapabilities) return;
        _machine.capabilitiesRead();
        // softAP has no push link-state stream: drops surface as
        // ap_unreachable from the ops themselves (see _isApLinkDrop).
      } on ProvSessionException catch (error) {
        if (_machine.phase == SessionPhase.readingCapabilities) {
          await _machine.failCapabilities(error.reason, error.message);
        }
      } catch (error) {
        if (_machine.phase == SessionPhase.readingCapabilities) {
          await _machine.failCapabilities(_apFailureReason(error), '$error');
        }
      } finally {
        _notify();
      }
    } on ApJoinException catch (error) {
      await transport?.close();
      if (_machine.phase == SessionPhase.connecting) {
        await _machine.failConnection(error.codeName, error.message);
      }
      _notify();
    } catch (error) {
      await transport?.close();
      if (_machine.phase == SessionPhase.connecting) {
        await _machine.failConnection('connect_failed', '$error');
      }
      _notify();
    }
  }

  /// softAP capability failures keep the transport's stable codes (e.g.
  /// ap_unreachable -> "join the device AP first"); everything else is a
  /// plain capabilities failure.
  String _apFailureReason(Object error) =>
      error is SoftapTransportException ? error.code : 'capabilities_failed';

  /// Returns to retained candidates after a connection or capability failure.
  void switchCandidate() {
    if (_machine.phase != SessionPhase.connectionError &&
        _machine.phase != SessionPhase.capabilityError) {
      return;
    }
    _machine.switchCandidate();
    _notify();
  }

  /// Retries the same candidate immediately using the original web/provisioning mode.
  /// NE101 remains in configuration mode after disconnect, so the initial connection
  /// sequence can be reused.
  Future<void> retryConnect() async {
    final candidate = selectedCandidate;
    if (candidate == null) return;
    if (_machine.phase != SessionPhase.connectionError &&
        _machine.phase != SessionPhase.capabilityError) {
      return;
    }
    _machine.switchCandidate();
    await selectCandidate(
      candidate,
      viaWeb: _webMode,
      channel: _selectedChannel,
    );
  }

  // ---- web mode (held softAP link + device console) ----

  /// Whether the embedded console surface is wired (web mode's preferred
  /// presentation). False keeps the browser hold panel.
  bool get webConsoleEmbedded => _webConsole != null;

  /// Embedded console surface for the console dialog, or null when the
  /// embed is unavailable — the page then falls back to the browser card.
  Widget? buildWebConsoleView(Uri url) => _webConsole?.call(url);

  /// Open the console in the default browser: the legacy web-mode surface,
  /// and the escape hatch when the embedded console will not do (printing,
  // a bigger window, WebView2 runtime missing).
  Future<void> reopenWebPage() async {
    if (_machine.phase != SessionPhase.webBrowsing) return;
    await _openWebPage();
    _notify();
  }

  Future<void> _openWebPage() async {
    final url = webPageUrl;
    if (url == null) return;
    try {
      webPageOpened = await _webOpener(url);
    } catch (error) {
      // Launch failures keep the hold panel alive (reopen button);
      // there is no further fallback inside the app.
      debugPrint('open device web page failed: $error');
      webPageOpened = false;
    }
  }

  /// Exit web mode: release the held link (restores the pre-join Wi-Fi
  /// through the machine's cleanup hook) and return to the scan loop.
  Future<void> finishWebBrowsing() async {
    if (_machine.phase != SessionPhase.webBrowsing) return;
    await _machine.cleanup();
  }

  // ---- link-loss detection (config session) ----

  /// Subscribe to link state (called once the link is up; cancels any
  /// previous subscription first — reused after reconnect).
  void _subscribeLink(String deviceId) {
    _linkSub?.cancel();
    _linkSub = _linkEvents(deviceId).listen(
      (connected) {
        if (!connected) _onLinkDropped();
      },
      onError: (Object _) {
        // Link-state reporting is best-effort: a failing stream never
        // blocks the session.
      },
    );
  }

  /// Link dropped: only reacts inside the config-session phases (a
  /// self-inflicted disconnect — session close / cleanup — has already
  /// left that group, so the event filters itself out). Drafts being
  /// edited are all kept.
  void _onLinkDropped() {
    switch (_machine.phase) {
      case SessionPhase.choosingSections:
      case SessionPhase.editingConfig:
      case SessionPhase.delivering:
      case SessionPhase.operationError:
        break;
      default:
        return;
    }
    linkLostDuringDelivery = _machine.phase == SessionPhase.delivering;
    _linkSub?.cancel();
    _linkSub = null;
    unawaited(_releaseLink(preserveApRestore: true));
    _machine.markLinkLost();
    _reconnecting = false;
    linkReconnectFailed = false;
    _notify();
  }

  /// The modal's "reconnect": same chain as the initial selection
  /// (pair -> channel -> session -> device.info/capabilities). Success
  /// restores editing in place (drafts untouched); failure stays on the
  /// modal with a retry note. The device must be awake — the NE101 config
  /// window auto-sleeps after ~1 minute, so a burnt-out window is the most
  /// common drop cause and the copy must guide the wake-up.
  Future<void> reconnectLink() async {
    if (_machine.phase != SessionPhase.linkLost || _reconnecting) return;
    final candidate = selectedCandidate;
    if (candidate == null) return;
    _reconnecting = true;
    linkReconnectFailed = false;
    _notify();
    try {
      // Rebuild by channel: honor the active channel selection for merged
      // candidates so SoftAP sessions do not jump back to BLE on reconnect.
      final reconnectViaBle = _selectedChannel == DiscoveryChannel.ble ||
          (_selectedChannel == null &&
              !_webMode &&
              candidate.channels.contains(DiscoveryChannel.ble));
      if (reconnectViaBle) {
        final deviceId =
            _bleDeviceIds[_mergeKeyOf(candidate)] ?? candidate.candidateId;
        await _pair(deviceId);
        if (_machine.phase != SessionPhase.linkLost) return;
        final channel = await _connect(deviceId, (_) {});
        if (_machine.phase != SessionPhase.linkLost) {
          if (channel is UniversalCtGattChannel) {
            await channel.close();
          }
          return;
        }
        _channel = channel;
        final session = CtSessionClient(channel);
        _session = session;
        await session.open();
        if (_machine.phase != SessionPhase.linkLost) {
          await _releaseLink();
          return;
        }
        deviceInfo = await session.fetchDeviceInfo();
        if (_machine.phase != SessionPhase.linkLost) {
          await _releaseLink();
          return;
        }
        capabilities = await session.fetchCapabilities();
        if (_machine.phase != SessionPhase.linkLost) {
          await _releaseLink();
          return;
        }
        _subscribeLink(deviceId);
      } else {
        final ssid = _resolveApSsid(candidate);
        if (ssid == null) {
          throw const ApJoinException(kJoinNoInterface, 'not an AP candidate');
        }
        // Same per-model address resolution as the first connect (see
        // _connectChainOverSoftAp), including the model's softAP
        // passphrase when it ships one.
        final endpoint = softapEndpointForHost(
          softapHostForModel(candidate.modelHint),
        );
        await _apJoiner.join(
          ssid,
          gatewayHost: endpoint.host,
          gatewayPort: endpoint.port,
          password: softapPasswordForModel(candidate.modelHint),
        );
        // The drop's release already consumed the restore flag while the
        // captured point stays the true target — re-arm so the eventual
        // session end (or a mid-join abort) restores the pre-session Wi-Fi.
        _apRestoreValid = true;
        if (_machine.phase != SessionPhase.linkLost) {
          await _releaseLink();
          return;
        }
        final transport =
            _apTransportFactory?.call(endpoint) ??
            SoftapCtTransport(endpoint: endpoint);
        final session = CtSessionClient.overTransport(transport);
        _session = session;
        await session.open();
        if (_machine.phase != SessionPhase.linkLost) {
          await _releaseLink();
          return;
        }
        deviceInfo = await session.fetchDeviceInfo();
        if (_machine.phase != SessionPhase.linkLost) {
          await _releaseLink();
          return;
        }
        capabilities = await session.fetchCapabilities();
        if (_machine.phase != SessionPhase.linkLost) {
          await _releaseLink();
          return;
        }
      }
      _machine.linkRestored(editing: editingSections.isNotEmpty);
    } catch (error) {
      // A half-open failed link must still be cleaned up; the modal
      // stays and another attempt is allowed, keeping the pre-session Wi-Fi
      // restore point intact for the next reconnect or session end.
      await _releaseLink(preserveApRestore: true);
      linkReconnectFailed = true;
      _machine.reportProblem('link_reconnect_failed', '$error');
    } finally {
      _reconnecting = false;
      _notify();
    }
  }

  /// QR guide: highlight the row whose MAC suffix was entered/parsed.
  void focusQrCandidate(String suffix) {
    final normalized = suffix.toUpperCase();
    if (_qrFocusSuffix == normalized) return;
    _qrFocusSuffix = normalized;
    _notify();
  }

  /// Rescan from the empty/results page: releases link and sources, back
  /// to the scan loop. linkLost's "back to device list" exits here too —
  /// the editing round and drafts are dropped with it.
  Future<void> rescan() async {
    await _machine.cleanup();
    _clearEditingState();
    _notify();
  }

  // ---- M3: form drafts, delivery, network scan ----

  /// Section names in this editing round (capability order, configurable only).
  List<String> editingSections = const [];

  /// Section name -> form draft (immutable section objects; field-level
  /// updates flow through section_editing helpers).
  Map<String, ConfigSection> drafts = const {};

  /// Section name -> current validation problems (per-field marks; empty
  /// means the section passes).
  Map<String, List<FieldProblem>> sectionProblems = const {};

  /// Last config.set result (rendered on the completed page).
  SetConfigResult? deliveryResult;

  /// Whether config.get prefill finished (unsupported/failed both count as
  /// done; the form stays usable either way).
  bool prefillDone = false;

  /// Network scan state: target section / fetched items / cursor (the §9
  /// cursor is only valid within the current connection).
  String? scanSection;
  List<ScanNetwork> scanItems = const [];
  bool scanMore = false;
  String _scanCursor = '';

  /// Cached config.get read-back for this editing round: modules opened
  /// later (one-module-at-a-time flow) prefill from the same snapshot
  /// without a second request.
  Map<String, Map<String, Object?>>? _storedConfig;

  /// Fields modified by the operator in the current editing round, keyed by
  /// section name, so an asynchronous config.get prefill never overwrites
  /// user input.
  final Map<String, Set<String>> _dirtyFields = <String, Set<String>>{};

  /// communication.scan in flight (scan button state).
  bool get networkScanning => _networkScanning;
  bool _networkScanning = false;

  /// Network section names declared by capabilities (comm.type options).
  Set<String> get declaredNetworks => {
    for (final section in capabilities?.sections ?? const [])
      if (section.kind == ConfigSectionKind.network) section.name,
  };

  /// Editing sections as name -> declared fields (single source for both
  /// payload assembly and validation).
  Map<String, List<String>> get _editingSectionFields => {
    for (final name in editingSections)
      name: capabilities!.sections
          .firstWhere((section) => section.name == name)
          .fields,
  };

  /// Selection done, enter the form (M3 entry): seed empty drafts ->
  /// prefill from read-back -> editing phase.
  Future<void> beginEditing(Set<String> sectionNames) async {
    if (_machine.phase != SessionPhase.choosingSections) return;
    final caps = capabilities;
    if (caps == null) return;
    final ordered = [
      for (final section in caps.sections)
        if (section.configurable && sectionNames.contains(section.name))
          section.name,
    ];
    if (ordered.isEmpty) return;
    editingSections = ordered;
    drafts = {
      for (final name in ordered)
        name: defaultSectionFor(name, declaredNetworks: declaredNetworks),
    };
    _dirtyFields.clear();
    sectionProblems = const {};
    deliveryResult = null;
    prefillDone = false;
    scanSection = null;
    scanItems = const [];
    scanMore = false;
    _scanCursor = '';
    _machine.beginEditing();
    _notify();
    // config.get prefill degrades gracefully (unsupported/failed never
    // blocks the form).
    unawaited(_prefillDrafts());
  }

  /// Opens one section's module (one-module-at-a-time flow): the first open
  /// starts the editing round with just that section; later opens join the
  /// round in capability order, prefilled from the cached read-back. Drafts
  /// of already-open modules are never touched, so back-and-forth moves
  /// never lose entries. Reopening an open module is a pure view switch.
  Future<void> openSection(String name) async {
    final caps = capabilities;
    if (caps == null) return;
    final declared = caps.sections.any(
      (section) => section.name == name && section.configurable,
    );
    if (!declared) return;
    if (_machine.phase == SessionPhase.choosingSections) {
      await beginEditing({name});
      return;
    }
    if (_machine.phase != SessionPhase.editingConfig) return;
    if (editingSections.contains(name)) return;
    editingSections = [
      for (final section in caps.sections)
        if (section.configurable &&
            (editingSections.contains(section.name) || section.name == name))
          section.name,
    ];
    var draft = defaultSectionFor(name, declaredNetworks: declaredNetworks);
    final stored = _storedConfig?[name];
    if (stored != null) {
      draft = prefillSection(
        draft,
        stored,
        declaredFields: _editingSectionFields[name] ?? const [],
      );
    }
    drafts = {...drafts, name: draft};
    _validateSection(name);
    _notify();
  }

  /// Removes an opened section from this editing round so it is neither
  /// validated nor included in the delivered config.set payload. Reopening
  /// the section later re-seeds from the cached config.get snapshot.
  void removeSection(String name) {
    if (_machine.phase != SessionPhase.editingConfig) return;
    if (!editingSections.contains(name)) return;
    editingSections = [
      for (final section in editingSections)
        if (section != name) section,
    ];
    drafts = {
      for (final entry in drafts.entries)
        if (entry.key != name) entry.key: entry.value,
    };
    _dirtyFields.remove(name);
    sectionProblems = {
      for (final entry in sectionProblems.entries)
        if (entry.key != name) entry.key: entry.value,
    };
    if (scanSection == name) {
      scanSection = null;
      scanItems = const [];
      scanMore = false;
      _scanCursor = '';
    }
    _notify();
  }

  /// Fills drafts from config.get read-back (declared fields only; masked
  /// secrets and operator-edited fields are skipped).
  Future<void> _prefillDrafts() async {
    final session = _session;
    if (session == null) {
      prefillDone = true;
      return;
    }
    Map<String, Map<String, Object?>>? stored;
    try {
      stored = await session.getConfig();
    } catch (error) {
      if (_isApLinkDrop(error)) {
        prefillDone = true;
        _onLinkDropped();
        return;
      }
      _machine.reportProblem('config_get_failed', '$error');
    }
    prefillDone = true;
    _storedConfig = stored;
    if (stored == null) {
      _notify();
      return;
    }
    if (_machine.phase != SessionPhase.editingConfig) return;
    drafts = {
      for (final entry in drafts.entries)
        entry.key: prefillSection(
          entry.value,
          stored[entry.key] ?? const {},
          declaredFields: _editingSectionFields[entry.key] ?? const [],
          skipFields: _dirtyFields[entry.key] ?? const {},
        ),
    };
    _validateDrafts();
    _notify();
  }

  /// Field update from the form: store the draft and re-validate that
  /// section immediately.
  void updateDraft(ConfigSection section) {
    if (_machine.phase != SessionPhase.editingConfig) return;
    if (!editingSections.contains(section.name)) return;
    final previous = drafts[section.name];
    if (previous != null) {
      final declared = _editingSectionFields[section.name] ?? const <String>[];
      final dirty = _dirtyFields.putIfAbsent(section.name, () => <String>{});
      for (final field in declared) {
        if (fieldValue(previous, field) != fieldValue(section, field)) {
          dirty.add(field);
        }
      }
    }
    drafts = {...drafts, section.name: section};
    _validateSection(section.name);
    _notify();
  }

  void _validateSection(String name) {
    final problems = validateSection(
      drafts[name]!,
      declaredFields: _editingSectionFields[name] ?? const [],
      declaredNetworks: declaredNetworks,
    );
    sectionProblems = {...sectionProblems, name: problems};
  }

  void _validateDrafts() {
    for (final name in editingSections) {
      _validateSection(name);
    }
  }

  /// Assembles the payload (shared by form preview and submit; problems are
  /// grouped into sectionProblems).
  ConfigPayload assembleDraftPayload() =>
      assembleConfigPayload(drafts, sectionFields: _editingSectionFields);

  /// Submit: local validation failure stays on the form with per-field
  /// marks; success means config.set persisted (idempotent overwrite, §10),
  /// failure keeps the drafts and moves to operationError.
  Future<void> submit() async {
    if (_machine.phase != SessionPhase.editingConfig) return;
    final session = _session;
    if (session == null) return;
    if (editingSections.isEmpty) return;

    // Field-level validation runs per section (validateSection reports bare
    // field names); section-level gating comes from assembly.
    _validateDrafts();
    if (sectionProblems.values.any((list) => list.isNotEmpty)) {
      _notify();
      return;
    }
    final payload = assembleDraftPayload();
    if (payload.problems.isNotEmpty) {
      final grouped = <String, List<FieldProblem>>{};
      for (final problem in payload.problems) {
        (grouped[problem.field] ??= []).add(problem);
      }
      sectionProblems = grouped;
      _notify();
      return;
    }

    _machine.beginDelivery();
    _notify();
    try {
      deliveryResult = await session.setConfig(payload.payload);
      // The drop may land while config.set is in flight: linkLost owns
      // the UI by then, so the late result is discarded per the current
      // phase (idempotent redelivery overwrites everything; the receipt
      // is recorded after the redo succeeds).
      if (_machine.phase != SessionPhase.delivering) {
        deliveryResult = null;
        return;
      }
      _machine.deliveryStored();
      // Receipt for the history page: captured at the moment the device
      // confirmed persistence (before the session is closed).
      _sessionHistory.add(
        SessionReceipt(
          deviceName: deviceInfo?.deviceName ?? '',
          serialNumber: deviceInfo?.serialNumber ?? '',
          model: deviceInfo?.model ?? '',
          sections: List<String>.unmodifiable(deliveryResult!.stored),
          appliedAt: DateTime.now(),
        ),
      );
    } on ProvSessionException catch (error) {
      deliveryResult = null;
      if (_machine.phase == SessionPhase.delivering) {
        _machine.failOperation(error.reason, error.message);
      }
    } catch (error) {
      deliveryResult = null;
      if (_isApLinkDrop(error)) {
        _onLinkDropped();
        return;
      }
      if (_machine.phase == SessionPhase.delivering) {
        _machine.failOperation('config_set_failed', '$error');
      }
    }
    _notify();
  }

  /// Back to the form after a rejected delivery (drafts preserved).
  void editAgain() {
    if (_machine.phase != SessionPhase.operationError) return;
    _machine.editAgain();
    _notify();
  }

  /// Finishes the session: §11 close -> release the link -> back to the
  /// scan loop.
  Future<void> finishSession() async {
    if (_machine.phase != SessionPhase.completed) return;
    final session = _session;
    if (session != null) {
      try {
        await session.closeSession();
      } catch (_) {
        // A rejected close does not block: the link is released by the
        // cleanup path regardless.
      }
    }
    await _machine.cleanup();
    _clearEditingState();
    _notify();
  }

  void _clearEditingState() {
    editingSections = const [];
    drafts = const {};
    _dirtyFields.clear();
    sectionProblems = const {};
    deliveryResult = null;
    prefillDone = false;
    scanSection = null;
    scanItems = const [];
    scanMore = false;
    _scanCursor = '';
    _storedConfig = null;
  }

  /// Scans networks (§9): only capability-scannable sections; results feed
  /// the form's SSID picker.
  Future<void> scanNetworks(String section) async {
    if (_machine.phase != SessionPhase.editingConfig || _networkScanning) {
      return;
    }
    final session = _session;
    if (session == null) return;
    _networkScanning = true;
    scanSection = section;
    scanItems = const [];
    scanMore = false;
    _scanCursor = '';
    _notify();
    try {
      final result = await session.scanNetworks(section: section);
      if (_machine.phase != SessionPhase.editingConfig) return;
      scanItems = result.items;
      scanMore = result.more;
      _scanCursor = result.cursor;
    } on ProvSessionException catch (error) {
      _machine.reportProblem(error.reason, error.message);
      scanItems = const [];
      scanMore = false;
    } catch (error) {
      if (_isApLinkDrop(error)) {
        _onLinkDropped();
        return;
      }
      _machine.reportProblem('scan_failed', '$error');
      scanItems = const [];
      scanMore = false;
    } finally {
      _networkScanning = false;
      _notify();
    }
  }

  /// Cursor-based next page (§9: cursor only valid in this connection).
  Future<void> loadMoreNetworks() async {
    if (!scanMore ||
        _scanCursor.isEmpty ||
        _networkScanning ||
        _machine.phase != SessionPhase.editingConfig) {
      return;
    }
    final session = _session;
    if (session == null) return;
    _networkScanning = true;
    _notify();
    try {
      final result = await session.scanNetworks(
        section: scanSection!,
        cursor: _scanCursor,
      );
      if (_machine.phase != SessionPhase.editingConfig) return;
      scanItems = [...scanItems, ...result.items];
      scanMore = result.more;
      _scanCursor = result.cursor;
    } on ProvSessionException catch (error) {
      _machine.reportProblem(error.reason, error.message);
      scanMore = false;
    } catch (error) {
      if (_isApLinkDrop(error)) {
        _onLinkDropped();
        return;
      }
      _machine.reportProblem('scan_failed', '$error');
      scanMore = false;
    } finally {
      _networkScanning = false;
      _notify();
    }
  }

  /// Picks a scan result: writes the SSID into the draft (hidden networks
  /// are typed manually through the same field).
  void pickNetwork(ScanNetwork network) {
    final section = scanSection;
    if (section == null) return;
    final draft = drafts[section];
    if (draft == null) return;
    var next = applyFieldValue(draft, 'ssid', network.networkId);
    // halow entries may carry extension fields such as country (§9); only
    // apply them when the capability declares the field.
    final country = network.extras['country'];
    if (section == 'halow' && country is String) {
      final declared = _editingSectionFields['halow'] ?? const <String>[];
      if (declared.contains('country')) {
        next = applyFieldValue(next, 'country', country);
      }
    }
    updateDraft(next);
  }

  void _onPhaseChanged(SessionPhase phase) {
    if (phase == SessionPhase.scanning) _startScan();
    _syncSweepTimer(phase);
    _notify();
  }

  /// Runs candidate expiry and age-label repainting during scanning and results.
  /// Advertising devices can reappear. If all result candidates expire, cleanup reopens
  /// scanning instead of leaving an empty snapshot.
  void _syncSweepTimer(SessionPhase phase) {
    final active =
        phase == SessionPhase.scanning ||
        phase == SessionPhase.resultsAvailable;
    if (!active) {
      _sweepTimer?.cancel();
      _sweepTimer = null;
      return;
    }
    if (_sweepTimer != null) return;
    _sweepTimer = Timer.periodic(sweepInterval, (_) {
      _syncApBlocker();
      if (_machine.phase == SessionPhase.scanning) {
        // Remove candidates unseen beyond their TTL; advertising devices can reappear.
        // CT-Disc legs carry their own liveness map and hold 30 s
        // (kCtDiscChannelTimeout, v1.2.0 §5); the default ttl still
        // governs rows without per-channel timestamps.
        if (_registry
            .sweepExpired(
              DateTime.now(),
              ttl: ttl,
              ttlByChannel: const {
                DiscoveryChannel.ctDisc: kCtDiscChannelTimeout,
              },
            )
            .isNotEmpty) {
          _notify();
        }
      } else if (_machine.phase == SessionPhase.resultsAvailable) {
        // Apply channel TTLs to results too; reopen scanning when every row expires.
        _registry.sweepExpired(
          DateTime.now(),
          ttl: ttl,
          ttlByChannel: const {DiscoveryChannel.ctDisc: kCtDiscChannelTimeout},
        );
        if (_registry.snapshot.isEmpty) {
          unawaited(rescan());
          return;
        }
        _notify();
      }
    });
  }

  /// The macOS AP poll reports what keeps it from seeing networks (the
  /// location prompt, a denial). A change re-reads the environment: the
  /// location gate is part of the AP channel's readiness, and outside the
  /// self-check phase the re-check only refreshes the report. Level-
  /// triggered on purpose: a change that lands while a refresh is in
  /// flight is read by a follow-up refresh.
  void _syncApBlocker() {
    final blocker = _macApBlocker();
    if (blocker == _lastApBlocker) return;
    _lastApBlocker = blocker;
    if (_selfChecking) {
      _apBlockerStale = true;
      return;
    }
    unawaited(_refreshAfterApBlocker());
  }

  /// One report refresh, followed by another when the blocker changed
  /// while this one was running.
  Future<void> _refreshAfterApBlocker() async {
    try {
      await runSelfCheck();
    } finally {
      _continueApBlockerRefresh();
    }
  }

  /// Schedules the follow-up refresh when the blocker changed while the
  /// previous one was running.
  void _continueApBlockerRefresh() {
    if (_disposed || !_apBlockerStale) return;
    _apBlockerStale = false;
    unawaited(_refreshAfterApBlocker());
  }

  /// Starts scanning with a fresh registry for a new task. Discovery continues after
  /// candidates arrive so arrivals and departures update live. Stop only for selection,
  /// scan timeout, or session cleanup.
  void _startScan() {
    _stopScanTasks();
    _registry = DiscoveryRegistry();
    _bleDeviceIds.clear();
    _apSsids.clear();
    _qrFocusSuffix = null;
    _candidateSub = _source.candidates.listen((candidate) {
      _registry.absorb(candidate);
      final key = _mergeKeyOf(candidate);
      if (candidate.channels.contains(DiscoveryChannel.ble)) {
        _bleDeviceIds[key] = candidate.candidateId;
      }
      final apSsid =
          candidate.apSsid ?? apSsidFromCandidateId(candidate.candidateId);
      if (apSsid != null) {
        _apSsids[key] = apSsid;
      }
      if (_machine.phase == SessionPhase.scanning) {
        _machine.reportCandidate();
      }
      _notify();
    });
    unawaited(_startSourceGuarded());
    _scanTimer = Timer(scanTimeout, () {
      if (_machine.phase == SessionPhase.scanning) {
        _machine.reportScanTimeout();
        // Empty results must release the underlying discovery resources too.
        unawaited(_stopSources());
        _notify();
      }
    });
    _notify();
  }

  /// Handle source startup failures by recording a problem and entering the empty
  /// result state instead of waiting for the scan timeout. Only reached when no
  /// source could start: while other channels remain, the composite
  /// keeps the scan running without the one that failed.
  Future<void> _startSourceGuarded() async {
    try {
      await _source.start();
      if (_disposed) {
        await _stopSources();
        return;
      }
      // A source that refused to start while its siblings run (radio
      // off, adapter missing) only degrades the scan: the healthy
      // channels keep feeding the registry, and the composite retries
      // the failed one at every start. Nothing in the UI reports the
      // gap, so leave a trace for debug runs.
      final source = _source;
      if (source is CompositeDiscoverySource) {
        for (final MapEntry(:key, :value) in source.startErrors.entries) {
          debugPrint('scan source ${key.name} failed to start: $value');
        }
      }
      // Surface joined NICs, startErrors, and CT-Disc joinErrors immediately
      // once async source startup completes.
      _notify();
      // Each scan window re-solicits probe-capable channels: CT-Disc
      // devices answer ct-probe with an immediate announce (v1.2.0 §3.3)
      // instead of waiting out their 5 s beacon. The very first scan
      // fires twice (source start + here) — one extra 18-byte datagram,
      // merged away by the registry.
      await _fireProbeCapableSources();
    } catch (error) {
      if (!_disposed && _machine.phase == SessionPhase.scanning) {
        _stopScanTasks();
        // Record synchronously before reportScanTimeout() notifies listeners so
        // listeners reacting to scanEmpty immediately see source_start_failed.
        lastProblem = SessionProblem(
          _machine.phase,
          'source_start_failed',
          '$error',
        );
        _machine.reportProblem('source_start_failed', '$error');
        _machine.reportScanTimeout();
        _notify();
      }
    }
  }

  /// Fans the solicitation out to probe-capable children of whatever
  /// source tree is wired (plain source or composite).
  Future<void> _fireProbeCapableSources() async {
    DiscoverySource root = _source;
    final sources = root is CompositeDiscoverySource ? root.sources : [root];
    for (final source in sources) {
      if (source is ProbeCapableDiscoverySource) {
        await source.sendProbe();
      }
    }
  }

  /// Stops discovery sources and scan timers while retaining candidates.
  Future<void> _stopSources() async {
    _stopScanTasks();
    try {
      await _source.stop();
    } catch (_) {
      // A source may never have started; stopping must be idempotent.
    }
  }

  void _stopScanTasks() {
    _candidateSub?.cancel();
    _candidateSub = null;
    _scanTimer?.cancel();
    _scanTimer = null;
  }

  String? _resolveApSsid(DiscoveryCandidate candidate) =>
      candidate.apSsid ??
      _apSsids[_mergeKeyOf(candidate)] ??
      apSsidFromCandidateId(candidate.candidateId);

  /// Drops the link and releases session resources (idempotent; used by
  /// the machine's error/cleanup paths). Also stops the link listener —
  /// a self-initiated disconnect must not raise linkLost.
  ///
  /// When [preserveApRestore] is true (link-loss modal), the pre-session Wi-Fi
  /// snapshot is retained so a later [reconnectLink] can still restore the
  /// original network when the session finally finishes.
  Future<void> _releaseLink({bool preserveApRestore = false}) async {
    _linkSub?.cancel();
    _linkSub = null;
    final session = _session;
    _session = null;
    final channel = _channel;
    _channel = null;
    await session?.dispose();
    if (channel is UniversalCtGattChannel) {
      await channel.close();
    }
    await _releaseSoftAp(preserveApRestore: preserveApRestore);
  }

  /// After session disposal closes HTTP transport, restore the previous Wi-Fi or
  /// disconnect the device hotspot if no profile was saved. Restoration is best effort
  /// and reentrant; failures must not block cleanup.
  Future<void> _releaseSoftAp({bool preserveApRestore = false}) async {
    final joined = _apRestoreValid;
    _apRestoreValid = false;
    final point = _apRestore;
    if (!preserveApRestore) {
      _apRestore = null;
    }
    if (!joined) return;
    try {
      await _apJoiner.restore(point);
    } catch (error) {
      debugPrint('softAP wlan restore failed: $error');
    }
  }

  /// SoftAP has no pushed link-state stream. HTTP unreachability due to distance,
  /// sleep, or a network switch maps to the same linkLost flow as BLE.
  bool _isApLinkDrop(Object error) =>
      error is SoftapTransportException &&
      error.error == SoftapTransportError.apUnreachable;

  @override
  void dispose() {
    _disposed = true;
    _ctDiscSource?.removeStateListener(_notify);
    unawaited(_stopSources());
    _sweepTimer?.cancel();
    _sweepTimer = null;
    _cancelSelfCheckHold();
    _linkSub?.cancel();
    _phaseSub.cancel();
    _problemSub.cancel();
    unawaited(_releaseLink());
    unawaited(_machine.dispose());
    super.dispose();
  }
}

/// One finished provisioning run — the receipt the history page renders.
/// Captured when the device confirms persistence (config.set stored).
final class SessionReceipt {
  const SessionReceipt({
    required this.deviceName,
    required this.serialNumber,
    required this.model,
    required this.sections,
    required this.appliedAt,
  });

  /// device.info device_name (e.g. "NE101-AABBCC").
  final String deviceName;

  /// device.info serial_number.
  final String serialNumber;

  /// device.info model.
  final String model;

  /// Section names the device reported as stored, in delivery order.
  final List<String> sections;

  /// Local wall-clock time of the confirmed delivery.
  final DateTime appliedAt;
}
