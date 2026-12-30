/// ct_disc_adapter tests: announce parsing against the NE301 wire format,
/// NIC classification heuristics, and the listener source driven through
/// an injected loopback socket (multicast itself only runs on real NICs).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ct_disc_adapter/ct_disc_adapter.dart';
import 'package:discovery_domain/discovery_domain.dart';
import 'package:test/test.dart';

const _announce = '{"type":"ct-announce","product":"NE301",'
    '"sn":"NE301202610270001","mac":"aa:bb:cc:84:c1:02","ip":"192.168.1.42",'
    '"fw":"1.8.0","port":80,"hw":"N6","caps":["wifi","cellular","poe"]}';

void main() {
  group('parseCtAnnounce', () {
    test('parses a real-shape NE301 announcement', () {
      final observation = parseCtAnnounce(utf8.encode(_announce));
      expect(observation, isNotNull);
      expect(observation!.macSuffix, '84C102');
      expect(observation.rawMac, 'aa:bb:cc:84:c1:02');
      expect(observation.product, 'NE301');
      expect(observation.ip, '192.168.1.42');
      expect(observation.port, 80);
      expect(observation.serialNumber, 'NE301202610270001');
      expect(observation.firmware, '1.8.0');
      expect(observation.capabilities, ['wifi', 'cellular', 'poe']);
    });

    test('rejects foreign and malformed datagrams', () {
      const ssdp =
          'NOTIFY * HTTP/1.1 HOST: 239.255.255.250:1900 NT: ssdp:alive';
      for (final payload in [
        ssdp,
        '{"type":"ssdp:alive"}', // wrong type on the shared group
        '{"type":"ct-announce","product":"NE301"}', // no mac/ip/port
        '{"type":"ct-announce","product":"NE301","mac":"not-a-mac",'
            '"ip":"1.2.3.4","port":80}',
        '{"type":"ct-announce","product":42,"mac":"aa:bb:cc:dd:ee:ff",'
            '"ip":"1.2.3.4","port":80}',
        '{"type":"ct-announce","product":"NE503","mac":"aa:bb:cc:dd:ee:ff",'
            '"ip":"127.0.0.1/?a=1&calc.exe","port":443}', // shell injection ip
        '{"type":"ct-announce","product":"NE503","mac":"aa:bb:cc:dd:ee:ff",'
            '"ip":"evil.example","port":443}', // hostname, not IPv4
        '{"type":"ct-announce","product":"NE503","mac":"aa:bb:cc:dd:ee:ff",'
            '"ip":"::1","port":443}', // IPv6, not IPv4
        '[1,2,3]', // not an object
        '',
      ]) {
        expect(parseCtAnnounce(utf8.encode(payload)), isNull, reason: payload);
      }
    });

    test('rejects non-UTF-8 bytes without throwing', () {
      expect(parseCtAnnounce([0xff, 0xfe, 0xfd]), isNull);
    });

    test('suffix is uppercase regardless of announce casing', () {
      final observation = parseCtAnnounce(
        utf8.encode(
          '{"type":"ct-announce","product":"NE301",'
          '"mac":"AA:BB:CC:BB:C6:DC","ip":"192.168.1.1","port":80}',
        ),
      );
      expect(observation!.macSuffix, 'BBC6DC');
    });
  });

  group('classifyNic', () {
    test('physical adapters stay physical', () {
      for (final name in [
        'Ethernet',
        'WLAN',
        'Wi-Fi',
        'eno1',
        'en0',
        'Apple USB Ethernet',
      ]) {
        expect(classifyNic(name), NicClass.physical, reason: name);
      }
    });

    test('VPN / container / virtual fragments are deprioritized', () {
      for (final name in [
        'vEthernet (Hyper-V)',
        'Tailscale',
        'ZeroTier One',
        'docker0',
        'tun0',
        'utun3',
        'VMware Network Adapter VMnet1',
        'WSL',
        'VPNNic',
        'awdl0',
        'llw0',
        'anpi0',
        'bridge0',
        'ap1',
        'wg0',
        'wg-mullvad',
        'Mullvad',
        'Clash',
      ]) {
        expect(classifyNic(name), NicClass.virtualOrVpn, reason: name);
      }
    });
  });

  group('ipAddMembershipFor', () {
    test('option number follows the OS numbering', () {
      // BSD lineage (ws2ipdef.h / netinet/in.h) numbers membership 12;
      // Linux (uapi/linux/in.h) numbers it 35. The old code hardcoded 5
      // everywhere, which WSAENOPROTOOPT-rejected every join on Windows
      // and left the channel silently dead.
      expect(ipAddMembershipFor('windows'), 12);
      expect(ipAddMembershipFor('macos'), 12);
      expect(ipAddMembershipFor('linux'), 35);
    });
  });

  group('ipMulticastIfFor', () {
    test('option number follows the OS numbering', () {
      // Windows (ws2ipdef.h) and macOS (netinet/in.h) define IP_MULTICAST_IF
      // as 9; Linux (uapi/linux/in.h) defines it as 32.
      expect(ipMulticastIfFor('windows'), 9);
      expect(ipMulticastIfFor('macos'), 9);
      expect(ipMulticastIfFor('linux'), 32);
    });
  });

  group('ctDiscCandidateFromObservation', () {
    test('candidate id encodes suffix and interface', () {
      final observation = parseCtAnnounce(utf8.encode(_announce))!;
      final candidate = ctDiscCandidateFromObservation(
        observation,
        interfaceName: 'Ethernet',
        now: () => DateTime(2026, 11, 5, 23, 30),
      );
      expect(candidate.candidateId, 'ctdisc:84C102@Ethernet');
      expect(candidate.macSuffix, '84C102');
      expect(candidate.macAddress, 'aa:bb:cc:84:c1:02');
      expect(candidate.serialNumber, 'NE301202610270001');
      expect(candidate.modelHint, 'NE301');
      // The beacon ip flows into the candidate host (LAN console entry);
      // the beacon port is deliberately NOT carried — devices report a
      // loopback-bound port, consumers pick 443 for the https entry.
      expect(candidate.host, '192.168.1.42');
      expect(candidate.channels, const {DiscoveryChannel.ctDisc});
      expect(candidate.provisionable, isTrue);
      expect(candidate.busy, isFalse);
      // Per-channel liveness feeds the registry's per-channel TTL sweep.
      expect(
        candidate.lastSeenByChannel,
        {
          DiscoveryChannel.ctDisc: DateTime(2026, 11, 5, 23, 30),
        },
      );
    });
  });

  group('ct-probe solicitation (v1.2.0 §3.3)', () {
    test('probe payload is the spec wire format', () {
      // jsonDecode pins the exact bytes a device must recognize; any
      // reformatting of the constant shows up here first.
      expect(jsonDecode(kCtProbePayload), {'type': 'ct-probe'});
    });

    test(
        'start fires one probe through the joined NICs; idempotent start does not refire',
        () async {
      final loopbackSocket = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final probeCalls = <(RawDatagramSocket, List<NicEndpoint>)>[];
      final source = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async => [
          NicEndpoint(
            interfaceName: 'lo0',
            address: InternetAddress.loopbackIPv4,
            nicClass: NicClass.physical,
          ),
        ],
        socketFactory: (names) async => loopbackSocket,
        probeSender: (socket, nics) async => probeCalls.add((socket, nics)),
      );
      await source.start();
      await source.start(); // second start is a no-op: no second probe

      expect(probeCalls, hasLength(1));
      expect(probeCalls.single.$1, same(loopbackSocket));
      expect(probeCalls.single.$2.single.interfaceName, 'lo0');

      await source.stop();
      await source.sendProbe(); // stopped channel: silent no-op
      expect(probeCalls, hasLength(1));
    });

    test('sendProbe refires on a live channel for later scans', () async {
      final loopbackSocket = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      var probeCount = 0;
      final source = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async => [],
        socketFactory: (names) async => loopbackSocket,
        probeSender: (socket, nics) async => probeCount++,
      );
      await source.start(); // scan 1: probe rides the start transition
      await source.sendProbe(); // scan 2+: the scan loop re-fires it

      expect(probeCount, 2);

      await source.stop();
    });

    test('a throwing probe sender never takes the listener down', () async {
      final loopbackSocket = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final source = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async => [],
        socketFactory: (names) async => loopbackSocket,
        probeSender: (socket, nics) async {
          throw const SocketException('multicast egress refused');
        },
      );
      final received = <DiscoveryCandidate>[];
      final gotOne = Completer<void>();
      final sub = source.candidates.listen((candidate) {
        received.add(candidate);
        if (!gotOne.isCompleted) gotOne.complete();
      });
      await source.start(); // probe throws; channel must stay alive

      final sender = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      sender.send(utf8.encode(_announce), InternetAddress.loopbackIPv4,
          loopbackSocket.port);
      await gotOne.future.timeout(const Duration(seconds: 5));
      await source.stop();
      await sub.cancel();
      sender.close();

      expect(received.single.macSuffix, '84C102');
    });

    test('setIncludeVirtualNics rebinds a live channel on the new pool',
        () async {
      final sockets = <RawDatagramSocket>[];
      var socketsClosed = 0;
      final enumerationFlags = <bool>[];
      // Two live sockets so the rebind swaps to a fresh one; the closed
      // counter proves the old listener was released, not leaked.
      final pool = [
        await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0),
        await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0),
      ];
      final source = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async {
          enumerationFlags.add(includeVirtual);
          return [
            NicEndpoint(
              interfaceName: includeVirtual ? 'vEthernet (Hyper-V)' : 'lo0',
              address: InternetAddress.loopbackIPv4,
              nicClass: includeVirtual
                  ? NicClass.virtualOrVpn
                  : NicClass.physical,
            ),
          ];
        },
        socketFactory: (names) async {
          final socket = pool[sockets.length];
          sockets.add(socket);
          return _CountingCloseSocket(socket, () => socketsClosed++);
        },
      );
      await source.start();
      expect(source.joinedNics.single.interfaceName, 'lo0');
      expect(source.includeVirtualNics, isFalse);

      await source.setIncludeVirtualNics(true);

      // The old socket was closed and a fresh bind happened with the
      // wider pool; joined NICs now carry the virtual endpoint.
      expect(socketsClosed, 1);
      expect(enumerationFlags, [false, true]);
      expect(source.includeVirtualNics, isTrue);
      expect(source.joinedNics.single.interfaceName, 'vEthernet (Hyper-V)');

      // Same flag again is a no-op: no rebind, no extra enumeration.
      await source.setIncludeVirtualNics(true);
      expect(enumerationFlags, [false, true]);

      await source.stop();
    });

    test('setIncludeVirtualNics while stopped only records the flag',
        () async {
      final enumerationFlags = <bool>[];
      final loopbackSocket = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      var factoryCalls = 0;
      final source = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async {
          enumerationFlags.add(includeVirtual);
          return [];
        },
        socketFactory: (names) async {
          factoryCalls++;
          return loopbackSocket;
        },
      );
      await source.setIncludeVirtualNics(true);
      expect(factoryCalls, 0); // no socket churn while stopped

      await source.start();
      expect(enumerationFlags, [true]); // start honors the recorded flag
      expect(source.includeVirtualNics, isTrue);

      await source.stop();
    });
  });

  group('CtDiscDiscoverySource', () {
    test('announcements on the socket become candidates', () async {
      final loopbackSocket = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final source = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async => [
          NicEndpoint(
            interfaceName: 'lo0',
            address: InternetAddress.loopbackIPv4,
            nicClass: NicClass.physical,
          ),
        ],
        socketFactory: (names) async => loopbackSocket,
      );
      final received = <DiscoveryCandidate>[];
      final gotOne = Completer<void>();
      final sub = source.candidates.listen((candidate) {
        received.add(candidate);
        if (!gotOne.isCompleted) gotOne.complete();
      });
      await source.start();
      expect(source.joinedNics.single.interfaceName, 'lo0');

      final sender = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      sender.send(utf8.encode(_announce), InternetAddress.loopbackIPv4,
          loopbackSocket.port);
      await gotOne.future.timeout(const Duration(seconds: 5));
      await source.stop();
      await sub.cancel();
      sender.close();

      expect(received.single.macSuffix, '84C102');
      // Source address 127.0.0.1 /24-matches the lo0 endpoint.
      expect(received.single.candidateId, contains('@lo0'));
    });

    test('garbage datagrams are ignored without error', () async {
      final loopbackSocket = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final source = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async => [],
        socketFactory: (names) async => loopbackSocket,
      );
      final received = <DiscoveryCandidate>[];
      final sub = source.candidates.listen(received.add);
      await source.start();

      final sender = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      sender.send(
        utf8.encode('M-SEARCH * HTTP/1.1'),
        InternetAddress.loopbackIPv4,
        loopbackSocket.port,
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await source.stop();
      await sub.cancel();
      sender.close();

      expect(received, isEmpty);
    });

    test('stop clears join state; start is idempotent', () async {
      final loopbackSocket = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final source = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async => [],
        socketFactory: (names) async => loopbackSocket,
      );
      final sub = source.candidates.listen((_) {});
      await source.start();
      await source.start(); // second start must not rebind
      await source.stop();
      await sub.cancel();

      expect(source.joinedNics, isEmpty);
    });

    test('a failing socket factory propagates the bind error and clears state',
        () async {
      var shouldFail = true;
      final loopbackSocket = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final source = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async => [
          NicEndpoint(
            interfaceName: 'lo0',
            address: InternetAddress.loopbackIPv4,
            nicClass: NicClass.physical,
          ),
        ],
        socketFactory: (names) async {
          if (shouldFail) throw const SocketException('no bind');
          return loopbackSocket;
        },
      );
      await expectLater(source.start(), throwsA(isA<SocketException>()));
      expect(source.joinedNics, isEmpty);

      // A subsequent start retries cleanly once the port/interface recovers.
      shouldFail = false;
      await source.start();
      expect(source.joinedNics.single.interfaceName, 'lo0');
      await source.stop();
    });

    test('setIncludeVirtualNics during start rebinds once startup settles',
        () async {
      final gate = Completer<void>();
      final enumerationFlags = <bool>[];
      final pool = [
        await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0),
        await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0),
      ];
      var socketIdx = 0;
      var closedCount = 0;
      final source = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async {
          enumerationFlags.add(includeVirtual);
          if (enumerationFlags.length == 1) await gate.future;
          return [
            NicEndpoint(
              interfaceName: includeVirtual ? 'wg0' : 'en0',
              address: InternetAddress.loopbackIPv4,
              nicClass: includeVirtual
                  ? NicClass.virtualOrVpn
                  : NicClass.physical,
            ),
          ];
        },
        socketFactory: (names) async =>
            _CountingCloseSocket(pool[socketIdx++], () => closedCount++),
      );

      final startFuture = source.start();
      // Wait for start() to enter nicEnumerator.
      await Future<void>.delayed(Duration.zero);
      await source.setIncludeVirtualNics(true);
      gate.complete();
      await startFuture;

      expect(enumerationFlags, [false, true]);
      expect(closedCount, 1);
      expect(source.joinedNics.single.interfaceName, 'wg0');
      await source.stop();
    });
  });

  group('enumerateNicEndpoints & link-local classification', () {
    test('returns usable IPv4 endpoints (including 169.254.x.x) or none, never throws',
        () async {
      final endpoints = await enumerateNicEndpoints();
      for (final endpoint in endpoints) {
        expect(endpoint.address.type, InternetAddressType.IPv4);
        expect(isUsableNicAddress(endpoint.address), isTrue);
      }
    });

    test('includeVirtual adds vpn-like endpoints to the pool', () async {
      final physical = await enumerateNicEndpoints();
      final all = await enumerateNicEndpoints(includeVirtual: true);
      expect(all.length, greaterThanOrEqualTo(physical.length));
    });

    test('isUsableNicAddress accepts 169.254.x.x and rejects non-unicast IPv4', () {
      expect(isUsableNicAddress(InternetAddress('169.254.12.34')), isTrue);
      expect(isLinkLocalIpv4(InternetAddress('169.254.12.34')), isTrue);
      expect(isUsableNicAddress(InternetAddress('192.168.1.50')), isTrue);
      expect(isLinkLocalIpv4(InternetAddress('192.168.1.50')), isFalse);

      for (final rejected in [
        InternetAddress('0.0.0.0'),
        InternetAddress('0.1.2.3'),
        InternetAddress('127.0.0.1'),
        InternetAddress('127.255.255.254'),
        InternetAddress('224.0.0.1'),
        InternetAddress('239.255.255.250'),
        InternetAddress('240.0.0.1'),
        InternetAddress('255.255.255.255'),
        InternetAddress('::1'),
      ]) {
        expect(
          isUsableNicAddress(rejected),
          isFalse,
          reason: rejected.address,
        );
      }
    });

    test(
        'includes 169.254.x.x physical NICs and orders routable IPv4 ahead of link-local on the same NIC',
        () {
      final endpoints = nicEndpointsFromInterfaces([
        (
          name: 'en7', // Direct USB-C Ethernet with self-assigned APIPA only
          addresses: [
            InternetAddress('0.0.0.0'),
            InternetAddress('169.254.42.10'),
            InternetAddress('224.0.0.251'),
          ],
        ),
        (
          name: 'en0', // Interface carrying link-local before primary IPv4
          addresses: [
            InternetAddress('169.254.1.2'),
            InternetAddress('192.168.1.50'),
            InternetAddress('255.255.255.255'),
          ],
        ),
        (
          name: 'utun3', // Virtual/VPN interface excluded by default
          addresses: [InternetAddress('10.8.0.2')],
        ),
      ]);

      expect(
        endpoints.map((ep) => ep.label).toList(),
        [
          'en7 (169.254.42.10)',
          'en0 (192.168.1.50)',
          'en0 (169.254.1.2)',
        ],
      );
      expect(
        endpoints.every((ep) => ep.nicClass == NicClass.physical),
        isTrue,
      );
    });

    test('sendCtSetNetwork uses 169.254.x.x when sole IP and prefers primary when both exist',
        () async {
      final endpoints = nicEndpointsFromInterfaces([
        (
          name: 'en7',
          addresses: [InternetAddress('169.254.42.10')],
        ),
        (
          name: 'en0',
          addresses: [
            InternetAddress('169.254.1.2'),
            InternetAddress('192.168.1.50'),
          ],
        ),
      ]);
      final boundAddresses = <String>[];
      const request = CtSetNetworkRequest(
        serialNumber: 'NE503-001',
        macAddress: 'aa:bb:cc:dd:ee:ff',
        mode: CtNetworkMode.staticIp,
        ipAddress: '192.168.1.99',
        subnetMask: '255.255.255.0',
      );
      final count = await sendCtSetNetwork(
        request,
        endpoints,
        openSocket: (nic) async {
          boundAddresses.add('${nic.interfaceName}:${nic.address.address}');
          return _ProbeSocket();
        },
      );
      expect(count, 2);
      expect(boundAddresses, ['en7:169.254.42.10', 'en0:192.168.1.50']);
    });
  });

  group('default probe sender', () {
    NicEndpoint lo0(String name) => NicEndpoint(
          interfaceName: name,
          address: InternetAddress.loopbackIPv4,
          nicClass: NicClass.physical,
        );

    test('probes leave through their own sockets, never the listener',
        () async {
      // Windows reports a failed multicast send on the socket's next
      // read, and a listener that sent stops delivering datagrams. That
      // is what failed the v0.4.1 Windows build on the announce test.
      final listener = _CountingCloseSocket(
        await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0),
        () {},
      );
      final probes = <_ProbeSocket>[];
      final source = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async => [lo0('lo0')],
        socketFactory: (names) async => listener,
        probeSocketOpener: (nic) async {
          final probe = _ProbeSocket();
          probes.add(probe);
          return probe;
        },
      );
      await source.start();
      await source.sendProbe();

      expect(listener.sends, 0);
      expect(probes, hasLength(2)); // one per sweep: start, then a scan
      final first = probes.first;
      expect(first.options.single.option,
          ipMulticastIfFor(Platform.operatingSystem));
      expect(utf8.decode(first.sends.single.$1), kCtProbePayload);
      expect(first.sends.single.$2.address, kCtDiscMulticastGroup);
      expect(first.sends.single.$3, kCtDiscPort);
      expect(first.closed, isTrue);
      await source.stop();
    });

    test('one probe per NIC; a refused socket costs its own NIC only',
        () async {
      final opened = <String>[];
      await sendCtProbe(
        [lo0('lo0'), lo0('lo0'), lo0('eth1')],
        openSocket: (nic) async {
          if (nic.interfaceName == 'lo0') {
            throw const SocketException('no route');
          }
          opened.add(nic.interfaceName);
          return _ProbeSocket();
        },
      );

      expect(opened, ['eth1']);
    });
  });

  test('virtual NIC duplicate does not flap host while physical sighting is live',
      () async {
    var clock = DateTime(2026, 12, 25, 11, 0, 0);
    final fakeSocket = _ScriptedDatagramSocket();
    final source = CtDiscDiscoverySource(
      includeVirtualNics: true,
      now: () => clock,
      nicEnumerator: ({bool includeVirtual = false}) async => [
        NicEndpoint(
          interfaceName: 'eth0',
          address: InternetAddress('192.168.1.10'),
          nicClass: NicClass.physical,
        ),
        NicEndpoint(
          interfaceName: 'wg0',
          address: InternetAddress('10.8.0.2'),
          nicClass: NicClass.virtualOrVpn,
        ),
      ],
      socketFactory: (names) async => fakeSocket,
      probeSender: (_, __) async {},
    );
    final received = <DiscoveryCandidate>[];
    final sub = source.candidates.listen(received.add);
    await source.start();

    // 1) Physical sighting arrives first.
    fakeSocket.deliver(
      Datagram(
        Uint8List.fromList(utf8.encode(_announce)),
        InternetAddress('192.168.1.42'),
        kCtDiscPort,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(received, hasLength(1));
    expect(received.last.host, '192.168.1.42');
    expect(received.last.candidateId, 'ctdisc:84C102@eth0');

    // 2) Virtual/VPN duplicate 5s later (within 30s TTL) is suppressed.
    clock = clock.add(const Duration(seconds: 5));
    const vpnAnnounce = '{"type":"ct-announce","product":"NE301",'
        '"mac":"aa:bb:cc:84:c1:02","ip":"10.8.0.42","port":80}';
    fakeSocket.deliver(
      Datagram(
        Uint8List.fromList(utf8.encode(vpnAnnounce)),
        InternetAddress('10.8.0.42'),
        kCtDiscPort,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(received, hasLength(1));

    // 3) Once the physical sighting ages past kCtDiscChannelTimeout, virtual takes over.
    clock = clock.add(kCtDiscChannelTimeout + const Duration(seconds: 1));
    fakeSocket.deliver(
      Datagram(
        Uint8List.fromList(utf8.encode(vpnAnnounce)),
        InternetAddress('10.8.0.42'),
        kCtDiscPort,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(received, hasLength(2));
    expect(received.last.host, '10.8.0.42');
    expect(received.last.candidateId, 'ctdisc:84C102@wg0');

    await source.stop();
    await sub.cancel();
  });

  // The composite names a failed start by this channel, so the scan page
  // can tell the user which channel is not scanning.
  test('CT-Disc source declares the CT-Disc channel', () {
    expect(CtDiscDiscoverySource().channel, DiscoveryChannel.ctDisc);
  });

  group('ct-set-network (v1.2.0 §3.4)', () {
    test('serializes static IP request with all fields matching wire spec', () {
      const request = CtSetNetworkRequest(
        serialNumber: 'CT503-2026-00001',
        macAddress: 'AA:BB:CC:DD:EE:FF',
        mode: CtNetworkMode.staticIp,
        ipAddress: '192.168.10.50',
        subnetMask: '255.255.255.0',
        gateway: '192.168.10.1',
        dns1: '8.8.8.8',
        dns2: '1.1.1.1',
      );
      expect(request.validate(), isEmpty);
      expect(
        jsonDecode(utf8.decode(request.encodePayload())),
        {
          'type': 'ct-set-network',
          'sn': 'CT503-2026-00001',
          'mac': 'aa:bb:cc:dd:ee:ff',
          'interface': 'eth0',
          'mode': 'static',
          'ip_address': '192.168.10.50',
          'subnet_mask': '255.255.255.0',
          'gateway': '192.168.10.1',
          'dns1': '8.8.8.8',
          'dns2': '1.1.1.1',
        },
      );
    });

    test('serializes DHCP request without static IP fields', () {
      const request = CtSetNetworkRequest(
        serialNumber: 'CT503-2026-00001',
        macAddress: 'aa:bb:cc:dd:ee:ff',
        mode: CtNetworkMode.dhcp,
        ipAddress: '192.168.10.50',
        subnetMask: '255.255.255.0',
      );
      expect(request.validate(), isEmpty);
      expect(
        jsonDecode(utf8.decode(request.encodePayload())),
        {
          'type': 'ct-set-network',
          'sn': 'CT503-2026-00001',
          'mac': 'aa:bb:cc:dd:ee:ff',
          'interface': 'eth0',
          'mode': 'dhcp',
        },
      );
    });

    test('validates target identity, MAC, interface, IPv4, and subnet mask', () {
      expect(
        const CtSetNetworkRequest(mode: CtNetworkMode.dhcp).validate(),
        contains(
          const CtSetNetworkProblem(
            CtSetNetworkField.target,
            CtSetNetworkErrorCode.required,
          ),
        ),
      );
      expect(
        const CtSetNetworkRequest(
          macAddress: 'bad-mac',
          interfaceName: 'eth 0',
          mode: CtNetworkMode.staticIp,
          ipAddress: '999.1.1.1',
          subnetMask: '255.0.255.0',
          gateway: '0.0.0.0',
          dns1: 'not-an-ip',
          dns2: '255.255.255.255',
        ).validate(),
        containsAll([
          const CtSetNetworkProblem(
            CtSetNetworkField.macAddress,
            CtSetNetworkErrorCode.invalidFormat,
          ),
          const CtSetNetworkProblem(
            CtSetNetworkField.interfaceName,
            CtSetNetworkErrorCode.invalidFormat,
          ),
          const CtSetNetworkProblem(
            CtSetNetworkField.ipAddress,
            CtSetNetworkErrorCode.invalidFormat,
          ),
          const CtSetNetworkProblem(
            CtSetNetworkField.subnetMask,
            CtSetNetworkErrorCode.invalidFormat,
          ),
          const CtSetNetworkProblem(
            CtSetNetworkField.gateway,
            CtSetNetworkErrorCode.invalidFormat,
          ),
          const CtSetNetworkProblem(
            CtSetNetworkField.dns1,
            CtSetNetworkErrorCode.invalidFormat,
          ),
          const CtSetNetworkProblem(
            CtSetNetworkField.dns2,
            CtSetNetworkErrorCode.invalidFormat,
          ),
        ]),
      );
      expect(
        const CtSetNetworkRequest(
          serialNumber: 'CT503-001',
          mode: CtNetworkMode.staticIp,
        ).validate(),
        containsAll([
          const CtSetNetworkProblem(
            CtSetNetworkField.ipAddress,
            CtSetNetworkErrorCode.required,
          ),
          const CtSetNetworkProblem(
            CtSetNetworkField.subnetMask,
            CtSetNetworkErrorCode.required,
          ),
        ]),
      );
      expect(
        () => const CtSetNetworkRequest(mode: CtNetworkMode.dhcp)
            .encodePayload(),
        throwsA(isA<CtSetNetworkException>()),
      );
    });

    test('sendCtSetNetwork sends one datagram per unique NIC via throwaway socket',
        () async {
      final sockets = <_ProbeSocket>[];
      final nics = [
        NicEndpoint(
          interfaceName: 'eth0',
          address: InternetAddress('192.168.1.10'),
          nicClass: NicClass.physical,
        ),
        NicEndpoint(
          interfaceName: 'eth0', // duplicate interface name skipped
          address: InternetAddress('192.168.1.11'),
          nicClass: NicClass.physical,
        ),
        NicEndpoint(
          interfaceName: 'eth1',
          address: InternetAddress('10.0.0.10'),
          nicClass: NicClass.physical,
        ),
      ];
      const request = CtSetNetworkRequest(
        serialNumber: 'CT503-001',
        macAddress: 'aa:bb:cc:dd:ee:ff',
        mode: CtNetworkMode.dhcp,
      );

      final count = await sendCtSetNetwork(
        request,
        nics,
        openSocket: (nic) async {
          if (nic.interfaceName == 'eth0') {
            throw const SocketException('egress refused');
          }
          final sock = _ProbeSocket();
          sockets.add(sock);
          return sock;
        },
      );

      expect(count, 1);
      expect(sockets, hasLength(1));
      final sock = sockets.single;
      expect(sock.closed, isTrue);
      expect(
        sock.options.single.option,
        ipMulticastIfFor(Platform.operatingSystem),
      );
      expect(sock.sends.single.$2.address, kCtDiscMulticastGroup);
      expect(sock.sends.single.$3, kCtDiscPort);
      expect(
        jsonDecode(utf8.decode(sock.sends.single.$1)),
        request.toJson(),
      );
    });

    test('sendCtSetNetwork throws SocketException when no NIC can send',
        () async {
      const request = CtSetNetworkRequest(
        macAddress: 'aa:bb:cc:dd:ee:ff',
        mode: CtNetworkMode.dhcp,
      );
      await expectLater(
        sendCtSetNetwork(request, const []),
        throwsA(isA<SocketException>()),
      );
    });

    test('CtDiscDiscoverySource.sendSetNetwork sends and triggers follow-up probe',
        () async {
      final listener = _CountingCloseSocket(
        await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0),
        () {},
      );
      final probeSockets = <_ProbeSocket>[];
      final source = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async => [
          NicEndpoint(
            interfaceName: 'eth0',
            address: InternetAddress.loopbackIPv4,
            nicClass: NicClass.physical,
          ),
        ],
        socketFactory: (_) async => listener,
        probeSocketOpener: (_) async {
          final sock = _ProbeSocket();
          probeSockets.add(sock);
          return sock;
        },
      );
      await source.start();
      // Start fires one ct-probe.
      expect(probeSockets, hasLength(1));

      const request = CtSetNetworkRequest(
        serialNumber: 'CT503-001',
        macAddress: 'aa:bb:cc:dd:ee:ff',
        mode: CtNetworkMode.staticIp,
        ipAddress: '192.168.1.50',
        subnetMask: '255.255.255.0',
      );
      final sent = await source.sendSetNetwork(request);
      expect(sent, 1);
      // Listener socket must never carry outbound sends.
      expect(listener.sends, 0);
      // Socket 1: start probe; Socket 2: ct-set-network; Socket 3: follow-up probe.
      expect(probeSockets, hasLength(3));
      expect(
        jsonDecode(utf8.decode(probeSockets[1].sends.single.$1)),
        request.toJson(),
      );
      expect(
        utf8.decode(probeSockets[2].sends.single.$1),
        kCtProbePayload,
      );

      await source.stop();
    });
  });

  group('macOS Local Network recovery, reconciliation, and socket resilience', () {
    test(
        'records per-NIC joinErrors, still sends default-route probe when join fails, and recovers on periodic reconciliation tick',
        () async {
      final fakeSocket = _ScriptedDatagramSocket();
      var allowJoin = false;
      final defaultRouteProbes = <_ProbeSocket>[];
      final nicProbes = <(String, _ProbeSocket)>[];
      var stateChanges = 0;

      final source = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async => [
          NicEndpoint(
            interfaceName: 'en0',
            address: InternetAddress('192.168.1.20'),
            nicClass: NicClass.physical,
          ),
        ],
        socketFactory: (_) async => fakeSocket,
        multicastJoiner: (socket, group, endpoint) {
          if (!allowJoin) {
            throw const SocketException(
              'No route to host',
              osError: OSError('No route to host', 65),
            );
          }
        },
        probeSocketOpener: (nic) async {
          final sock = _ProbeSocket();
          nicProbes.add((nic.interfaceName, sock));
          return sock;
        },
        defaultRouteProbeSocketOpener: () async {
          final sock = _ProbeSocket();
          defaultRouteProbes.add(sock);
          return sock;
        },
        reconcileInterval: const Duration(milliseconds: 25),
        onStateChanged: () => stateChanges++,
      );

      await source.start();

      // Initial join failed -> joinErrors populated, joinedNics empty, state
      // notified, and a throwaway default-route ct-probe was still sent to
      // trigger the macOS Local Network Privacy dialog.
      expect(source.joinedNics, isEmpty);
      expect(source.joinErrors.keys, ['en0']);
      expect(source.joinErrors['en0'], isA<SocketException>());
      expect(stateChanges, greaterThanOrEqualTo(1));
      expect(defaultRouteProbes, hasLength(1));
      expect(defaultRouteProbes.single.closed, isTrue);
      expect(
        utf8.decode(defaultRouteProbes.single.sends.single.$1),
        kCtProbePayload,
      );
      expect(
        defaultRouteProbes.single.sends.single.$2.address,
        kCtDiscMulticastGroup,
      );
      expect(defaultRouteProbes.single.sends.single.$3, kCtDiscPort);
      expect(nicProbes, isEmpty);

      // Simulate user clicking "Allow" on the macOS Local Network dialog.
      final changesBeforeAllow = stateChanges;
      allowJoin = true;

      // Wait for periodic reconciliation tick to join en0 automatically.
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (source.joinedNics.isEmpty && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(source.joinedNics.map((e) => e.interfaceName), ['en0']);
      expect(source.joinErrors, isEmpty);
      expect(stateChanges, greaterThan(changesBeforeAllow));
      expect(nicProbes.map((entry) => entry.$1), ['en0']);
      expect(nicProbes.single.$2.closed, isTrue);

      await source.stop();
    });

    test('swallows default-route probe failure without crashing start', () async {
      final fakeSocket = _ScriptedDatagramSocket();
      final source = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async => [
          NicEndpoint(
            interfaceName: 'en0',
            address: InternetAddress('192.168.1.20'),
            nicClass: NicClass.physical,
          ),
        ],
        socketFactory: (_) async => fakeSocket,
        multicastJoiner: (_, __, ___) {
          throw const SocketException('EPERM');
        },
        defaultRouteProbeSocketOpener: () async {
          throw const SocketException('EHOSTUNREACH');
        },
        reconcileInterval: Duration.zero,
      );

      await source.start();
      expect(source.joinedNics, isEmpty);
      expect(source.joinErrors.keys, ['en0']);
      await source.stop();
    });

    test('reconciliation hot-plugs new USB-Ethernet NIC and prunes vanished NICs',
        () async {
      final fakeSocket = _ScriptedDatagramSocket();
      var currentNics = <NicEndpoint>[
        NicEndpoint(
          interfaceName: 'en0',
          address: InternetAddress('192.168.1.20'),
          nicClass: NicClass.physical,
        ),
        NicEndpoint(
          interfaceName: 'en4',
          address: InternetAddress('10.0.0.2'),
          nicClass: NicClass.physical,
        ),
      ];
      final joinedHistory = <String>[];
      final probedHistory = <String>[];
      var stateChanges = 0;

      final source = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async => currentNics,
        socketFactory: (_) async => fakeSocket,
        multicastJoiner: (_, __, endpoint) {
          if (endpoint.interfaceName == 'en4') {
            throw const SocketException('en4 refused');
          }
          joinedHistory.add(endpoint.label);
        },
        probeSender: (_, nics) async {
          probedHistory.addAll(nics.map((e) => e.label));
        },
        reconcileInterval: Duration.zero,
        onStateChanged: () => stateChanges++,
      );

      await source.start();
      expect(source.joinedNics.map((e) => e.label), ['en0 (192.168.1.20)']);
      expect(source.joinErrors.keys, ['en4']);

      // Plug in USB-C Ethernet with link-local 169.254.x.x; unplug en4.
      currentNics = [
        NicEndpoint(
          interfaceName: 'en0',
          address: InternetAddress('192.168.1.20'),
          nicClass: NicClass.physical,
        ),
        NicEndpoint(
          interfaceName: 'en7',
          address: InternetAddress('169.254.55.12'),
          nicClass: NicClass.physical,
        ),
      ];
      final changesBefore = stateChanges;
      await source.reconcileNics();

      expect(
        source.joinedNics.map((e) => e.label),
        ['en0 (192.168.1.20)', 'en7 (169.254.55.12)'],
      );
      expect(source.joinErrors, isEmpty);
      expect(joinedHistory, ['en0 (192.168.1.20)', 'en7 (169.254.55.12)']);
      expect(probedHistory, ['en0 (192.168.1.20)', 'en7 (169.254.55.12)']);
      expect(stateChanges, greaterThan(changesBefore));

      // Unplug en7 -> pruned cleanly from joinedNics.
      currentNics = [
        NicEndpoint(
          interfaceName: 'en0',
          address: InternetAddress('192.168.1.20'),
          nicClass: NicClass.physical,
        ),
      ];
      await source.reconcileNics();
      expect(source.joinedNics.map((e) => e.label), ['en0 (192.168.1.20)']);

      await source.stop();
    });

    test('drains a multi-datagram burst on a single RawSocketEvent.read', () async {
      final fakeSocket = _ScriptedDatagramSocket();
      final source = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async => [
          NicEndpoint(
            interfaceName: 'en7',
            address: InternetAddress('169.254.10.1'),
            nicClass: NicClass.physical,
          ),
        ],
        socketFactory: (_) async => fakeSocket,
        probeSender: (_, __) async {},
        reconcileInterval: Duration.zero,
      );
      final received = <DiscoveryCandidate>[];
      final sub = source.candidates.listen(received.add);
      await source.start();

      fakeSocket.deliverBurst([
        Datagram(
          Uint8List.fromList(
            utf8.encode(
              '{"type":"ct-announce","product":"NE503",'
              '"mac":"aa:bb:cc:11:22:33","ip":"169.254.10.50","port":8080}',
            ),
          ),
          InternetAddress('169.254.10.50'),
          kCtDiscPort,
        ),
        Datagram(
          Uint8List.fromList(
            utf8.encode(
              '{"type":"ct-announce","product":"NE503",'
              '"mac":"aa:bb:cc:44:55:66","ip":"169.254.10.51","port":8080}',
            ),
          ),
          InternetAddress('169.254.10.51'),
          kCtDiscPort,
        ),
        Datagram(
          Uint8List.fromList(
            utf8.encode(
              '{"type":"ct-announce","product":"NE503",'
              '"mac":"aa:bb:cc:77:88:99","ip":"169.254.10.52","port":8080}',
            ),
          ),
          InternetAddress('169.254.10.52'),
          kCtDiscPort,
        ),
      ]);
      await Future<void>.delayed(Duration.zero);

      expect(
        received.map((c) => c.macSuffix).toList(),
        ['112233', '445566', '778899'],
      );
      await source.stop();
      await sub.cancel();
    });

    test('resets socket on async error/close and re-binds on reconciliation or start',
        () async {
      final sockets = <_ScriptedDatagramSocket>[];
      var stateChanges = 0;
      final source = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async => [
          NicEndpoint(
            interfaceName: 'en0',
            address: InternetAddress('192.168.1.20'),
            nicClass: NicClass.physical,
          ),
        ],
        socketFactory: (_) async {
          final sock = _ScriptedDatagramSocket();
          sockets.add(sock);
          return sock;
        },
        probeSender: (_, __) async {},
        reconcileInterval: Duration.zero,
        onStateChanged: () => stateChanges++,
      );

      final received = <DiscoveryCandidate>[];
      final sub = source.candidates.listen(received.add);
      await source.start();
      expect(sockets, hasLength(1));
      expect(source.joinedNics, hasLength(1));
      expect(source.lastSocketError, isNull);

      // 1) Simulate async OS socket error -> socket is reset, error recorded.
      final changesBeforeErr = stateChanges;
      sockets.last.emitError(const SocketException('network reset'));
      await Future<void>.delayed(Duration.zero);

      expect(source.joinedNics, isEmpty);
      expect(source.lastSocketError, isA<SocketException>());
      expect(stateChanges, greaterThan(changesBeforeErr));
      expect(sockets.first.closed, isTrue);

      // 2) Reconciliation tick cleanly re-binds a fresh socket.
      await source.reconcileNics();
      expect(sockets, hasLength(2));
      expect(source.joinedNics.map((e) => e.interfaceName), ['en0']);
      expect(source.lastSocketError, isNull);

      // 3) Simulate RawSocketEvent.closed -> start() is no longer wedged and re-binds.
      sockets.last.emitClosed();
      await Future<void>.delayed(Duration.zero);
      expect(source.joinedNics, isEmpty);
      expect(source.lastSocketError, isA<SocketException>());

      await source.start();
      expect(sockets, hasLength(3));
      expect(source.joinedNics.map((e) => e.interfaceName), ['en0']);
      expect(source.lastSocketError, isNull);

      // Fresh socket delivers announcements cleanly.
      sockets.last.deliver(
        Datagram(
          Uint8List.fromList(utf8.encode(_announce)),
          InternetAddress('192.168.1.42'),
          kCtDiscPort,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(received, hasLength(1));
      expect(received.single.macSuffix, '84C102');

      await source.stop();
      await sub.cancel();
    });

    test('stop while reconciliation is in flight leaves no stale joinedNics',
        () async {
      final gate = Completer<void>();
      var callCount = 0;
      final fakeSocket = _ScriptedDatagramSocket();
      final source = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async {
          callCount++;
          if (callCount == 2) await gate.future;
          return [
            NicEndpoint(
              interfaceName: 'en0',
              address: InternetAddress('192.168.1.20'),
              nicClass: NicClass.physical,
            ),
          ];
        },
        socketFactory: (_) async => fakeSocket,
        probeSender: (_, __) async {},
        reconcileInterval: Duration.zero,
      );

      await source.start();
      final reconcileFuture = source.reconcileNics();
      await Future<void>.delayed(Duration.zero);

      await source.stop();
      gate.complete();
      await reconcileFuture;

      expect(source.joinedNics, isEmpty);
      expect(source.joinErrors, isEmpty);
    });
  });
}

