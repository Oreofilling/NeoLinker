import 'dart:async';

import 'package:ble_adapter/ble_adapter.dart';
import 'package:ct_prov_core/ct_prov_core.dart';
import 'package:provisioning_session/provisioning_session.dart';
import 'package:test/test.dart';

/// Firmware-side fake: reassemble C2D, generate a response by op, slice it, and publish
/// D2C. Mirrors device.info.get/session.close and UNSUPPORTED_OPERATION fallback.
final class FakeCtDevice implements CtGattChannel {
  FakeCtDevice({
    this.mtu = 23,
    this.deviceName = 'NE301-AABBCC',
    this.serialNumber = 'NL24Q4001234',
    this.model = 'NE301',
    this.firmware = 'v0.3.2-dev',
    this.deviceInfoResultOp = 'device.info.get.result',
    this.rejectDeviceInfo = false,
    this.rejectConfigSet,
    this.supportsConfigGet = true,
  });

  @override
  final int mtu;
  final String deviceName;
  final String serialNumber;
  final String model;
  final String firmware;
  final String deviceInfoResultOp;
  final StreamController<int> _mtuChanges = StreamController<int>.broadcast();

  /// Overrides config.set with a specified error code, such as FIELD_NOT_SUPPORTED.
  final String? rejectConfigSet;

  /// False makes config.get return UNSUPPORTED_OPERATION.
  final bool supportsConfigGet;

  /// Latest config.set data, for asserting payload preservation.
  Map<String, Object?>? lastConfigSet;

  /// Received communication.scan data, for section/cursor assertions.
  Map<String, Object?>? lastScanRequest;

  @override
  Stream<int> get mtuChanges => _mtuChanges.stream;

  // Broadcast streams close without listeners in unopened cases, avoiding teardown
  // hangs.
  final StreamController<List<int>> _d2c =
      StreamController<List<int>>.broadcast();

  @override
  Stream<List<int>> get d2cFrames => _d2c.stream;

  late final FragmentAssembler _assembler = FragmentAssembler(mtu: mtu);
  int _serverMessageId = 0;
  int _responseFrames = 0;

  /// The device disconnects after responding to session.close.
  bool disconnected = false;

  /// Makes device.info.get return UNSUPPORTED_OPERATION for error coverage.
  final bool rejectDeviceInfo;

  /// Total response frames, verifying fragmentation at MTU 23.
  int get responseFrames => _responseFrames;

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
    String responseJson;
    if (envelope.opName == ProvOp.deviceInfoGet.wireName && !rejectDeviceInfo) {
      responseJson = encodeResponse(
        id: envelope.id,
        op: deviceInfoResultOp,
        ok: true,
        data: <String, Object?>{
          'device_name': deviceName,
          'serial_number': serialNumber,
          'model': model,
          'firmware': firmware,
          'power': ['battery'],
          'protocol_version': 1,
        },
      );
    } else if (envelope.opName ==
        ProvOp.communicationCapabilitiesGet.wireName) {
      // NE101 capabilities omit comm, Wi-Fi bssid, and cellular roaming.
      responseJson = encodeResponse(
        id: envelope.id,
        op: '${ProvOp.communicationCapabilitiesGet.wireName}.result',
        ok: true,
        data: <String, Object?>{
          'sections': [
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
              'fields': ['apn', 'username', 'password', 'pin', 'auth'],
            },
            {
              'name': 'mqtt',
              'kind': 'service',
              'configurable': true,
              'fields': ['enable', 'host', 'port'],
            },
          ],
          'current': {'network': null},
        },
      );
    } else if (envelope.opName == ProvOp.sessionClose.wireName) {
      responseJson = encodeResponse(
        id: envelope.id,
        op: '${ProvOp.sessionClose.wireName}.result',
        ok: true,
      );
      disconnected = true;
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
            'stored': (envelope.data).keys.toList(),
            'apply': 'reconnect',
          },
        );
      }
    } else if (envelope.opName == ProvOp.communicationScan.wireName) {
      lastScanRequest = Map<String, Object?>.from(envelope.data);
      final cursor = envelope.data['cursor'];
      // Fixed two-page data: no cursor gives the first page with more=true, otherwise
      // the final page.
      final firstPage = cursor == null || cursor == '';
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
            'wifi': {
              'ssid': 'Office-2.4G',
              'password': '********',
            },
            'mqtt': {
              'enable': true,
              'host': 'mqtt.example.com',
              'port': 8883,
            },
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
    _responseFrames += frames.length;
    for (final frame in frames) {
      _d2c.add(frame);
    }
  }

  Future<void> close() async {
    await _mtuChanges.close();
    await _d2c.close();
  }
}

