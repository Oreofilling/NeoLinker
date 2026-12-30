/// NIC enumeration and classification for the CT-Disc channel
/// (product flow 5.3: record which interface an answer came from, and
/// deprioritize VPN / container / virtual adapters by default).
library;

import 'dart:io';

/// Coarse NIC class for join decisions and UI priority.
enum NicClass {
  /// Physical adapter (joined by default).
  physical,

  /// VPN / container / bridged virtual adapter (skipped by default;
  /// selectable explicitly in the NIC picker).
  virtualOrVpn,

  /// Loopback and link-local only (never joined).
  internal,
}

/// Name fragments that mark an adapter as virtual/VPN. Matched
/// case-insensitively against the OS interface name.
const List<String> kVirtualNicFragments = [
  'tun', // WireGuard/OpenVPN/macOS utun
  'tap', // OpenVPN TAP
  'vpn',
  'ppp',
  'vmware',
  'vmnet',
  'virtualbox',
  'veth',
  'docker',
  'vbr',
  'hyper-v',
  'vethernet', // Windows Hyper-V virtual switch
  'wsl',
  'loopback',
  'isatap',
  'teredo',
  'tailscale',
  'zerotier',
  'wireguard',
  'mullvad',
  'clash',
];

/// OS interface-name prefixes for macOS virtual/internal links and WireGuard
/// interfaces (e.g. `awdl0`, `llw0`, `anpi0`, `bridge0`, `ap1`, `wg0`,
/// `wg-mullvad`) matched without false-matching physical names like `Apple USB`.
final RegExp _virtualNicPrefix = RegExp(
  r'^(?:(?:awdl|llw|anpi|bridge|ap|wg)\d+|wg[-_])',
);

/// Classifies one interface name.
NicClass classifyNic(String name) {
  final lowered = name.toLowerCase();
  if (_virtualNicPrefix.hasMatch(lowered)) return NicClass.virtualOrVpn;
  for (final fragment in kVirtualNicFragments) {
    if (lowered.contains(fragment)) return NicClass.virtualOrVpn;
  }
  return NicClass.physical;
}

/// One joinable multicast endpoint: an IPv4 address on a named NIC.
final class NicEndpoint {
  const NicEndpoint({
    required this.interfaceName,
    required this.address,
    required this.nicClass,
  });

  final String interfaceName;
  final InternetAddress address;
  final NicClass nicClass;

  /// Display label for the NIC picker: name + address + class marker
  /// (acceptance 13.1 "user can see the sending interface and subnet").
  String get label => '$interfaceName (${address.address})';
}

/// Enumerates IPv4 NIC endpoints, excluding loopback unless asked.
///
/// [includeVirtual] adds VPN/container adapters — the NIC picker's
/// explicit override path; the default join set stays physical-only.
Future<List<NicEndpoint>> enumerateNicEndpoints({
  bool includeVirtual = false,
}) async {
  final interfaces = await NetworkInterface.list(
    type: InternetAddressType.IPv4,
    includeLoopback: false,
  );
  return nicEndpointsFromInterfaces(
    interfaces.map((nic) => (name: nic.name, addresses: nic.addresses)),
    includeVirtual: includeVirtual,
  );
}

/// Filters and orders raw `(name, addresses)` interface snapshots into
/// joinable [NicEndpoint]s.
///
/// Physical Ethernet adapters with a self-assigned link-local IPv4 address
/// (`169.254.x.x`, e.g. direct USB-C / Thunderbolt Ethernet without DHCP) are
/// included so cross-subnet L2 multicast discovery and `ct-set-network` work.
/// When a single interface carries both a non-link-local IPv4 address and a
/// `169.254.x.x` address, the non-link-local address is ordered ahead of the
/// link-local one so single-join-per-interface callers prefer the primary
/// subnet address while seamlessly falling back to `169.254.x.x` when it is
/// the interface's only IPv4 address.
List<NicEndpoint> nicEndpointsFromInterfaces(
  Iterable<({String name, List<InternetAddress> addresses})> interfaces, {
  bool includeVirtual = false,
}) {
  final endpoints = <NicEndpoint>[];
  for (final nic in interfaces) {
    final nicClass = classifyNic(nic.name);
    if (!includeVirtual && nicClass != NicClass.physical) continue;
    final primary = <InternetAddress>[];
    final linkLocal = <InternetAddress>[];
    for (final address in nic.addresses) {
      if (!isUsableNicAddress(address)) continue;
      if (isLinkLocalIpv4(address)) {
        linkLocal.add(address);
      } else {
        primary.add(address);
      }
    }
    for (final address in [...primary, ...linkLocal]) {
      endpoints.add(
        NicEndpoint(
          interfaceName: nic.name,
          address: address,
          nicClass: nicClass,
        ),
      );
    }
  }
  return endpoints;
}

/// Returns true when [address] is an IPv4 link-local / APIPA address
/// (`169.254.0.0/16`).
bool isLinkLocalIpv4(InternetAddress address) {
  if (address.type != InternetAddressType.IPv4) return false;
  final raw = address.rawAddress;
  return raw.length == 4 && raw[0] == 169 && raw[1] == 254;
}

/// Returns true when [address] is a usable unicast IPv4 host address for
/// CT-Disc multicast join and egress, including `169.254.x.x` link-local
/// addresses on direct Ethernet links without DHCP.
///
/// Rejects non-IPv4, unspecified (`0.0.0.0/8`), loopback (`127.0.0.0/8`),
/// multicast (`224.0.0.0/4`), and reserved/broadcast (`240.0.0.0/4`,
/// including `255.255.255.255`).
bool isUsableNicAddress(InternetAddress address) {
  if (address.type != InternetAddressType.IPv4) return false;
  final raw = address.rawAddress;
  if (raw.length != 4) return false;
  final first = raw[0];
  return first != 0 && first != 127 && first < 224;
}
