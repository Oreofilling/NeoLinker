/// CT-Disc discovery source: joins the announcement multicast group on
/// the allowed NICs, turns ct-announce datagrams into candidates
/// (product flow 5.3), and solicits with ct-probe (docs/ct-disc-protocol.md
/// v1.2.0 §3.3).
///
/// Announces beacon every 5 s on their own; the ct-probe solicitation
/// makes a device answer immediately instead of waiting for its next
/// beacon, which is what keeps a fresh scan short. NE503's device side
/// does not answer probes yet (its listener only handles ct-announce
/// and ct-set-network), so the send is forward-compatible rather than
/// load-bearing today. The candidate id encodes the receiving interface
/// so a device answering on two subnets stays visible on both (5.3:
/// same response on different NICs is displayed separately); the
/// registry still merges by MAC suffix across channels.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:discovery_domain/discovery_domain.dart';

import 'ct_announce.dart';
import 'ct_set_network.dart';
import 'nic_classifier.dart';

/// Multicast group announced by NE301 firmware (ct_discover.h).
const String kCtDiscMulticastGroup = '239.255.255.250';

/// Announcement port (ct_discover.h).
const int kCtDiscPort = 19850;

/// IPPROTO_IP / SOL_IP for the IPv4 membership socket option (identical
/// value 0 on Linux, Windows and macOS).
const int kIpProtoIpLevel = 0;

/// IP_ADD_MEMBERSHIP under BSD numbering (ws2ipdef.h on Windows,
/// netinet/in.h on macOS).
const int kIpAddMembershipBsd = 12;

/// IP_ADD_MEMBERSHIP under Linux (uapi/linux/in.h).
const int kIpAddMembershipLinux = 35;

/// Resolves the IP_ADD_MEMBERSHIP option number for [operatingSystem].
///
/// The option name is portable but the number is not: hardcoding one
/// platform's value fails setsockopt on the others (Windows answers
/// WSAENOPROTOOPT 10042), and a swallowed per-NIC failure turns that
/// into a silently dead channel.
int ipAddMembershipFor(String operatingSystem) =>
    operatingSystem == 'linux' ? kIpAddMembershipLinux : kIpAddMembershipBsd;

/// Client solicitation payload (CT-Disc v1.2.0 §3.3): a device that
/// receives it answers with an immediate ct-announce instead of
/// waiting for its next beacon interval.
const String kCtProbePayload = '{"type":"ct-probe"}';

/// IP_MULTICAST_IF under BSD/Winsock2 numbering (ws2ipdef.h on Windows,
/// netinet/in.h on macOS).
const int kIpMulticastIfBsd = 9;

/// IP_MULTICAST_IF under Linux (uapi/linux/in.h).
const int kIpMulticastIfLinux = 32;

/// Resolves the IP_MULTICAST_IF option number (in_addr payload) for
/// [operatingSystem].
///
/// Like IP_ADD_MEMBERSHIP, the option number is platform-specific: Linux
/// defines 32 (2 is IP_TTL), while Windows (ws2ipdef.h) and macOS
/// (netinet/in.h) define 9 (2 is IP_HDRINCL).
int ipMulticastIfFor(String operatingSystem) =>
    operatingSystem == 'linux' ? kIpMulticastIfLinux : kIpMulticastIfBsd;

/// Channel liveness timeout (CT-Disc v1.2.0 §5): a discovered row stays
/// listed this long after the last ct-announce on its ct-disc leg.
const Duration kCtDiscChannelTimeout = Duration(seconds: 30);

/// Periodic NIC & multicast-membership reconciliation interval while
/// [CtDiscDiscoverySource] is active. Catches newly granted macOS Local
/// Network Privacy permission, hot-plugged USB-Ethernet adapters, DHCP/APIPA
/// address transitions, and async socket recovery.
const Duration kCtDiscReconcileInterval = Duration(seconds: 3);

/// Opens the throwaway socket one probe leaves through, bound to [nic]'s
/// own address. A seam for tests; the default touches nothing beyond
/// that one datagram.
typedef CtProbeSocketOpener = Future<RawDatagramSocket> Function(
  NicEndpoint nic,
);

