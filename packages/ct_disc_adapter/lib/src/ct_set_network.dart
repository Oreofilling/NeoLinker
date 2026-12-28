/// CT-Disc cross-subnet network configuration (`ct-set-network`, CT-Disc v1.2.0 §3.4).
///
/// Sent via UDP multicast to `239.255.255.250:19850` so devices on another L3
/// subnet on the same L2 segment receive the command, apply DHCP or static IPv4
/// settings, and re-announce with their updated address.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'ct_disc_source.dart';
import 'nic_classifier.dart';

/// Message type for network configuration datagrams.
const String kCtSetNetworkType = 'ct-set-network';

/// Maximum CT-Disc UDP datagram size in bytes (CT-Disc v1.2.0 §2.1).
const int kCtDiscMaxPacketSize = 1024;

/// Default device Ethernet interface name when omitted (neoruntime defaults to eth0).
const String kDefaultCtNetworkInterface = 'eth0';

/// Network addressing mode for [CtSetNetworkRequest].
enum CtNetworkMode {
  dhcp('dhcp'),
  staticIp('static');

  const CtNetworkMode(this.wireName);

  final String wireName;
}

/// Fields reported by [CtSetNetworkRequest.validate].
enum CtSetNetworkField {
  target,
  macAddress,
  interfaceName,
  ipAddress,
  subnetMask,
  gateway,
  dns1,
  dns2,
  payload,
}

/// Validation failure reason for [CtSetNetworkProblem].
enum CtSetNetworkErrorCode {
  required,
  invalidFormat,
  tooLong,
}

/// One validation issue on a [CtSetNetworkRequest].
final class CtSetNetworkProblem {
  const CtSetNetworkProblem(this.field, this.code);

  final CtSetNetworkField field;
  final CtSetNetworkErrorCode code;

  @override
  bool operator ==(Object other) =>
      other is CtSetNetworkProblem &&
      other.field == field &&
      other.code == code;

  @override
  int get hashCode => Object.hash(field, code);

  @override
  String toString() => '${field.name}:${code.name}';
}

/// Raised when encoding or sending an invalid [CtSetNetworkRequest].
final class CtSetNetworkException implements Exception {
  const CtSetNetworkException(
    this.message, {
    this.problems = const <CtSetNetworkProblem>[],
  });

  final String message;
  final List<CtSetNetworkProblem> problems;

  @override
  String toString() => 'CtSetNetworkException($message)';
}

final RegExp _macPattern = RegExp(
  r'^[0-9a-fA-F]{2}(:[0-9a-fA-F]{2}){5}$',
);

final RegExp _ifacePattern = RegExp(r'^[A-Za-z0-9_.-]{1,15}$');

final RegExp _ipv4Pattern = RegExp(
  r'^(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}$',
);

/// Checks that [value] is a dotted-quad IPv4 host/gateway/DNS address
/// (excluding `0.0.0.0` and `255.255.255.255`).
bool isValidCtIpv4Address(String value) {
  if (!_ipv4Pattern.hasMatch(value)) return false;
  return value != '0.0.0.0' && value != '255.255.255.255';
}

/// Checks that [value] is a contiguous IPv4 subnet mask (prefix length `/1`..`/31`).
bool isValidCtSubnetMask(String value) {
  if (!_ipv4Pattern.hasMatch(value)) return false;
  final parts = value.split('.').map(int.parse).toList(growable: false);
  final mask =
      (parts[0] << 24) | (parts[1] << 16) | (parts[2] << 8) | parts[3];
  if (mask == 0 || mask == 0xFFFFFFFF) return false;
  final inverted = (~mask) & 0xFFFFFFFF;
  return ((inverted + 1) & inverted) == 0;
}

