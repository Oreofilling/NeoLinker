// Shared discovery, GATT, and environment fakes for controller and page tests. This
// helper is imported as a normal library rather than discovered as a test.
library;

import 'dart:async';
import 'dart:io';

import 'package:ap_discovery_adapter/ap_discovery_adapter.dart';
import 'package:ble_universal/ble_universal.dart';
import 'package:ct_disc_adapter/ct_disc_adapter.dart';
import 'package:ct_prov_core/ct_prov_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:softap_transport/softap_transport.dart';

import 'package:desktop_app/services/environment_probe.dart';

/// Manually fed discovery source recording start/stop counts. Its broadcast stream
/// supports resubscription and closes without listeners, matching real sources.
final class FakeSource implements ChannelDiscoverySource {
  FakeSource({this.channel = DiscoveryChannel.ble});

  /// The channel this fake serves. Declared the way the real adapters do,
  /// so a start failure surfaces under that channel.
  @override
  final DiscoveryChannel channel;

  /// When set, start() records the attempt and throws this error (a radio
  /// that is off or missing); clear it to let the channel come up.
  Object? startError;

  final StreamController<DiscoveryCandidate> _controller =
      StreamController<DiscoveryCandidate>.broadcast();

  int startCount = 0;
  int stopCount = 0;

  @override
  Stream<DiscoveryCandidate> get candidates => _controller.stream;

  @override
  Future<void> start() async {
    startCount++;
    final error = startError;
    if (error != null) throw error;
  }

  @override
  Future<void> stop() async {
    stopCount++;
  }

  void emit(DiscoveryCandidate candidate) => _controller.add(candidate);

  Future<void> close() => _controller.close();
}

/// FakeSource with the ct-probe solicitation seam: records sendProbe
/// calls (every scan window re-fires the solicitation, CT-Disc v1.2.0
/// §3.3, while start() stays idempotent across windows).
final class ProbingFakeSource extends FakeSource
    implements ProbeCapableDiscoverySource {
  int probeCount = 0;

  @override
  Future<void> sendProbe() async {
    probeCount++;
  }
}

/// Fake firmware-side device: reassembles C2D frames and answers
/// device.info.get / communication.capabilities.get / config.set /
/// communication.scan / config.get; other ops answer UNSUPPORTED_OPERATION
/// (aligned with components/ct_prov_ble).
/// Capability sections the NE301 firmware sends today (every network
/// interface enabled). Unlike the documented 'ne301' shape: the Ethernet
/// node is configurable and declares static IP fields, HaLow is present
/// and not scannable, and the webhook node has no `header`. Only wifi
/// carries `scannable`, as on the device.
const List<Map<String, Object?>> kNe301FirmwareCapsSections =
    <Map<String, Object?>>[
      {
        'name': 'wifi',
        'kind': 'network',
        'configurable': true,
        'scannable': true,
        'fields': ['ssid', 'password', 'bssid'],
      },
      {
        'name': 'cellular',
        'kind': 'network',
        'configurable': true,
        'fields': ['apn', 'username', 'password', 'pin', 'auth', 'roaming'],
      },
      {
        'name': 'halow',
        'kind': 'network',
        'configurable': true,
        'fields': ['ssid', 'password', 'country'],
      },
      {
        'name': 'ethernet',
        'kind': 'network',
        'configurable': true,
        'fields': ['ip_mode', 'ip', 'gateway', 'netmask'],
      },
      {
        'name': 'comm',
        'kind': 'selector',
        'configurable': true,
        'fields': ['type'],
      },
      {
        'name': 'mqtt',
        'kind': 'service',
        'configurable': true,
        'fields': [
          'enable',
          'host',
          'port',
          'client_id',
          'username',
          'password',
          'tls',
          'topic',
          'qos',
        ],
      },
      {
        'name': 'webhook',
        'kind': 'service',
        'configurable': true,
        'fields': ['enable', 'url', 'secret'],
      },
    ];

