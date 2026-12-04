import 'package:ct_prov_core/ct_prov_core.dart';
import 'package:provisioning_session/provisioning_session.dart';
import 'package:test/test.dart';

ProvResponse okResponse(Map<String, Object?> data) => ProvResponse(
      id: 2,
      opName: 'communication.capabilities.result',
      ok: true,
      data: data,
    );

void main() {
  test('parses the full NE301 capability example', () {
    final result = CapabilitiesResult.fromResponse(
      okResponse({
        'sections': [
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
            'fields': ['apn'],
          },
          {'name': 'ethernet', 'kind': 'network', 'configurable': false},
          {'name': 'comm', 'kind': 'selector', 'configurable': true},
          {
            'name': 'mqtt',
            'kind': 'service',
            'configurable': true,
            'fields': ['enable', 'host', 'port'],
          },
        ],
        'current': {'network': 'wifi'},
      }),
    );

    expect(result.sections, hasLength(5));
    final wifi = result.sections.first;
    expect(wifi.name, 'wifi');
    expect(wifi.kind, ConfigSectionKind.network);
    expect(wifi.configurable, isTrue);
    expect(wifi.scannable, isTrue);
    expect(wifi.fields, ['ssid', 'password', 'bssid']);
    // Missing scannable defaults false; configurable=false is read-only.
    final cellular = result.sections[1];
    expect(cellular.scannable, isFalse);
    final ethernet = result.sections[2];
    expect(ethernet.configurable, isFalse);
    expect(ethernet.fields, isEmpty);
    expect(result.sections[3].kind, ConfigSectionKind.selector);
    expect(result.sections[4].kind, ConfigSectionKind.service);
    expect(result.currentNetwork, 'wifi');
  });

  test('current.network is null for an unconfigured device', () {
    final result = CapabilitiesResult.fromResponse(
      okResponse({
        'sections': [],
        'current': {'network': null},
      }),
    );
    expect(result.currentNetwork, isNull);
  });

  test('missing current gives null currentNetwork', () {
    final result = CapabilitiesResult.fromResponse(
      okResponse({'sections': []}),
    );
    expect(result.currentNetwork, isNull);
  });

  test('unknown section names pass through for UI fallback', () {
    final result = CapabilitiesResult.fromResponse(
      okResponse({
        'sections': [
          {
            'name': 'lte_backup',
            'kind': 'network',
            'configurable': true,
          },
        ],
      }),
    );
    expect(result.sections.single.name, 'lte_backup');
  });

  group('shape violations throw capabilities_shape', () {
    void expectShapeError(Map<String, Object?> data, String message) {
      expect(
        () => CapabilitiesResult.fromResponse(okResponse(data)),
        throwsA(
          isA<ProvSessionException>()
              .having((error) => error.reason, 'reason', 'capabilities_shape')
              .having((error) => error.message, 'message', message),
        ),
      );
    }

    test('missing sections', () {
      expectShapeError({}, 'sections must be an array');
    });

    test('section entry is not an object', () {
      expectShapeError({
        'sections': ['wifi'],
      }, 'section entry must be an object');
    });

    test('unknown kind', () {
      expectShapeError({
        'sections': [
          {'name': 'x', 'kind': 'mystery', 'configurable': true},
        ],
      }, 'unknown kind: mystery');
    });

    test('configurable is not bool', () {
      expectShapeError({
        'sections': [
          {'name': 'x', 'kind': 'network', 'configurable': 'yes'},
        ],
      }, 'configurable must be a boolean');
    });

    test('fields is not a string array', () {
      expectShapeError({
        'sections': [
          {
            'name': 'x',
            'kind': 'network',
            'configurable': true,
            'fields': [1]
          },
        ],
      }, 'fields must be an array of strings');
    });
  });

  test('failed response throws capabilities_error', () {
    final response = ProvResponse(
      id: 2,
      opName: 'communication.capabilities.result',
      ok: false,
      error: const ProvError(
        codeName: 'UNSUPPORTED_OPERATION',
        message: 'not implemented',
      ),
    );
    expect(
      () => CapabilitiesResult.fromResponse(response),
      throwsA(
        isA<ProvSessionException>()
            .having((error) => error.reason, 'reason', 'capabilities_error'),
      ),
    );
  });

  test('accepts documented response op without the get suffix', () {
    final response = ProvResponse(
      id: 2,
      opName: 'communication.capabilities.result',
      ok: true,
      data: const {'sections': []},
    );
    expect(
      () => CapabilitiesResult.fromResponse(response),
      returnsNormally,
    );
  });

  test('mismatched op throws capabilities_op', () {
    final response = ProvResponse(
      id: 2,
      opName: 'device.info.result',
      ok: true,
      data: const {'sections': []},
    );
    expect(
      () => CapabilitiesResult.fromResponse(response),
      throwsA(
        isA<ProvSessionException>()
            .having((error) => error.reason, 'reason', 'capabilities_op'),
      ),
    );
  });

  test('section-kind lookup handles known and unknown values', () {
    expect(configSectionKindFromWire('network'), ConfigSectionKind.network);
    expect(configSectionKindFromWire('selector'), ConfigSectionKind.selector);
    expect(configSectionKindFromWire('service'), ConfigSectionKind.service);
    expect(configSectionKindFromWire('mesh'), isNull);
  });
}