/// Wire payload model for CT-Disc `ct-set-network` (v1.2.0 §3.4).
///
/// Mirrors `discovery.SetNetwork` in `camthink-ai/neoruntime`:
/// `type`, `sn`, `mac`, `interface`, `mode`, `ip_address`, `subnet_mask`,
/// `gateway`, `dns1`, `dns2`. When `mac` is supplied, firmware matches it
/// authoritatively without falling back to `sn`.
final class CtSetNetworkRequest {
  const CtSetNetworkRequest({
    this.serialNumber,
    this.macAddress,
    this.interfaceName = kDefaultCtNetworkInterface,
    required this.mode,
    this.ipAddress,
    this.subnetMask,
    this.gateway,
    this.dns1,
    this.dns2,
  });

  final String? serialNumber;
  final String? macAddress;
  final String interfaceName;
  final CtNetworkMode mode;
  final String? ipAddress;
  final String? subnetMask;
  final String? gateway;
  final String? dns1;
  final String? dns2;

  /// Validates target identity, interface name, IPv4 fields, and packet size.
  List<CtSetNetworkProblem> validate() {
    final problems = <CtSetNetworkProblem>[];
    final sn = serialNumber?.trim() ?? '';
    final mac = macAddress?.trim() ?? '';
    final iface = interfaceName.trim();

    if (sn.isEmpty && mac.isEmpty) {
      problems.add(
        const CtSetNetworkProblem(
          CtSetNetworkField.target,
          CtSetNetworkErrorCode.required,
        ),
      );
    }
    if (sn.contains('\u0000')) {
      problems.add(
        const CtSetNetworkProblem(
          CtSetNetworkField.target,
          CtSetNetworkErrorCode.invalidFormat,
        ),
      );
    }
    if (mac.isNotEmpty && !_macPattern.hasMatch(mac)) {
      problems.add(
        const CtSetNetworkProblem(
          CtSetNetworkField.macAddress,
          CtSetNetworkErrorCode.invalidFormat,
        ),
      );
    }
    if (iface.isEmpty) {
      problems.add(
        const CtSetNetworkProblem(
          CtSetNetworkField.interfaceName,
          CtSetNetworkErrorCode.required,
        ),
      );
    } else if (!_ifacePattern.hasMatch(iface)) {
      problems.add(
        const CtSetNetworkProblem(
          CtSetNetworkField.interfaceName,
          CtSetNetworkErrorCode.invalidFormat,
        ),
      );
    }

    if (mode == CtNetworkMode.staticIp) {
      final ip = ipAddress?.trim() ?? '';
      final mask = subnetMask?.trim() ?? '';
      final gw = gateway?.trim() ?? '';
      final d1 = dns1?.trim() ?? '';
      final d2 = dns2?.trim() ?? '';

      if (ip.isEmpty) {
        problems.add(
          const CtSetNetworkProblem(
            CtSetNetworkField.ipAddress,
            CtSetNetworkErrorCode.required,
          ),
        );
      } else if (!isValidCtIpv4Address(ip)) {
        problems.add(
          const CtSetNetworkProblem(
            CtSetNetworkField.ipAddress,
            CtSetNetworkErrorCode.invalidFormat,
          ),
        );
      }

      if (mask.isEmpty) {
        problems.add(
          const CtSetNetworkProblem(
            CtSetNetworkField.subnetMask,
            CtSetNetworkErrorCode.required,
          ),
        );
      } else if (!isValidCtSubnetMask(mask)) {
        problems.add(
          const CtSetNetworkProblem(
            CtSetNetworkField.subnetMask,
            CtSetNetworkErrorCode.invalidFormat,
          ),
        );
      }

      if (gw.isNotEmpty && !isValidCtIpv4Address(gw)) {
        problems.add(
          const CtSetNetworkProblem(
            CtSetNetworkField.gateway,
            CtSetNetworkErrorCode.invalidFormat,
          ),
        );
      }
      if (d1.isNotEmpty && !isValidCtIpv4Address(d1)) {
        problems.add(
          const CtSetNetworkProblem(
            CtSetNetworkField.dns1,
            CtSetNetworkErrorCode.invalidFormat,
          ),
        );
      }
      if (d2.isNotEmpty && !isValidCtIpv4Address(d2)) {
        problems.add(
          const CtSetNetworkProblem(
            CtSetNetworkField.dns2,
            CtSetNetworkErrorCode.invalidFormat,
          ),
        );
      }
    }

    if (problems.isEmpty) {
      final bytes = utf8.encode(jsonEncode(toJson()));
      if (bytes.length > kCtDiscMaxPacketSize) {
        problems.add(
          const CtSetNetworkProblem(
            CtSetNetworkField.payload,
            CtSetNetworkErrorCode.tooLong,
          ),
        );
      }
    }
    return problems;
  }