final class FakeCtDevice implements CtGattChannel {
  FakeCtDevice({
    this.mtu = 23,
    this.rejectDeviceInfo = false,
    this.capsShape = 'ne101',
    this.model = 'NE101',
    this.capabilitySections,
    this.rejectConfigSet,
    this.supportsConfigGet = true,
    this.power = const ['battery'],
    this.storedConfig = const {},
    this.configGetGate,
  });

  /// When set, config.get delays its response until this completer completes.
  final Completer<void>? configGetGate;

  @override
  final int mtu;

  /// device.info.get always answers an error (capability failure path).
  final bool rejectDeviceInfo;

  /// Capability shape: 'ne101' (wifi/cellular/mqtt), 'ne301' (comm + wifi
  /// incl. bssid + cellular incl. roaming + readonly ethernet + mqtt +
  /// webhook incl. secret), 'halow' (comm + scannable halow with country +
  /// fieldless cellular, i.e. a preconfigured SIM), or 'ne301-firmware'
  /// (what the NE301 firmware sends today, see kNe301FirmwareCapsSections).
  final String capsShape;

  /// Device identity is independent of its capability shape, as on hardware.
  final String model;

  /// Optional advertised sections for a particular hardware/firmware profile.
  /// When omitted, [capsShape] keeps the existing test fixtures unchanged.
  final List<Map<String, Object?>>? capabilitySections;

  /// config.set answers this error code instead of storing (e.g.
  /// FIELD_NOT_SUPPORTED).
  final String? rejectConfigSet;

  /// false -> config.get answers UNSUPPORTED_OPERATION.
  final bool supportsConfigGet;

  /// Sections config.get answers on top of its default read-back, for the
  /// sections that read-back leaves out (the NE301 firmware, for one, stores
  /// its Ethernet settings). A section of the same name replaces the default.
  final Map<String, Map<String, Object?>> storedConfig;

  /// device.info power sources; containing 'poe' drives the ethernet badge.
  final List<String> power;

  /// Last config.set data received (payload arrives intact).
  Map<String, Object?>? lastConfigSet;

  /// Last communication.scan request data (section / cursor).
  Map<String, Object?>? lastScanRequest;

  @override
  Stream<int> get mtuChanges => const Stream.empty();

  final StreamController<List<int>> _d2c =
      StreamController<List<int>>.broadcast();

  @override
  Stream<List<int>> get d2cFrames => _d2c.stream;

  late final FragmentAssembler _assembler = FragmentAssembler(mtu: mtu);
  int _serverMessageId = 0;

  @override
  Future<void> writeC2d(List<int> frame) async {
    switch (_assembler.feed(frame)) {
      case Assembled(:final packet):
        _dispatch(packet.bytes);
      case FeedRejected():
        fail('fake device received a rejected fragment');
      case Assembling():
        break;
    }
  }