/// RawDatagramSocket wrapper counting close() and send() calls: proves a
/// rebind released the previous socket instead of leaking it, and that
/// nothing was ever sent through the listener. Only the members
/// CtDiscDiscoverySource touches on the factory path are forwarded; the
/// rest stay on noSuchMethod.
final class _CountingCloseSocket implements RawDatagramSocket {
  _CountingCloseSocket(this._inner, this.onClose);

  final RawDatagramSocket _inner;
  final void Function() onClose;
  bool _closed = false;

  /// Datagrams sent through this socket; a listener must stay at zero.
  int sends = 0;

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    onClose();
    _inner.close();
  }

  @override
  StreamSubscription<RawSocketEvent> listen(
    void Function(RawSocketEvent)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) =>
      _inner.listen(
        onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      );

  @override
  Datagram? receive() => _inner.receive();

  @override
  int send(List<int> buffer, InternetAddress address, int port) {
    sends++;
    return _inner.send(buffer, address, port);
  }

  @override
  void setRawOption(RawSocketOption option) => _inner.setRawOption(option);

  // Declared (not inherited) so unforwarded interface members stay legal;
  // anything reaching here is a source change worth failing on.
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Stand-in for the throwaway socket a probe leaves through: records the
/// egress option and the datagram instead of touching the network.
final class _ProbeSocket implements RawDatagramSocket {
  final options = <RawSocketOption>[];
  final sends = <(Uint8List, InternetAddress, int)>[];
  bool closed = false;