  /// Wire JSON map matching CT-Disc v1.2.0 §3.4.
  Map<String, Object?> toJson() {
    final sn = serialNumber?.trim() ?? '';
    final mac = macAddress?.trim() ?? '';
    final iface = interfaceName.trim().isEmpty
        ? kDefaultCtNetworkInterface
        : interfaceName.trim();
    final map = <String, Object?>{
      'type': kCtSetNetworkType,
      if (sn.isNotEmpty) 'sn': sn,
      if (mac.isNotEmpty) 'mac': mac.toLowerCase(),
      'interface': iface,
      'mode': mode.wireName,
    };
    if (mode == CtNetworkMode.staticIp) {
      final ip = ipAddress?.trim() ?? '';
      final mask = subnetMask?.trim() ?? '';
      final gw = gateway?.trim() ?? '';
      final d1 = dns1?.trim() ?? '';
      final d2 = dns2?.trim() ?? '';
      map['ip_address'] = ip;
      map['subnet_mask'] = mask;
      if (gw.isNotEmpty) map['gateway'] = gw;
      if (d1.isNotEmpty) map['dns1'] = d1;
      if (d2.isNotEmpty) map['dns2'] = d2;
    }
    return map;
  }

  /// Validates and encodes the request to UTF-8 JSON bytes.
  Uint8List encodePayload() {
    final problems = validate();
    if (problems.isNotEmpty) {
      throw CtSetNetworkException(
        'Invalid ct-set-network request: ${problems.join(', ')}',
        problems: problems,
      );
    }
    return Uint8List.fromList(utf8.encode(jsonEncode(toJson())));
  }
}

/// Sends one `ct-set-network` multicast datagram per unique NIC in [interfaces],
/// pinning `IP_MULTICAST_IF` through a dedicated throwaway socket per interface
/// (mirroring [sendCtProbe]) so L2 multicast reaches cross-subnet devices without
/// risking the listener socket.
///
/// Returns the number of interfaces on which the datagram was sent. Throws
/// [CtSetNetworkException] on validation failure or [SocketException] if no
/// interface could send the datagram.
Future<int> sendCtSetNetwork(
  CtSetNetworkRequest request,
  List<NicEndpoint> interfaces, {
  CtProbeSocketOpener openSocket = openCtProbeSocket,
}) async {
  final payload = request.encodePayload();
  if (interfaces.isEmpty) {
    throw const SocketException(
      'No eligible network interface available for ct-set-network multicast',
    );
  }
  final group = InternetAddress(kCtDiscMulticastGroup);
  final seenInterfaces = <String>{};
  var sentCount = 0;
  Object? lastError;
  for (final nic in interfaces) {
    if (!seenInterfaces.add(nic.interfaceName)) continue;
    RawDatagramSocket? socket;
    try {
      socket = await openSocket(nic);
      socket.setRawOption(
        RawSocketOption(
          kIpProtoIpLevel,
          ipMulticastIfFor(Platform.operatingSystem),
          Uint8List.fromList(nic.address.rawAddress.take(4).toList()),
        ),
      );
      final written = socket.send(payload, group, kCtDiscPort);
      if (written > 0) {
        sentCount++;
      }
    } catch (error) {
      lastError = error;
    } finally {
      socket?.close();
    }
  }
  if (sentCount == 0) {
    if (lastError is SocketException) throw lastError;
    throw SocketException(
      'Failed to send ct-set-network multicast on any interface'
      '${lastError != null ? ': $lastError' : ''}',
    );
  }
  return sentCount;
}