/// Opens a throwaway default-route UDP socket used to send an outbound
/// `ct-probe` when no per-NIC membership succeeded (e.g. macOS 15+ Local
/// Network Privacy not yet granted).
typedef CtDefaultRouteProbeSocketOpener = Future<RawDatagramSocket> Function();

/// Joins [socket] to multicast [group] on [endpoint]. Injectable in tests to
/// simulate per-NIC `IP_ADD_MEMBERSHIP` failures and recovery without
/// touching host kernel multicast tables.
typedef CtMulticastJoiner = void Function(
  RawDatagramSocket socket,
  InternetAddress group,
  NicEndpoint endpoint,
);

Future<RawDatagramSocket> openCtProbeSocket(NicEndpoint nic) =>
    RawDatagramSocket.bind(nic.address, 0);

Future<RawDatagramSocket> openDefaultRouteProbeSocket() =>
    RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);

/// Sends one ct-probe per joined NIC, each through a socket of its own
/// that is closed right after the send, with the multicast egress
/// interface pinned first: without IP_MULTICAST_IF every probe would
/// leave through the default route, and subnets behind the other NICs
/// would never hear the solicitation.
///
/// When [joinedInterfaces] is empty or every per-NIC send fails (for
/// example, before macOS 15+ Local Network Privacy is granted), still
/// attempts a throwaway default-route UDP send to `239.255.255.250:19850`
/// so macOS `nehelper`/`networkd` reliably presents the Local Network
/// permission prompt (Apple TN3179).
///
/// The listening socket must never carry a probe. On Windows a failed
/// multicast send reports its error on the socket's next read, and a
/// listener that sent stops delivering datagrams; `send` still returns
/// the payload length, so no try/catch sees it. A NIC that refuses the
/// socket, the option, or the send costs its own probe only.
Future<void> sendCtProbe(
  List<NicEndpoint> joinedInterfaces, {
  CtProbeSocketOpener openSocket = openCtProbeSocket,
  CtDefaultRouteProbeSocketOpener openDefaultRouteSocket =
      openDefaultRouteProbeSocket,
}) async {
  final group = InternetAddress(kCtDiscMulticastGroup);
  final payload = Uint8List.fromList(utf8.encode(kCtProbePayload));
  final sent = <String>{};
  var delivered = 0;
  for (final nic in joinedInterfaces) {
    if (!sent.add(nic.interfaceName)) continue; // one probe per interface
    RawDatagramSocket? probe;
    try {
      probe = await openSocket(nic);
      probe.setRawOption(RawSocketOption(
        kIpProtoIpLevel,
        ipMulticastIfFor(Platform.operatingSystem),
        Uint8List.fromList(nic.address.rawAddress.take(4).toList()),
      ));
      probe.send(payload, group, kCtDiscPort);
      delivered++;
    } catch (_) {
      // One unsendable NIC must not abort the sweep across the rest.
    } finally {
      probe?.close();
    }
  }
  if (delivered == 0) {
    RawDatagramSocket? fallback;
    try {
      fallback = await openDefaultRouteSocket();
      fallback.send(payload, group, kCtDiscPort);
    } catch (_) {
      // Probe failure must never crash scanning.
    } finally {
      fallback?.close();
    }
  }
}

/// Sources whose channel supports active solicitation implement this;
/// the scan loop re-fires the solicitation at every scan start. It is a
/// subtype of [DiscoverySource] (a solicitable source is a discovery
/// source), which also keeps Dart's `is` promotion working at fan-out
/// call sites.
abstract interface class ProbeCapableDiscoverySource
    implements DiscoverySource {
  /// Re-sends the channel solicitation on a live channel; no-op while
  /// the channel is stopped.
  Future<void> sendProbe();
}