  void _dispatch(List<int> bytes) {
    final envelope = decodeEnvelope(bytes);
    if (envelope is! ProvRequest) return;
    final String responseJson;
    if (envelope.opName == ProvOp.deviceInfoGet.wireName) {
      if (rejectDeviceInfo) {
        responseJson = encodeResponse(
          id: envelope.id,
          op: '${ProvOp.deviceInfoGet.wireName}.result',
          ok: false,
          error: const ProvError(
            codeName: 'ERR_DEVICE_BUSY',
            message: 'device busy',
          ),
        );
      } else {
        responseJson = encodeResponse(
          id: envelope.id,
          op: '${ProvOp.deviceInfoGet.wireName}.result',
          ok: true,
          data: <String, Object?>{
            'device_name': '$model-AABBCC',
            'serial_number': 'NL24Q4001234',
            'model': model,
            'firmware': 'v0.3.2-dev',
            'power': power,
            'protocol_version': 1,
          },
        );
      }
    } else if (envelope.opName ==
        ProvOp.communicationCapabilitiesGet.wireName) {
      // §8 shapes: ne101 has no comm section, wifi without bssid, cellular
      // without roaming; ne301 carries both plus a readonly ethernet node;
      // halow carries a scannable halow node (country field) and a fieldless
      // cellular node (preconfigured SIM); 'ne301-firmware' is what the NE301
      // firmware sends today (kNe301FirmwareCapsSections).
      final ne301 = capsShape == 'ne301';
      final halow = capsShape == 'halow';
      final sections = capsShape == 'ne301-firmware'
          ? kNe301FirmwareCapsSections
          : ne301
          ? <Map<String, Object?>>[
              {
                'name': 'comm',
                'kind': 'selector',
                'configurable': true,
                'scannable': false,
                'fields': ['type'],
              },
              {
                'name': 'wifi',
                'kind': 'network',
                'configurable': true,
                'scannable': true,
                'fields': ['ssid', 'password', 'bssid'],
              },
              {
                'name': 'cellular',
                'kind': 'network',
                'configurable': true,
                'scannable': false,
                'fields': [
                  'apn',
                  'username',
                  'password',
                  'pin',
                  'auth',
                  'roaming',
                ],
              },
              {
                'name': 'ethernet',
                'kind': 'network',
                'configurable': false,
                'scannable': false,
                'fields': <String>[],
              },
              {
                'name': 'mqtt',
                'kind': 'service',
                'configurable': true,
                'scannable': false,
                'fields': [
                  'enable',
                  'host',
                  'port',
                  'client_id',
                  'username',
                  'password',
                  'tls',
                  'topic',
                  'qos',
                ],
              },
              {
                'name': 'webhook',
                'kind': 'service',
                'configurable': true,
                'scannable': false,
                'fields': ['enable', 'url', 'secret', 'header'],
              },
            ]
          : halow
          ? <Map<String, Object?>>[
              {
                'name': 'comm',
                'kind': 'selector',
                'configurable': true,
                'scannable': false,
                'fields': ['type'],
              },
              {
                'name': 'halow',
                'kind': 'network',
                'configurable': true,
                'scannable': true,
                'fields': ['ssid', 'password', 'country'],
              },
              {
                'name': 'cellular',
                'kind': 'network',
                'configurable': true,
                'scannable': false,
                'fields': <String>[],
              },
            ]
          : <Map<String, Object?>>[
              {
                'name': 'wifi',
                'kind': 'network',
                'configurable': true,
                'scannable': true,
                'fields': ['ssid', 'password'],
              },
              {
                'name': 'cellular',
                'kind': 'network',
                'configurable': true,
                'scannable': false,
                'fields': ['apn', 'username', 'password', 'pin', 'auth'],
              },
              {
                'name': 'mqtt',
                'kind': 'service',
                'configurable': true,
                'scannable': false,
                'fields': ['enable', 'host', 'port'],
              },
            ];
      responseJson = encodeResponse(
        id: envelope.id,
        op: '${ProvOp.communicationCapabilitiesGet.wireName}.result',
        ok: true,
        data: <String, Object?>{
          'sections': capabilitySections ?? sections,
          'current': {'network': null},
        },
      );
    } else if (envelope.opName == ProvOp.sessionClose.wireName) {
      // §11: answer ok, then the device drops the link.
      responseJson = encodeResponse(
        id: envelope.id,
        op: '${ProvOp.sessionClose.wireName}.result',
        ok: true,
      );
    } else if (envelope.opName == ProvOp.configSet.wireName) {
      lastConfigSet = Map<String, Object?>.from(envelope.data);
      if (rejectConfigSet case final code?) {
        responseJson = encodeResponse(
          id: envelope.id,
          op: '${ProvOp.configSet.wireName}.result',
          ok: false,
          error: ProvError(codeName: code, message: 'field not in fields'),
        );
      } else {
        responseJson = encodeResponse(
          id: envelope.id,
          op: '${ProvOp.configSet.wireName}.result',
          ok: true,
          data: <String, Object?>{
            'stored': envelope.data.keys.toList(),
            'apply': 'reconnect',
          },
        );
      }
    } else if (envelope.opName == ProvOp.communicationScan.wireName) {
      lastScanRequest = Map<String, Object?>.from(envelope.data);
      // Two fixed pages: empty cursor -> page 1 (more), else page 2 (end).
      final firstPage = (envelope.data['cursor'] ?? '') == '';
      responseJson = encodeResponse(
        id: envelope.id,
        op: '${ProvOp.communicationScan.wireName}.result',
        ok: true,
        data: <String, Object?>{
          'section': envelope.data['section'],
          'items': firstPage
              ? [
                  {
                    'network_id': 'Office-2.4G',
                    'display_name': 'Office-2.4G',
                    'signal': -48,
                    'channel': 6,
                  },
                  {
                    'network_id': 'CT-HaLow',
                    'display_name': 'CT-HaLow',
                    'signal': -71,
                    'country': 'CN',
                  },
                ]
              : [
                  {
                    'network_id': 'Neighbor-5G',
                    'display_name': 'Neighbor-5G',
                    'signal': -82,
                    'channel': 36,
                  },
                ],
          'more': firstPage,
          'cursor': firstPage ? 'page-2' : '',
        },
      );
    } else if (envelope.opName == 'config.get') {
      if (!supportsConfigGet) {
        responseJson = encodeResponse(
          id: envelope.id,
          op: 'config.get.result',
          ok: false,
          error: const ProvError(
            codeName: 'UNSUPPORTED_OPERATION',
            message: 'config.get not supported',
          ),
        );
      } else {
        responseJson = encodeResponse(
          id: envelope.id,
          op: 'config.get.result',
          ok: true,
          data: <String, Object?>{
            'wifi': {'ssid': 'Office-2.4G', 'password': '********'},
            'mqtt': {'enable': true, 'host': 'mqtt.example.com', 'port': 8883},
            ...storedConfig,
          },
        );
      }
    } else {
      responseJson = encodeResponse(
        id: envelope.id,
        op: '${envelope.opName}.result',
        ok: false,
        error: const ProvError(
          codeName: 'UNSUPPORTED_OPERATION',
          message: 'operation not implemented',
        ),
      );
    }
    final frames = slicePacket(
      mtu: mtu,
      kind: ProvPacketKind.response,
      messageId: _serverMessageId++,
      jsonText: responseJson,
    );
    void emitFrames() {
      if (_d2c.isClosed) return;
      for (final frame in frames) {
        _d2c.add(frame);
      }
    }

    if (envelope.opName == 'config.get' && configGetGate != null) {
      unawaited(configGetGate!.future.then((_) => emitFrames()));
      return;
    }
    emitFrames();
  }