void main() {
  test('device.info.get roundtrip at MTU 23 spans multiple frames', () async {
    final device = FakeCtDevice();
    final client = CtSessionClient(device);
    addTearDown(client.dispose);
    addTearDown(device.close);

    await client.open();
    final info = await client.fetchDeviceInfo();

    expect(info.deviceName, 'NE301-AABBCC');
    expect(info.serialNumber, 'NL24Q4001234');
    expect(info.model, 'NE301');
    expect(info.firmware, 'v0.3.2-dev');
    expect(info.power, ['battery']);
    expect(info.protocolVersion, 1);
    // MTU 23 gives 15 payload bytes per frame, forcing device.info fragmentation.
    expect(device.responseFrames, greaterThan(1));
    expect(device.disconnected, isFalse);
  });

  test('device.info.get roundtrip at MTU 247 fits one frame', () async {
    final device = FakeCtDevice(mtu: 247);
    final client = CtSessionClient(device);
    addTearDown(client.dispose);
    addTearDown(device.close);

    await client.open();
    final info = await client.fetchDeviceInfo();

    expect(info.deviceName, 'NE301-AABBCC');
    expect(device.responseFrames, 1);
  });

  test('device.info.get accepts shortened device.info.result opName', () async {
    final device = FakeCtDevice(
      mtu: 247,
      deviceInfoResultOp: 'device.info.result',
    );
    final client = CtSessionClient(device);
    addTearDown(client.dispose);
    addTearDown(device.close);

    await client.open();
    final info = await client.fetchDeviceInfo();

    expect(info.deviceName, 'NE301-AABBCC');
    expect(info.model, 'NE301');
    expect(info.protocolVersion, 1);
  });

  test('DeviceInfoResult validates opName against both accepted forms', () {
    const validData = {
      'device_name': 'NE301-AABBCC',
      'serial_number': 'NL24Q4001234',
      'model': 'NE301',
      'firmware': '1.0.0',
      'power': ['battery'],
      'protocol_version': 1,
    };

    expect(
      DeviceInfoResult.fromResponse(
        const ProvResponse(
          id: 1,
          opName: 'device.info.get.result',
          ok: true,
          data: validData,
        ),
      ).model,
      'NE301',
    );
    expect(
      DeviceInfoResult.fromResponse(
        const ProvResponse(
          id: 1,
          opName: 'device.info.result',
          ok: true,
          data: validData,
        ),
      ).model,
      'NE301',
    );
    expect(
      () => DeviceInfoResult.fromResponse(
        const ProvResponse(
          id: 1,
          opName: 'communication.capabilities.result',
          ok: true,
          data: validData,
        ),
      ),
      throwsA(
        isA<ProvSessionException>()
            .having((error) => error.reason, 'reason', 'device_info_op')
            .having(
              (error) => error.message,
              'message',
              'communication.capabilities.result',
            ),
      ),
    );
  });

  test('capabilities roundtrip resolves sections and current network',
      () async {
    final device = FakeCtDevice();
    final client = CtSessionClient(device);
    addTearDown(client.dispose);
    addTearDown(device.close);

    await client.open();
    final capabilities = await client.fetchCapabilities();

    expect(
      capabilities.sections.map((section) => section.name).toList(),
      ['wifi', 'cellular', 'mqtt'],
    );
    expect(capabilities.sections.first.scannable, isTrue);
    expect(capabilities.sections[1].scannable, isFalse);
    expect(capabilities.currentNetwork, isNull);
  });

  test('session.close answers ok and drops the link', () async {
    final device = FakeCtDevice();
    final client = CtSessionClient(device);
    addTearDown(client.dispose);
    addTearDown(device.close);

    await client.open();
    await client.fetchDeviceInfo();
    await client.closeSession();

    expect(device.disconnected, isTrue);
  });

  test('error response surfaces as ProvSessionException', () async {
    final device = FakeCtDevice(rejectDeviceInfo: true);
    final client = CtSessionClient(device);
    addTearDown(client.dispose);
    addTearDown(device.close);

    await client.open();
    await expectLater(
      client.fetchDeviceInfo(),
      throwsA(
        isA<ProvSessionException>().having(
          (error) => error.reason,
          'reason',
          'device_info_error',
        ),
      ),
    );
  });

  test('requests before open() fail fast', () async {
    final device = FakeCtDevice();
    final client = CtSessionClient(device);
    addTearDown(client.dispose);
    addTearDown(device.close);

    await expectLater(
      client.fetchDeviceInfo(),
      throwsA(
        isA<ProvSessionException>().having(
          (error) => error.reason,
          'reason',
          'not_open',
        ),
      ),
    );
  });

  test('config.set roundtrip delivers payload and reports stored sections',
      () async {
    final device = FakeCtDevice();
    final client = CtSessionClient(device);
    addTearDown(client.dispose);
    addTearDown(device.close);

    await client.open();
    final result = await client.setConfig({
      'wifi': {'ssid': 'Office-2.4G', 'password': 'example-password'},
      'mqtt': {'enable': true, 'host': 'mqtt.example.com', 'port': 8883},
    });

    expect(device.lastConfigSet, {
      'wifi': {'ssid': 'Office-2.4G', 'password': 'example-password'},
      'mqtt': {'enable': true, 'host': 'mqtt.example.com', 'port': 8883},
    });
    expect(result.stored, containsAll(['wifi', 'mqtt']));
    expect(result.apply, 'reconnect');
  });

  test('config.set rejection keeps protocol code as reason', () async {
    final device = FakeCtDevice(rejectConfigSet: 'FIELD_NOT_SUPPORTED');
    final client = CtSessionClient(device);
    addTearDown(client.dispose);
    addTearDown(device.close);

    await client.open();
    await expectLater(
      client.setConfig({
        'webhook': {'enable': true, 'url': 'https://e/h', 'secret': 's'},
      }),
      throwsA(
        isA<ProvSessionException>()
            .having((error) => error.reason, 'reason', 'field_not_supported')
            .having(
              (error) => error.message,
              'message',
              contains('FIELD_NOT_SUPPORTED'),
            ),
      ),
    );
  });

  test('communication.scan pages through cursor with extras preserved',
      () async {
    final device = FakeCtDevice();
    final client = CtSessionClient(device);
    addTearDown(client.dispose);
    addTearDown(device.close);

    await client.open();
    final first = await client.scanNetworks(section: 'wifi');

    expect(device.lastScanRequest, {'section': 'wifi'});
    expect(first.section, 'wifi');
    expect(first.items, hasLength(2));
    expect(first.items.first.networkId, 'Office-2.4G');
    expect(first.items.first.signal, -48);
    expect(first.items.first.channel, 6);
    // HaLow extension fields such as country survive in extras.
    expect(first.items[1].extras, containsPair('country', 'CN'));
    expect(first.more, isTrue);
    expect(first.cursor, 'page-2');

    final second = await client.scanNetworks(
      section: 'wifi',
      cursor: first.cursor,
    );
    expect(second.items, hasLength(1));
    expect(second.items.first.networkId, 'Neighbor-5G');
    expect(second.more, isFalse);
    expect(second.cursor, isEmpty);
    expect(device.lastScanRequest, {'section': 'wifi', 'cursor': 'page-2'});
  });

  test('config.get returns persisted values; unsupported resolves null',
      () async {
    final device = FakeCtDevice();
    final client = CtSessionClient(device);
    addTearDown(client.dispose);
    addTearDown(device.close);

    await client.open();
    final stored = await client.getConfig();

    expect(stored?['wifi'], {
      'ssid': 'Office-2.4G',
      'password': '********', // The device chooses password masking; the client preserves it unchanged.
    });
    expect(stored?['mqtt']?['port'], 8883);

    final bare = FakeCtDevice(supportsConfigGet: false);
    final bareClient = CtSessionClient(bare);
    addTearDown(bareClient.dispose);
    addTearDown(bare.close);
    await bareClient.open();
    expect(await bareClient.getConfig(), isNull);
  });
}