/// Normalizes one observation into a candidate.
///
/// The announce carries no busy flag, so busy=false / provisionable=true
/// — the session attempt is the arbiter, same as the AP channel.
DiscoveryCandidate ctDiscCandidateFromObservation(
  CtDiscObservation observation, {
  required String interfaceName,
  DateTime Function()? now,
}) {
  final seen = (now ?? DateTime.now)();
  final sn = observation.serialNumber?.trim();
  return DiscoveryCandidate(
    candidateId: 'ctdisc:${observation.macSuffix}@$interfaceName',
    macSuffix: observation.macSuffix,
    macAddress: observation.rawMac,
    serialNumber: (sn != null && sn.isNotEmpty) ? sn : null,
    modelHint: observation.product,
    // The beacon's port field is loopback-bound on NE503 (platform-api
    // listens on 127.0.0.1:8080) and unreachable remotely; carry only the
    // address and let consumers pick the port per surface (console/API
    // ride the nginx 443 entry).
    host: observation.ip,
    channels: const {DiscoveryChannel.ctDisc},
    provisionable: true,
    busy: false,
    lastSeen: seen,
    // Feeds the per-channel TTL sweep: this leg stays listed for
    // kCtDiscChannelTimeout even while the faster channels expire.
    lastSeenByChannel: {DiscoveryChannel.ctDisc: seen},
  );
}

