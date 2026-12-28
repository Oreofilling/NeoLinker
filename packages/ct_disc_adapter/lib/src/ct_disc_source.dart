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

/// Opens the throwaway socket one probe leaves through, bound to [nic]'s
/// own address. A seam for tests; the default touches nothing beyond
/// that one datagram.
typedef CtProbeSocketOpener = Future<RawDatagramSocket> Function(
  NicEndpoint nic,
);

Future<RawDatagramSocket> openCtProbeSocket(NicEndpoint nic) =>
    RawDatagramSocket.bind(nic.address, 0);

/// Sends one ct-probe per joined NIC, each through a socket of its own
/// that is closed right after the send, with the multicast egress
/// interface pinned first: without IP_MULTICAST_IF every probe would
/// leave through the default route, and subnets behind the other NICs
/// would never hear the solicitation.
///
/// The listening socket must never carry a probe. On Windows a failed
/// multicast send reports its error on the socket's next read, and a
/// listener that sent stops delivering datagrams; `send` still returns
/// the payload length, so no try/catch sees it. A NIC that refuses the
/// socket, the option, or the send costs its own probe only.
Future<void> sendCtProbe(
  List<NicEndpoint> joinedInterfaces, {
  CtProbeSocketOpener openSocket = openCtProbeSocket,
}) async {
  final group = InternetAddress(kCtDiscMulticastGroup);
  final payload = Uint8List.fromList(utf8.encode(kCtProbePayload));
  final sent = <String>{};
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
    } catch (_) {
      // One unsendable NIC must not abort the sweep across the rest.
    } finally {
      probe?.close();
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
    Future<void> Function(
      RawDatagramSocket socket,
      List<NicEndpoint> joinedNics,
    )? probeSender,
    Future<int> Function(
      CtSetNetworkRequest request,
      List<NicEndpoint> targetNics,
    )? setNetworkSender,
    CtProbeSocketOpener? probeSocketOpener,
    bool includeVirtualNics = false,
    DateTime Function()? now,
  })  : _nicEnumerator = nicEnumerator ?? enumerateNicEndpoints,
        _socketFactory = socketFactory,
        _probeSender = probeSender,
        _setNetworkSender = setNetworkSender,
        _probeSocketOpener = probeSocketOpener ?? openCtProbeSocket,
        _includeVirtual = includeVirtualNics,
        _now = now;

  final Future<List<NicEndpoint>> Function({bool includeVirtual})
      _nicEnumerator;
  final Future<RawDatagramSocket> Function(List<String> nicNames)?
      _socketFactory;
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

  /// An injected sender sees [socket] so tests can follow the sweep; the
  /// default path never sends through the listener (see [sendCtProbe]).
  Future<void> _probe(RawDatagramSocket socket, List<NicEndpoint> joined) =>
      _probeSender != null
          ? _probeSender(socket, joined)
          : sendCtProbe(joined, openSocket: _probeSocketOpener);

  /// NIC pool flag: physical-only by default; the NIC picker widens it
  /// to VPN/virtual adapters. Mutable — [setIncludeVirtualNics] rebinds.
  bool _includeVirtual;
  final DateTime Function()? _now;

  final _candidates = StreamController<DiscoveryCandidate>.broadcast();
  RawDatagramSocket? _socket;
  StreamSubscription<RawSocketEvent>? _socketSub;
  bool _starting = false;
  bool _pendingRebind = false;
  bool _stoppedDuringStart = false;

  /// NICs currently joined (diagnostics + NIC picker state).
  List<NicEndpoint> joinedNics = const <NicEndpoint>[];

  /// Full endpoint pool used for source attribution; unlike [joinedNics]
  /// it keeps every address, so a multi-address NIC still labels
  /// announcements from any of its subnets.
  List<NicEndpoint> _attributionNics = const <NicEndpoint>[];

  /// Latest sighting timestamp per MAC suffix attributed to a physical NIC,
  /// used to keep virtual/VPN duplicate announcements from flapping `host`
  /// while a physical path is live.
  final Map<String, DateTime> _physicalSightingByMac = <String, DateTime>{};

  @override
  DiscoveryChannel get channel => DiscoveryChannel.ctDisc;

  @override
  Stream<DiscoveryCandidate> get candidates => _candidates.stream;

  @override
  Future<void> start() async {
    if (_socket != null || _starting) return;
    _starting = true;
    _stoppedDuringStart = false;
    var needsRebind = false;
    try {
      final nics = await _nicEnumerator(includeVirtual: _includeVirtual);
      if (_stoppedDuringStart) return;
      final socket = await (_socketFactory?.call(
            nics.map((nic) => nic.interfaceName).toList(),
          ) ??
          _bindMulticast(nics));
      if (_stoppedDuringStart) {
        socket.close();
        joinedNics = const <NicEndpoint>[];
        _attributionNics = const <NicEndpoint>[];
        return;
      }
      _socket = socket;
      _attributionNics = nics;
      // Factory-injected sockets bypass _bindMulticast's bookkeeping;
      // there the injected pool is the join seam, so report it as-is.
      if (_socketFactory != null) joinedNics = nics;
      _socketSub = socket.listen(
        (event) {
          if (event != RawSocketEvent.read) return;
          final datagram = socket.receive();
          if (datagram == null) return;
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
        },
        // OS socket errors (e.g. Windows interface reset) must stay isolated
        // instead of escaping as unhandled async errors.
        onError: (Object _) {},
      );
      // Solicit once per fresh start (§3.3): devices answer with an
      // immediate announce instead of waiting out their beacon interval.
      // Isolated so a refusing socket never tears down the listener.
      try {
        await _probe(socket, joinedNics);
      } catch (_) {
        // Probe is an accelerator, never a precondition.
      }
      needsRebind = _pendingRebind && !_stoppedDuringStart;
      _pendingRebind = false;
    } catch (_) {
      // Clear state and propagate bind failures so CompositeDiscoverySource
      // surfaces the channel error and retries on the next scan.
      _socket = null;
      joinedNics = const <NicEndpoint>[];
      _attributionNics = const <NicEndpoint>[];
      _pendingRebind = false;
      rethrow;
    } finally {
      _starting = false;
    }
    if (needsRebind && _socket != null) {
      await stop();
      await start();
    }
  }

  @override
  Future<void> stop() async {
    if (_starting) {
      _stoppedDuringStart = true;
      _pendingRebind = false;
    }
    await _socketSub?.cancel();
    _socketSub = null;
    _socket?.close();
    _socket = null;
    joinedNics = const <NicEndpoint>[];
    _attributionNics = const <NicEndpoint>[];
    _physicalSightingByMac.clear();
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
    if (_socket == null) return;
    await stop();
    await start();
  }

  /// Binds once and joins the group through every selected NIC.
  ///
  /// One membership per interface: a NIC holding several unicast
  /// addresses (secondary IPs) still gets a single join — a second
  /// membership for the same group and interface is redundant and
  /// Windows rejects it. [joinedNics] ends up holding only the NICs
  /// whose membership really took, so diagnostics never claim a join
  /// that setsockopt rejected.
  Future<RawDatagramSocket> _bindMulticast(List<NicEndpoint> nics) async {
    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      kCtDiscPort,
      reuseAddress: true,
      reusePort: !Platform.isWindows,
    );
    final group = InternetAddress(kCtDiscMulticastGroup);
    final joined = <NicEndpoint>[];
    final joinedInterfaces = <String>{};
    for (final endpoint in nics) {
      if (!joinedInterfaces.add(endpoint.interfaceName)) continue;
      try {
        _joinGroup(socket, group, endpoint.address);
        joined.add(endpoint);
      } catch (_) {
        // One unjoinable NIC (some VPN adapters refuse) must not take
        // down the whole channel; the rest keep listening.
      }
    }
    joinedNics = joined;
    return socket;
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