  @override
  void close() => closed = true;

  @override
  int send(List<int> buffer, InternetAddress address, int port) {
    sends.add((Uint8List.fromList(buffer), address, port));
    return buffer.length;
  }

  @override
  void setRawOption(RawSocketOption option) => options.add(option);

  // Declared (not inherited) so unforwarded interface members stay legal.
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Scripted socket that delivers synthetic Datagrams from distinct source IPs.
final class _ScriptedDatagramSocket implements RawDatagramSocket {
  final _events = StreamController<RawSocketEvent>.broadcast();
  final _queue = <Datagram>[];
  bool closed = false;

  void deliver(Datagram datagram) {
    _queue.add(datagram);
    _events.add(RawSocketEvent.read);
  }

  void deliverBurst(List<Datagram> datagrams) {
    _queue.addAll(datagrams);
    _events.add(RawSocketEvent.read);
  }

  void emitError(Object error) {
    if (!_events.isClosed) _events.addError(error);
  }

  void emitClosed() {
    if (!_events.isClosed) _events.add(RawSocketEvent.closed);
  }

  @override
  StreamSubscription<RawSocketEvent> listen(
    void Function(RawSocketEvent)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) =>
      _events.stream.listen(
        onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      );

  @override
  Datagram? receive() => _queue.isEmpty ? null : _queue.removeAt(0);

  @override
  void close() {
    closed = true;
    if (!_events.isClosed) _events.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