  Future<void> close() => _d2c.close();
}

/// FakeCtDevice with a manual gate: after armGate, the next uplink frames
/// wait for openGate — used to hold config.set in flight (delivering
/// scenario of the link-loss tests).
final class GatedFakeCtDevice extends FakeCtDevice {
  Completer<void>? _gate;

  void armGate() => _gate = Completer<void>();
  void openGate() => _gate?.complete();

  @override
  Future<void> writeC2d(List<int> frame) async {
    final gate = _gate;
    if (gate != null && !gate.isCompleted) await gate.future;
    await super.writeC2d(frame);
  }
}

/// Ready probe: powered-on BLE, enabled WLAN, and a physical Ethernet adapter for
/// CT-Disc multicast.
DesktopEnvironmentProbe readyProbe() => DesktopEnvironmentProbe(
  probeBle: () async => const CtEnvironmentReport(
    readiness: CtBleReadiness.ready,
    detail: 'fake ready',
  ),
  enumerateAdapters: () async =>
      '[{"Name":"Wi-Fi","Status":"Up","PhysicalMediaType":"Native 802.11"}]',
  nicEnumerator: ({bool includeVirtual = false}) async => [
    NicEndpoint(
      interfaceName: 'Ethernet',
      address: InternetAddress('192.168.93.20'),
      nicClass: NicClass.physical,
    ),
  ],
);

/// Unavailable probe: BLE off and both adapter/interface enumeration failing.
DesktopEnvironmentProbe blockedProbe() => DesktopEnvironmentProbe(
  probeBle: () async => const CtEnvironmentReport(
    readiness: CtBleReadiness.poweredOff,
    detail: 'fake off',
  ),
  enumerateAdapters: () async => null,
  nicEnumerator: ({bool includeVirtual = false}) async => throw 'probe failed',
);