/// Multicast listener source.
final class CtDiscDiscoverySource
    implements ChannelDiscoverySource, ProbeCapableDiscoverySource {
  CtDiscDiscoverySource({
    Future<List<NicEndpoint>> Function({bool includeVirtual})? nicEnumerator,
    Future<RawDatagramSocket> Function(List<String> nicNames)? socketFactory,
    CtMulticastJoiner? multicastJoiner,
    Future<void> Function(
      RawDatagramSocket socket,
      List<NicEndpoint> joinedNics,
    )? probeSender,
    Future<int> Function(
      CtSetNetworkRequest request,
      List<NicEndpoint> targetNics,
    )? setNetworkSender,
    CtProbeSocketOpener? probeSocketOpener,
    CtDefaultRouteProbeSocketOpener? defaultRouteProbeSocketOpener,
    Duration reconcileInterval = kCtDiscReconcileInterval,
    void Function()? onStateChanged,
    bool includeVirtualNics = false,
    DateTime Function()? now,
  })  : _nicEnumerator = nicEnumerator ?? enumerateNicEndpoints,
        _socketFactory = socketFactory,
        _multicastJoiner = multicastJoiner,
        _probeSender = probeSender,
        _setNetworkSender = setNetworkSender,
        _probeSocketOpener = probeSocketOpener ?? openCtProbeSocket,
        _defaultRouteProbeSocketOpener =
            defaultRouteProbeSocketOpener ?? openDefaultRouteProbeSocket,
        _reconcileInterval = reconcileInterval,
        _onStateChanged = onStateChanged,
        _includeVirtual = includeVirtualNics,
        _now = now;

  final Future<List<NicEndpoint>> Function({bool includeVirtual})
      _nicEnumerator;
  final Future<RawDatagramSocket> Function(List<String> nicNames)?
      _socketFactory;
  final CtMulticastJoiner? _multicastJoiner;
  final Future<void> Function(
    RawDatagramSocket socket,
    List<NicEndpoint> joinedNics,
  )? _probeSender;
  final Future<int> Function(
    CtSetNetworkRequest request,
    List<NicEndpoint> targetNics,
  )? _setNetworkSender;

  /// Opens the throwaway sockets the default probe sender sends through.
  final CtProbeSocketOpener _probeSocketOpener;

  /// Opens the default-route throwaway socket used when [joinedNics] is empty.
  final CtDefaultRouteProbeSocketOpener _defaultRouteProbeSocketOpener;

  final Duration _reconcileInterval;
  final void Function()? _onStateChanged;
  final List<void Function()> _stateListeners = <void Function()>[];

  /// An injected sender sees [socket] so tests can follow the sweep; the
  /// default path never sends through the listener (see [sendCtProbe]).
  Future<void> _probe(RawDatagramSocket socket, List<NicEndpoint> joined) =>
      _probeSender != null
          ? _probeSender(socket, joined)
          : sendCtProbe(
              joined,
              openSocket: _probeSocketOpener,
              openDefaultRouteSocket: _defaultRouteProbeSocketOpener,
            );

  /// NIC pool flag: physical-only by default; the NIC picker widens it
  /// to VPN/virtual adapters. Mutable — [setIncludeVirtualNics] rebinds.
  bool _includeVirtual;
  final DateTime Function()? _now;

  final _candidates = StreamController<DiscoveryCandidate>.broadcast();
  RawDatagramSocket? _socket;
  StreamSubscription<RawSocketEvent>? _socketSub;
  Timer? _reconcileTimer;
  bool _active = false;
  bool _starting = false;
  bool _reconciling = false;
  bool _pendingRebind = false;
  int _generation = 0;

  /// NICs currently joined (diagnostics + NIC picker state).
  List<NicEndpoint> joinedNics = const <NicEndpoint>[];

  /// Per-interface `IP_ADD_MEMBERSHIP` join failures observed on the current
  /// listener socket, keyed by interface name. Cleared as soon as a NIC joins
  /// successfully, disappears, or the source stops.
  final Map<String, Object> _joinErrors = <String, Object>{};
  Map<String, Object> get joinErrors => Map.unmodifiable(_joinErrors);

  /// Latest socket-level bind or async OS error, cleared on recovery or [stop].
  Object? _lastSocketError;
  Object? get lastSocketError => _lastSocketError;

  /// Full endpoint pool used for source attribution; unlike [joinedNics]
  /// it keeps every address, so a multi-address NIC still labels
  /// announcements from any of its subnets.
  List<NicEndpoint> _attributionNics = const <NicEndpoint>[];

  /// Latest sighting timestamp per MAC suffix attributed to a physical NIC,
  /// used to keep virtual/VPN duplicate announcements from flapping `host`
  /// while a physical path is live.
  final Map<String, DateTime> _physicalSightingByMac = <String, DateTime>{};

  /// Registers a listener notified whenever [joinedNics], [joinErrors], or
  /// [lastSocketError] changes.
  void addStateListener(void Function() listener) {
    if (!_stateListeners.contains(listener)) {
      _stateListeners.add(listener);
    }
  }

  /// Removes a previously registered state listener.
  void removeStateListener(void Function() listener) {
    _stateListeners.remove(listener);
  }

  void _notifyStateChanged() {
    _onStateChanged?.call();
    for (final listener in List<void Function()>.of(_stateListeners)) {
      listener();
    }
  }

  @override
  DiscoveryChannel get channel => DiscoveryChannel.ctDisc;

  @override
  Stream<DiscoveryCandidate> get candidates => _candidates.stream;

  @override
  Future<void> start() async {
    if (_socket != null || _starting) return;
    _active = true;
    _starting = true;
    final gen = _generation;
    var needsRebind = false;
    try {
      await _bindAndAttach(gen);
      if (!_active || gen != _generation) return;
      _startReconcileTimer(gen);
      needsRebind = _pendingRebind && _active && gen == _generation;
      _pendingRebind = false;
    } catch (error) {
      if (gen == _generation) {
        _active = false;
        _reconcileTimer?.cancel();
        _reconcileTimer = null;
        _socket = null;
        joinedNics = const <NicEndpoint>[];
        _attributionNics = const <NicEndpoint>[];
        _joinErrors.clear();
        _lastSocketError = error;
        _pendingRebind = false;
        _notifyStateChanged();
      }
      rethrow;
    } finally {
      _starting = false;
    }
    if (needsRebind && _active && gen == _generation) {
      await stop();
      await start();
    }
  }

  Future<void> _bindAndAttach(int gen) async {
    final nics = await _nicEnumerator(includeVirtual: _includeVirtual);
    if (!_active || gen != _generation) return;
    final socket = await (_socketFactory?.call(
          nics.map((nic) => nic.interfaceName).toList(),
        ) ??
        RawDatagramSocket.bind(
          InternetAddress.anyIPv4,
          kCtDiscPort,
          reuseAddress: true,
          reusePort: !Platform.isWindows,
        ));
    if (!_active || gen != _generation) {
      _closeQuietly(socket);
      return;
    }
    final group = InternetAddress(kCtDiscMulticastGroup);
    final joined = <NicEndpoint>[];
    final nextErrors = <String, Object>{};
    final seenInterfaces = <String>{};
    for (final endpoint in nics) {
      if (!seenInterfaces.add(endpoint.interfaceName)) continue;
      if (_shouldRunMulticastJoin) {
        try {
          _joinEndpoint(socket, group, endpoint);
          joined.add(endpoint);
        } catch (error) {
          nextErrors[endpoint.interfaceName] = error;
        }
      } else {
        // Factory-injected sockets without an explicit multicastJoiner keep
        // the lightweight loopback seam used by unit tests.
        joined.add(endpoint);
      }
    }
    _socket = socket;
    joinedNics = joined;
    _attributionNics = nics;
    _joinErrors
      ..clear()
      ..addAll(nextErrors);
    _lastSocketError = null;
    _socketSub = socket.listen(
      (event) {
        if (event == RawSocketEvent.closed) {
          _handleSocketTerminated(socket);
          return;
        }
        if (event != RawSocketEvent.read) return;
        try {
          while (_socket == socket) {
            final datagram = socket.receive();
            if (datagram == null) break;
            _handleDatagram(datagram);
          }
        } catch (error) {
          _handleSocketTerminated(socket, error: error);
        }
      },
      // OS socket errors (e.g. Windows interface reset, macOS network change)
      // close the underlying dart:io socket. Reset local state immediately so
      // the next reconciliation tick or start() can re-bind cleanly.
      onError: (Object error, StackTrace _) =>
          _handleSocketTerminated(socket, error: error),
      onDone: () => _handleSocketTerminated(socket),
      cancelOnError: false,
    );
    _notifyStateChanged();
    // Solicit once per fresh start (§3.3) and even when joinedNics is empty so
    // macOS 15+ Local Network Privacy reliably presents its permission prompt.
    // Isolated so a refusing socket never tears down the listener.
    try {
      await _probe(socket, joinedNics);
    } catch (_) {
      // Probe is an accelerator / prompt trigger, never a precondition.
    }
  }

  void _handleDatagram(Datagram datagram) {
    final observation = parseCtAnnounce(datagram.data);
    if (observation == null) return;
    final attribution = _attributeDatagram(datagram);
    final seen = (_now ?? DateTime.now)();
    if (attribution.nicClass == NicClass.physical) {
      _physicalSightingByMac[observation.macSuffix] = seen;
    } else if (attribution.nicClass == NicClass.virtualOrVpn) {
      final lastPhysical = _physicalSightingByMac[observation.macSuffix];
      if (lastPhysical != null &&
          seen.difference(lastPhysical) <= kCtDiscChannelTimeout) {
        // Keep the physical subnet host stable while a physical sighting
        // is still live; virtual/VPN takes over if the physical leg ages out.
        return;
      }
    }
    _candidates.add(
      ctDiscCandidateFromObservation(
        observation,
        interfaceName: attribution.interfaceName,
        now: () => seen,
      ),
    );
  }

  void _handleSocketTerminated(
    RawDatagramSocket socket, {
    Object? error,
  }) {
    if (_socket != socket) return;
    final sub = _socketSub;
    _socketSub = null;
    _socket = null;
    joinedNics = const <NicEndpoint>[];
    _attributionNics = const <NicEndpoint>[];
    _lastSocketError =
        error ?? const SocketException('CT-Disc listener socket closed');
    if (sub != null) {
      unawaited(sub.cancel());
    }
    _closeQuietly(socket);
    _notifyStateChanged();
  }

  void _startReconcileTimer(int gen) {
    _reconcileTimer?.cancel();
    _reconcileTimer = null;
    if (_reconcileInterval <= Duration.zero) return;
    _reconcileTimer = Timer.periodic(
      _reconcileInterval,
      (_) => unawaited(_reconcileTick(gen)),
    );
  }

  /// Runs one NIC & multicast-membership reconciliation pass while active.
  /// Guarded against overlapping async runs and safe to call directly in tests.
  Future<void> reconcileNics() => _reconcileTick(_generation);

  Future<void> _reconcileTick(int gen) async {
    if (!_active || gen != _generation || _starting || _reconciling) return;
    _reconciling = true;
    try {
      final socket = _socket;
      if (socket == null) {
        // Listener socket died while active — attempt a clean re-bind.
        try {
          await _bindAndAttach(gen);
        } catch (error) {
          if (_active && gen == _generation) {
            final changed = _lastSocketError.toString() != error.toString();
            _lastSocketError = error;
            if (changed) _notifyStateChanged();
          }
        }
        return;
      }

      final nics = await _nicEnumerator(includeVirtual: _includeVirtual);
      if (!_active || gen != _generation || _socket != socket) return;

      final primaryByIface = <String, NicEndpoint>{};
      final addressesByIface = <String, Set<String>>{};
      for (final endpoint in nics) {
        primaryByIface.putIfAbsent(endpoint.interfaceName, () => endpoint);
        addressesByIface
            .putIfAbsent(endpoint.interfaceName, () => <String>{})
            .add(endpoint.address.address);
      }

      final prevJoinedSig = _joinedSignature(joinedNics);
      final prevErrorSig = _errorSignature(_joinErrors);

      final joinedByIface = <String, NicEndpoint>{
        for (final ep in joinedNics)
          if (primaryByIface.containsKey(ep.interfaceName))
            ep.interfaceName: ep,
      };
      _joinErrors.removeWhere((iface, _) => !primaryByIface.containsKey(iface));

      final group = InternetAddress(kCtDiscMulticastGroup);
      final newlyJoined = <NicEndpoint>[];

      for (final MapEntry(key: iface, value: endpoint)
          in primaryByIface.entries) {
        final existing = joinedByIface[iface];
        if (existing != null &&
            existing.address.address == endpoint.address.address) {
          continue;
        }
        if (_shouldRunMulticastJoin) {
          try {
            _joinEndpoint(socket, group, endpoint);
            joinedByIface[iface] = endpoint;
            _joinErrors.remove(iface);
            newlyJoined.add(endpoint);
          } catch (error) {
            final existingStillPresent = existing != null &&
                (addressesByIface[iface]?.contains(existing.address.address) ??
                    false);
            if (!existingStillPresent) {
              joinedByIface.remove(iface);
              _joinErrors[iface] = error;
            }
          }
        } else {
          joinedByIface[iface] = endpoint;
          _joinErrors.remove(iface);
          newlyJoined.add(endpoint);
        }
      }

      final nextJoined = <NicEndpoint>[
        for (final iface in primaryByIface.keys)
          if (joinedByIface[iface] case final ep?) ep,
      ];
      joinedNics = nextJoined;
      _attributionNics = nics;

      final changed = _joinedSignature(nextJoined) != prevJoinedSig ||
          _errorSignature(_joinErrors) != prevErrorSig;
      if (changed) {
        _notifyStateChanged();
      }
      if (newlyJoined.isNotEmpty &&
          _active &&
          gen == _generation &&
          _socket == socket) {
        try {
          await _probe(socket, newlyJoined);
        } catch (_) {
          // Probe failure must not interrupt reconciliation.
        }
      }
    } catch (_) {
      // Enumeration glitches must not crash the periodic timer.
    } finally {
      _reconciling = false;
    }
  }

  static String _joinedSignature(List<NicEndpoint> endpoints) =>
      endpoints.map((ep) => '${ep.interfaceName}:${ep.address.address}').join('|');

  static String _errorSignature(Map<String, Object> errors) {
    final keys = errors.keys.toList()..sort();
    return keys.map((k) => '$k:${errors[k]}').join('|');
  }

  bool get _shouldRunMulticastJoin =>
      _multicastJoiner != null || _socketFactory == null;

  void _joinEndpoint(
    RawDatagramSocket socket,
    InternetAddress group,
    NicEndpoint endpoint,
  ) {
    final custom = _multicastJoiner;
    if (custom != null) {
      custom(socket, group, endpoint);
      return;
    }
    _joinGroup(socket, group, endpoint.address);
  }

  static void _closeQuietly(RawDatagramSocket? socket) {
    if (socket == null) return;
    try {
      socket.close();
    } catch (_) {}
  }

  @override
  Future<void> stop() async {
    _active = false;
    _generation++;
    _pendingRebind = false;
    _reconcileTimer?.cancel();
    _reconcileTimer = null;
    final sub = _socketSub;
    _socketSub = null;
    final socket = _socket;
    _socket = null;
    final hadState = joinedNics.isNotEmpty ||
        _joinErrors.isNotEmpty ||
        _lastSocketError != null;
    joinedNics = const <NicEndpoint>[];
    _attributionNics = const <NicEndpoint>[];
    _joinErrors.clear();
    _lastSocketError = null;
    _physicalSightingByMac.clear();
    await sub?.cancel();
    _closeQuietly(socket);
    if (hadState) {
      _notifyStateChanged();
    }
  }

  @override
  Future<void> sendProbe() async {
    final socket = _socket;
    if (socket == null) return; // channel down: silent no-op
    try {
      await _probe(socket, joinedNics);
    } catch (_) {
      // Same posture as the start-time probe: never fatal.
    }
  }

  /// Sends a `ct-set-network` multicast datagram across active NICs and follows
  /// up with a `ct-probe` solicitation when the listener is running so updated
  /// `ct-announce` beacons surface quickly.
  Future<int> sendSetNetwork(CtSetNetworkRequest request) async {
    request.encodePayload(); // Validate before touching network interfaces.
    final targetNics = joinedNics.isNotEmpty
        ? joinedNics
        : await _nicEnumerator(includeVirtual: _includeVirtual);
    final sentCount = _setNetworkSender != null
        ? await _setNetworkSender(request, targetNics)
        : await sendCtSetNetwork(
            request,
            targetNics,
            openSocket: _probeSocketOpener,
          );
    if (_socket != null) {
      await sendProbe();
    }
    return sentCount;
  }

  /// Whether the NIC pool includes VPN/virtual adapters (picker state).
  bool get includeVirtualNics => _includeVirtual;

  /// Widens or narrows the NIC pool. Same-flag calls are no-ops; a live
  /// channel rebinds on the new pool (candidates that only the old pool
  /// could see age out by TTL); a stopped channel just records the flag
  /// for its next start; a starting channel schedules a rebind once startup
  /// settles.
  Future<void> setIncludeVirtualNics(bool includeVirtual) async {
    if (_includeVirtual == includeVirtual) return;
    _includeVirtual = includeVirtual;
    if (_starting) {
      _pendingRebind = true;
      return;
    }
    if (!_active) return;
    await stop();
    await start();
  }

  // Dart removed RawDatagramSocket.joinMulticastGroup; membership goes
  // through the raw IP_ADD_MEMBERSHIP socket option instead. The level
  // (IPPROTO_IP = 0) is portable, but the option NUMBER is not — see
  // ipAddMembershipFor. The payload is the 8-byte ip_mreq
  // {group, interface address}.
  static void _joinGroup(
    RawDatagramSocket socket,
    InternetAddress group,
    InternetAddress nicAddress,
  ) {
    final mreq = Uint8List(8)
      ..setAll(0, group.rawAddress.take(4).toList())
      ..setAll(4, nicAddress.rawAddress.take(4).toList());
    socket.setRawOption(
      RawSocketOption(
        kIpProtoIpLevel,
        ipAddMembershipFor(Platform.operatingSystem),
        mreq,
      ),
    );
  }

  /// Best-effort NIC attribution: prefer a physical NIC whose /24 contains the
  /// datagram source over a virtual/VPN NIC on the same subnet, else fall back
  /// to the source address itself.
  ({String interfaceName, NicClass? nicClass}) _attributeDatagram(
    Datagram datagram,
  ) {
    NicEndpoint? virtualMatch;
    for (final nic in _attributionNics) {
      if (_sameSubnet(nic.address, datagram.address)) {
        if (nic.nicClass == NicClass.physical) {
          return (interfaceName: nic.interfaceName, nicClass: nic.nicClass);
        }
        virtualMatch ??= nic;
      }
    }
    if (virtualMatch != null) {
      return (
        interfaceName: virtualMatch.interfaceName,
        nicClass: virtualMatch.nicClass,
      );
    }
    return (interfaceName: datagram.address.address, nicClass: null);
  }

  static bool _sameSubnet(InternetAddress nic, InternetAddress source) {
    final nicRaw = nic.rawAddress;
    final srcRaw = source.rawAddress;
    if (nicRaw.length != 4 || srcRaw.length != 4) return false;
    // /24 assumption is fine for attribution display: exactness is not
    // required, only a stable label.
    return nicRaw[0] == srcRaw[0] &&
        nicRaw[1] == srcRaw[1] &&
        nicRaw[2] == srcRaw[2];
  }
}
