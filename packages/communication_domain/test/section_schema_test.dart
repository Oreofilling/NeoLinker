// Schema tests cover seven sections, UTF-8 byte limits, capability gating, and payload
// assembly without silently dropping undeclared input. See docs/ct-config-schema.md.
library;

import 'package:communication_domain/communication_domain.dart';
import 'package:test/test.dart';

void main() {
  group('Wi-Fi section', () {
    const declared = ['ssid', 'password'];

    test('valid credentials pass validation and enter the payload', () {
      const section = WifiSection(
        ssid: 'Office-2.4G',
        password: 'example-password',
      );
      expect(validateSection(section, declaredFields: declared), isEmpty);
      expect(buildSectionPayload(section, declaredFields: declared), {
        'ssid': 'Office-2.4G',
        'password': 'example-password',
      });
    });

    test('empty password means an open network and is omitted', () {
      const section = WifiSection(ssid: 'OpenNet', password: '');
      expect(validateSection(section, declaredFields: declared), isEmpty);
      expect(
        buildSectionPayload(section, declaredFields: declared),
        {'ssid': 'OpenNet'},
      );
    });

    test('password below the 8-63 byte range yields tooShort', () {
      const section = WifiSection(ssid: 'Net', password: 'short');
      final problems = validateSection(section, declaredFields: declared);
      expect(
        problems,
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'password' && p.code == FieldProblemCode.tooShort,
          ),
        ),
      );
    });

    test('empty SSID is required and its maximum is 31 UTF-8 bytes', () {
      expect(
        validateSection(
          const WifiSection(ssid: '', password: 'example-password'),
          declaredFields: declared,
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'ssid' && p.code == FieldProblemCode.required,
          ),
        ),
      );
      // 32 ASCII bytes exceed the limit; 31 pass.
      const tooLong = WifiSection(
          ssid: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', password: 'x8charss');
      expect(
        validateSection(tooLong, declaredFields: declared),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'ssid' && p.code == FieldProblemCode.tooLong,
          ),
        ),
      );
      const edge = WifiSection(
          ssid: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', password: 'x8charss');
      expect(
        validateSection(edge, declaredFields: declared),
        isEmpty,
      );
    });

    test('bssid requires capability support and colon-separated hex format', () {
      // Nonempty bssid without capability support yields notDeclared.
      expect(
        validateSection(
          const WifiSection(
              ssid: 'Net', password: 'x8charss', bssid: 'AA:BB:CC:DD:EE:FF'),
          declaredFields: declared,
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'bssid' && p.code == FieldProblemCode.notDeclared,
          ),
        ),
      );
      // When declared, malformed bssid yields invalidFormat.
      expect(
        validateSection(
          const WifiSection(
              ssid: 'Net', password: 'x8charss', bssid: 'AABBCCDDEEFF'),
          declaredFields: const ['ssid', 'password', 'bssid'],
        ),
        contains(
          predicate<FieldProblem>(
            (p) =>
                p.field == 'bssid' && p.code == FieldProblemCode.invalidFormat,
          ),
        ),
      );
      // A valid declared bssid enters the payload.
      expect(
        buildSectionPayload(
          const WifiSection(
              ssid: 'Net', password: 'x8charss', bssid: 'aa:bb:cc:dd:ee:ff'),
          declaredFields: const ['ssid', 'password', 'bssid'],
        ),
        containsPair('bssid', 'aa:bb:cc:dd:ee:ff'),
      );
    });
  });

  group('cellular section', () {
    const declared = ['apn', 'username', 'password', 'pin', 'auth', 'roaming'];

    test('manual APN fields are submitted together', () {
      const section = CellularSection(
        apn: 'cmiot.iot',
        username: 'device',
        password: 'example-password',
        pin: '1234',
        auth: 'chap',
        roaming: true,
      );
      expect(validateSection(section, declaredFields: declared), isEmpty);
      expect(
        buildSectionPayload(section, declaredFields: declared),
        {
          'apn': 'cmiot.iot',
          'username': 'device',
          'password': 'example-password',
          'pin': '1234',
          'auth': 'chap',
          'roaming': true,
        },
      );
    });

    test('automatic SIM omits undeclared APN without error', () {
      const section = CellularSection.empty();
      expect(validateSection(section, declaredFields: const []), isEmpty);
      expect(buildSectionPayload(section, declaredFields: const []), {});
    });

    test('declared APN is required when empty', () {
      expect(
        validateSection(
          const CellularSection.empty(),
          declaredFields: const ['apn'],
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'apn' && p.code == FieldProblemCode.required,
          ),
        ),
      );
    });

    test('PIN is 4-8 digits, auth is enumerated, and roaming requires declaration', () {
      expect(
        validateSection(
          const CellularSection(apn: 'cmiot.iot', pin: '12'),
          declaredFields: declared,
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'pin' && p.code == FieldProblemCode.invalidFormat,
          ),
        ),
      );
      expect(
        validateSection(
          const CellularSection(apn: 'cmiot.iot', auth: 'ms-chap'),
          declaredFields: declared,
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'auth' && p.code == FieldProblemCode.invalidValue,
          ),
        ),
      );
      expect(
        validateSection(
          const CellularSection(apn: 'cmiot.iot', roaming: true),
          declaredFields: const ['apn'],
        ),
        contains(
          predicate<FieldProblem>(
            (p) =>
                p.field == 'roaming' && p.code == FieldProblemCode.notDeclared,
          ),
        ),
      );
    });

    test('APN, username, and password enforce firmware N-1 buffer caps', () {
      // Firmware stores apn[32], username[64], password[64] with 1B NUL.
      expect(
        validateSection(
          CellularSection(apn: 'a' * 32),
          declaredFields: const ['apn'],
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'apn' && p.code == FieldProblemCode.tooLong,
          ),
        ),
      );
      expect(
        validateSection(
          CellularSection(apn: 'a' * 31),
          declaredFields: const ['apn'],
        ),
        isEmpty,
      );
      expect(
        validateSection(
          CellularSection(apn: 'cmiot.iot', username: 'u' * 64),
          declaredFields: declared,
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'username' && p.code == FieldProblemCode.tooLong,
          ),
        ),
      );
      expect(
        validateSection(
          CellularSection(apn: 'cmiot.iot', username: 'u' * 63),
          declaredFields: declared,
        ),
        isEmpty,
      );
      expect(
        validateSection(
          CellularSection(apn: 'cmiot.iot', password: 'p' * 64),
          declaredFields: declared,
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'password' && p.code == FieldProblemCode.tooLong,
          ),
        ),
      );
      expect(
        validateSection(
          CellularSection(apn: 'cmiot.iot', password: 'p' * 63),
          declaredFields: declared,
        ),
        isEmpty,
      );
    });
  });

  group('HaLow and Ethernet sections', () {
    test('HaLow validates SSID byte length, country code, and open networks', () {
      expect(
        validateSection(
          const HalowSection(
              ssid: 'CT-HaLow', password: 'example-password', country: 'CN'),
          declaredFields: const ['ssid', 'password', 'country'],
        ),
        isEmpty,
      );
      expect(
        buildSectionPayload(
          const HalowSection(ssid: 'CT-HaLow', password: '', country: 'CN'),
          declaredFields: const ['ssid', 'password', 'country'],
        ),
        {'ssid': 'CT-HaLow', 'country': 'CN'},
      );
      expect(
        validateSection(
          const HalowSection(
              ssid: 'CT-HaLow', password: 'x8charss', country: 'cn'),
          declaredFields: const ['ssid', 'password', 'country'],
        ),
        contains(
          predicate<FieldProblem>(
            (p) =>
                p.field == 'country' &&
                p.code == FieldProblemCode.invalidFormat,
          ),
        ),
      );
      // Firmware stores halow_ssid[32] (31 bytes + NUL).
      expect(
        validateSection(
          HalowSection(ssid: 'h' * 32, password: 'x8charss'),
          declaredFields: const ['ssid', 'password'],
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'ssid' && p.code == FieldProblemCode.tooLong,
          ),
        ),
      );
      expect(
        validateSection(
          HalowSection(ssid: 'h' * 31, password: 'x8charss'),
          declaredFields: const ['ssid', 'password'],
        ),
        isEmpty,
      );
    });

    test('Ethernet without writable fields produces an empty object', () {
      expect(
        validateSection(const EthernetSection(), declaredFields: const []),
        isEmpty,
      );
      expect(
        buildSectionPayload(const EthernetSection(), declaredFields: const []),
        {},
      );
    });

    test('ethernet: dhcp sends no addresses; static needs three valid ones',
        () {
      const fields = ['ip_mode', 'ip', 'gateway', 'netmask'];

      // dhcp: an address that happens to be set is neither sent nor a problem.
      expect(
        buildSectionPayload(
          const EthernetSection(ip: '192.168.1.5'),
          declaredFields: fields,
        ),
        {'ip_mode': 'dhcp'},
      );
      expect(
        validateSection(
          const EthernetSection(ip: '192.168.1.5'),
          declaredFields: fields,
        ),
        isEmpty,
      );

      // static: with all three addresses it validates and travels in full.
      const staticSection = EthernetSection(
        ipMode: 'static',
        ip: '192.168.1.100',
        gateway: '192.168.1.1',
        netmask: '255.255.255.0',
      );
      expect(
        buildSectionPayload(staticSection, declaredFields: fields),
        {
          'ip_mode': 'static',
          'ip': '192.168.1.100',
          'gateway': '192.168.1.1',
          'netmask': '255.255.255.0',
        },
      );
      expect(validateSection(staticSection, declaredFields: fields), isEmpty);

      // static with a missing address is a required problem.
      expect(
        validateSection(
          const EthernetSection(ipMode: 'static', ip: '192.168.1.100'),
          declaredFields: fields,
        ),
        isNotEmpty,
      );
      // An invalid IPv4 is a format problem.
      expect(
        validateSection(
          const EthernetSection(
            ipMode: 'static',
            ip: '999.1.1.1',
            gateway: '192.168.1.1',
            netmask: '255.255.255.0',
          ),
          declaredFields: fields,
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'ip' && p.code == FieldProblemCode.invalidFormat,
          ),
        ),
      );
      // Undeclared static IP fields report notDeclared once each, and empty
      // undeclared fields are not reported as required.
      final undeclaredProblems = validateSection(
        const EthernetSection(ipMode: 'static', ip: '192.168.1.100'),
        declaredFields: const ['ip_mode'],
      );
      expect(
        undeclaredProblems,
        [const FieldProblem('ip', FieldProblemCode.notDeclared)],
      );
    });
  });

  group('communication selector section', () {
    test('type must name a device-declared network section', () {
      const wifiComm = CommSection(type: CommunicationMode.wifi);
      expect(
        validateSection(
          wifiComm,
          declaredFields: const ['type'],
          declaredNetworks: const {'wifi', 'cellular'},
        ),
        isEmpty,
      );
      expect(
        buildSectionPayload(
          wifiComm,
          declaredFields: const ['type'],
        ),
        {'type': 'wifi'},
      );
      // Selecting halow without its capability section yields invalidValue.
      expect(
        validateSection(
          const CommSection(type: CommunicationMode.wifiHalow),
          declaredFields: const ['type'],
          declaredNetworks: const {'wifi', 'cellular'},
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'type' && p.code == FieldProblemCode.invalidValue,
          ),
        ),
      );
      // The four communication modes remain distinct from discovery channel types.
      expect(CommunicationMode.values, hasLength(4));
      expect(CommunicationMode.cat1.wireName, 'cellular');
      expect(CommunicationMode.wifiHalow.wireName, 'halow');
    });
  });

  group('MQTT section', () {
    const declared = [
      'enable',
      'host',
      'port',
      'client_id',
      'username',
      'password',
      'tls',
      'topic',
      'qos',
    ];

    test('submits provided fields and omits absent optional values', () {
      const full = MqttSection(
        enable: true,
        host: 'mqtt.example.com',
        port: 8883,
        clientId: 'NE101202610270001',
        username: 'device',
        password: 'example-secret',
        tls: true,
        topic: 'ct/NE101202610270001/data',
        qos: 1,
      );
      expect(validateSection(full, declaredFields: declared), isEmpty);
      expect(
        buildSectionPayload(full, declaredFields: declared),
        {
          'enable': true,
          'host': 'mqtt.example.com',
          'port': 8883,
          'client_id': 'NE101202610270001',
          'username': 'device',
          'password': 'example-secret',
          'tls': true,
          'topic': 'ct/NE101202610270001/data',
          'qos': 1,
        },
      );

      const minimal =
          MqttSection(enable: false, host: 'mqtt.example.com', port: 1883);
      expect(
        buildSectionPayload(minimal, declaredFields: declared),
        {'enable': false, 'host': 'mqtt.example.com', 'port': 1883},
      );
    });

    test('host is required only when MQTT is enabled', () {
      const disabledEmpty = MqttSection(enable: false, host: '', port: 1883);
      expect(
        validateSection(disabledEmpty, declaredFields: declared),
        isEmpty,
      );
      expect(
        buildSectionPayload(disabledEmpty, declaredFields: declared),
        {'enable': false, 'port': 1883},
      );

      const enabledEmpty = MqttSection(enable: true, host: '', port: 1883);
      expect(
        validateSection(enabledEmpty, declaredFields: declared),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'host' && p.code == FieldProblemCode.required,
          ),
        ),
      );

      // Nonempty host is still checked for byte length when disabled (127B cap).
      expect(
        validateSection(
          MqttSection(enable: false, host: 'a' * 128, port: 1883),
          declaredFields: declared,
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'host' && p.code == FieldProblemCode.tooLong,
          ),
        ),
      );
      expect(
        validateSection(
          MqttSection(enable: false, host: 'a' * 127, port: 1883),
          declaredFields: declared,
        ),
        isEmpty,
      );
    });

    test('MQTT string fields enforce firmware N-1 buffer caps', () {
      expect(
        validateSection(
          MqttSection(
            enable: true,
            host: 'h' * 127,
            port: 1883,
            clientId: 'c' * 63,
            username: 'u' * 63,
            password: 'p' * 127,
            topic: 't' * 127,
          ),
          declaredFields: declared,
        ),
        isEmpty,
      );
      expect(
        validateSection(
          MqttSection(enable: true, host: 'h', port: 1883, clientId: 'c' * 64),
          declaredFields: declared,
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'client_id' && p.code == FieldProblemCode.tooLong,
          ),
        ),
      );
      expect(
        validateSection(
          MqttSection(enable: true, host: 'h', port: 1883, username: 'u' * 64),
          declaredFields: declared,
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'username' && p.code == FieldProblemCode.tooLong,
          ),
        ),
      );
      expect(
        validateSection(
          MqttSection(enable: true, host: 'h', port: 1883, password: 'p' * 128),
          declaredFields: declared,
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'password' && p.code == FieldProblemCode.tooLong,
          ),
        ),
      );
      expect(
        validateSection(
          MqttSection(enable: true, host: 'h', port: 1883, topic: 't' * 128),
          declaredFields: declared,
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'topic' && p.code == FieldProblemCode.tooLong,
          ),
        ),
      );
    });

    test('validates port 1..65535, qos 0..2, and topics without wildcards', () {
      expect(
        validateSection(
          const MqttSection(enable: true, host: 'h', port: 0),
          declaredFields: declared,
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'port' && p.code == FieldProblemCode.invalidValue,
          ),
        ),
      );
      expect(
        validateSection(
          const MqttSection(enable: true, host: 'h', port: 1883, qos: 3),
          declaredFields: declared,
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'qos' && p.code == FieldProblemCode.invalidValue,
          ),
        ),
      );
      expect(
        validateSection(
          const MqttSection(
              enable: true, host: 'h', port: 1883, topic: 'ct/+/data'),
          declaredFields: declared,
        ),
        contains(
          predicate<FieldProblem>(
            (p) =>
                p.field == 'topic' && p.code == FieldProblemCode.invalidFormat,
          ),
        ),
      );
    });
  });

  group('webhook section', () {
    const declared = ['enable', 'url', 'secret', 'header'];

    test('URL must be absolute HTTP/HTTPS and secret/header require declaration', () {
      expect(
        validateSection(
          const WebhookSection(
            enable: true,
            url: 'https://ops.example.com/hooks/camera',
            secret: 'whsec_example',
            header: 'X-API-Key: abc123',
          ),
          declaredFields: declared,
        ),
        isEmpty,
      );
      expect(
        validateSection(
          const WebhookSection(enable: true, url: 'ftp://example.com/hook'),
          declaredFields: declared,
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'url' && p.code == FieldProblemCode.invalidFormat,
          ),
        ),
      );
      // Nonempty secret without capability support yields notDeclared.
      expect(
        validateSection(
          const WebhookSection(
              enable: true, url: 'https://e/h', secret: 's3cret'),
          declaredFields: const ['enable', 'url', 'header'],
        ),
        contains(
          predicate<FieldProblem>(
            (p) =>
                p.field == 'secret' && p.code == FieldProblemCode.notDeclared,
          ),
        ),
      );
      // Header is missing its colon separator.
      expect(
        validateSection(
          const WebhookSection(
              enable: true, url: 'https://e/h', header: 'NoColon'),
          declaredFields: declared,
        ),
        contains(
          predicate<FieldProblem>(
            (p) =>
                p.field == 'header' && p.code == FieldProblemCode.invalidFormat,
          ),
        ),
      );
    });

    test('URL is required only when webhook is enabled', () {
      const disabledEmpty = WebhookSection(enable: false, url: '');
      expect(
        validateSection(disabledEmpty, declaredFields: declared),
        isEmpty,
      );
      expect(
        buildSectionPayload(disabledEmpty, declaredFields: declared),
        {'enable': false},
      );

      expect(
        validateSection(
          const WebhookSection(enable: true, url: ''),
          declaredFields: declared,
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'url' && p.code == FieldProblemCode.required,
          ),
        ),
      );

      // Nonempty URL is still validated when disabled.
      expect(
        validateSection(
          const WebhookSection(enable: false, url: 'not-a-url'),
          declaredFields: declared,
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'url' && p.code == FieldProblemCode.invalidFormat,
          ),
        ),
      );
    });

    test('webhook string fields enforce firmware N-1 buffer caps', () {
      final url255 = 'https://e.co/${'a' * (255 - 13)}';
      final url256 = 'https://e.co/${'a' * (256 - 13)}';
      final header255 = 'X: ${'v' * (255 - 3)}';
      final header256 = 'X: ${'v' * (256 - 3)}';
      expect(
        validateSection(
          WebhookSection(
            enable: true,
            url: url255,
            secret: 's' * 127,
            header: header255,
          ),
          declaredFields: declared,
        ),
        isEmpty,
      );
      expect(
        validateSection(
          WebhookSection(enable: true, url: url256),
          declaredFields: declared,
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'url' && p.code == FieldProblemCode.tooLong,
          ),
        ),
      );
      expect(
        validateSection(
          WebhookSection(enable: true, url: 'https://e.co/h', secret: 's' * 128),
          declaredFields: declared,
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'secret' && p.code == FieldProblemCode.tooLong,
          ),
        ),
      );
      expect(
        validateSection(
          WebhookSection(
              enable: true, url: 'https://e.co/h', header: header256),
          declaredFields: declared,
        ),
        contains(
          predicate<FieldProblem>(
            (p) => p.field == 'header' && p.code == FieldProblemCode.tooLong,
          ),
        ),
      );
    });
  });

  group('embedded NUL rejection', () {
    test('C-string config fields reject embedded NUL bytes', () {
      const nul = '\u0000';
      expect(
        validateSection(
          const WifiSection(ssid: 'Net${nul}tail', password: 'pass${nul}word1'),
          declaredFields: const ['ssid', 'password'],
        ),
        containsAll([
          const FieldProblem('ssid', FieldProblemCode.invalidFormat, 'nul'),
          const FieldProblem('password', FieldProblemCode.invalidFormat, 'nul'),
        ]),
      );
      expect(
        validateSection(
          const CellularSection(
            apn: 'apn${nul}x',
            username: 'usr${nul}x',
            password: 'pwd${nul}x',
          ),
          declaredFields: const ['apn', 'username', 'password'],
        ),
        containsAll([
          const FieldProblem('apn', FieldProblemCode.invalidFormat, 'nul'),
          const FieldProblem('username', FieldProblemCode.invalidFormat, 'nul'),
          const FieldProblem('password', FieldProblemCode.invalidFormat, 'nul'),
        ]),
      );
      expect(
        validateSection(
          const HalowSection(ssid: 'hl${nul}1', password: '1234${nul}5678'),
          declaredFields: const ['ssid', 'password'],
        ),
        containsAll([
          const FieldProblem('ssid', FieldProblemCode.invalidFormat, 'nul'),
          const FieldProblem('password', FieldProblemCode.invalidFormat, 'nul'),
        ]),
      );
      expect(
        validateSection(
          const MqttSection(
            enable: true,
            host: 'mq${nul}tt',
            port: 1883,
            clientId: 'id${nul}1',
            username: 'u${nul}1',
            password: 'p${nul}1',
            topic: 'a/b${nul}c',
          ),
          declaredFields: const [
            'enable',
            'host',
            'port',
            'client_id',
            'username',
            'password',
            'topic',
          ],
        ),
        containsAll([
          const FieldProblem('host', FieldProblemCode.invalidFormat, 'nul'),
          const FieldProblem('client_id', FieldProblemCode.invalidFormat, 'nul'),
          const FieldProblem('username', FieldProblemCode.invalidFormat, 'nul'),
          const FieldProblem('password', FieldProblemCode.invalidFormat, 'nul'),
          const FieldProblem('topic', FieldProblemCode.invalidFormat, 'nul'),
        ]),
      );
      expect(
        validateSection(
          const WebhookSection(
            enable: true,
            url: 'https://e.co/h${nul}x',
            secret: 'sec${nul}ret',
            header: 'X-Key: val${nul}ue',
          ),
          declaredFields: const ['enable', 'url', 'secret', 'header'],
        ),
        containsAll([
          const FieldProblem('url', FieldProblemCode.invalidFormat, 'nul'),
          const FieldProblem('secret', FieldProblemCode.invalidFormat, 'nul'),
          const FieldProblem('header', FieldProblemCode.invalidFormat, 'nul'),
        ]),
      );
    });
  });

  group('multi-section payload assembly', () {
    test('network and service submit together while undeclared sections report problems', () {
      final result = assembleConfigPayload(
        {
          'wifi': const WifiSection(ssid: 'Office-2.4G', password: 'x8charss'),
          'mqtt': const MqttSection(
              enable: true, host: 'mqtt.example.com', port: 8883),
        },
        sectionFields: const {
          'wifi': ['ssid', 'password'],
          'mqtt': ['enable', 'host', 'port'],
        },
      );
      expect(result.problems, isEmpty);
      expect(result.payload, {
        'wifi': {'ssid': 'Office-2.4G', 'password': 'x8charss'},
        'mqtt': {'enable': true, 'host': 'mqtt.example.com', 'port': 8883},
      });

      final unknown = assembleConfigPayload(
        {'ethernet': const EthernetSection()},
        sectionFields: const {
          'wifi': ['ssid'],
        },
      );
      expect(
        unknown.problems,
        contains(
          predicate<FieldProblem>(
            (p) =>
                p.field == 'ethernet' && p.code == FieldProblemCode.notDeclared,
          ),
        ),
      );
      expect(unknown.payload, isEmpty);
    });
  });
}