/// Creates an idle configurable candidate; [seen] can backdate lastSeen for age tests.
DiscoveryCandidate sampleCandidate({
  String candidateId = 'dev-1',
  String? macSuffix = 'AABBCC',
  String? modelHint = 'NE101',
  bool busy = false,
  String? host,
  DateTime? seen,
}) => DiscoveryCandidate(
  candidateId: candidateId,
  macSuffix: macSuffix,
  modelHint: modelHint,
  host: host,
  channels: const {DiscoveryChannel.ble},
  provisionable: !busy,
  busy: busy,
  lastSeen: seen ?? DateTime.now(),
  signal: -58,
);

/// Envelope-level softAP fake shared by controller/page tests, with switchable device
/// unreachability and no fragmentation.
final class FakeApTransport implements ProvTransport {
  FakeApTransport();

  /// When true, every request throws ap_unreachable to signal link loss.
  bool dropped = false;

  int requests = 0;

  @override
  Future<ProvResponse> sendRequest(
    ProvRequest request, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    requests++;
    if (dropped) {
      throw const SoftapTransportException(
        SoftapTransportError.apUnreachable,
        'device gateway did not answer',
      );
    }
    final String op;
    final Map<String, Object?> data;
    switch (request.opName) {
      case 'device.info.get':
        op = 'device.info.get.result';
        data = const {
          'device_name': 'NE101-P_BBC6DC',
          'serial_number': 'NL24Q4001234',
          'model': 'NE101',
          'firmware': 'v0.3.2-dev',
          'power': ['battery'],
          'protocol_version': 1,
        };
      case 'communication.capabilities.get':
        op = 'communication.capabilities.get.result';
        data = const {
          'sections': [
            {
              'name': 'wifi',
              'kind': 'network',
              'configurable': true,
              'scannable': true,
              'fields': ['ssid', 'password'],
            },
          ],
          'current': {'network': null},
        };
      case 'config.get':
        op = 'config.get.result';
        data = const {};
      case 'session.close':
        op = 'session.close.result';
        data = const {};
      default:
        op = '${request.opName}.result';
        data = const {};
    }
    return ProvResponse(id: request.id, opName: op, ok: true, data: data);
  }

  @override
  Future<void> close() async {}
}

/// Recording joiner; capture returns a fixed Wi-Fi snapshot and join can fail.
final class FakeApJoiner implements ApJoiner {
  final joins = <String>[];
  final gatewayHosts = <String>[];
  final restores = <WlanRestorePoint?>[];

  WlanRestorePoint? captureResult = const WlanRestorePoint(
    ssid: 'TP-LINK-5G',
    profileName: 'TP-LINK-5G',
  );

  Object? joinError;

  /// Per-join resolved passphrase (null = open AP), parallel to [joins].
  final passwords = <String?>[];

  @override
  Future<WlanRestorePoint?> capture() async => captureResult;

  @override
  Future<void> join(
    String ssid, {
    Duration? timeout,
    String gatewayHost = '192.168.1.1',
    int gatewayPort = 80,
    String? password,
    void Function(String step)? onStep,
  }) async {
    joins.add(ssid);
    gatewayHosts.add(gatewayHost);
    passwords.add(password);
    final error = joinError;
    if (error != null) throw error;
    onStep?.call('waiting gateway');
  }

  @override
  Future<void> restore(WlanRestorePoint? point) async {
    restores.add(point);
  }
}

/// AP-only candidate with a legacy SSID, passed unchanged to join.
DiscoveryCandidate apCandidate() => DiscoveryCandidate(
      candidateId: 'ap:NE101-P_BBC6DC',
      macSuffix: 'BBC6DC',
      modelHint: 'NE101',
      channels: const {DiscoveryChannel.accessPoint},
      provisionable: true,
      busy: false,
      lastSeen: DateTime.now(),
    );

/// Polls an async condition because machine and stream events arrive after synchronous
/// phase changes.
Future<void> until(
  bool Function() condition, [
  String because = 'condition not met',
]) async {
  for (var attempt = 0; attempt < 500; attempt++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 4));
  }
  fail(because);
}
