/// Envelope vectors cover shapes, six operations, nine errors, and malformed input.
/// jsonText matches protocol examples for both NE101 and NE301.
library;

import 'dart:convert';

/// Envelope vector; null expect marks invalid input described by invalidReason.
final class EnvelopeVector {
  const EnvelopeVector({
    required this.id,
    required this.description,
    required this.jsonText,
    this.expect,
    this.invalidReason,
  });

  final String id;
  final String description;
  final String jsonText;
  final Map<String, Object?>? expect;

  /// Invalid-input reasons: BOM, nonobject root, floating-point integer syntax, and
  /// trailing data. Values are stable across endpoints; see vectors with null expect.
  final String? invalidReason;

  List<int> get wireBytes => utf8.encode(jsonText);
}

final List<EnvelopeVector> kEnvelopeVectors = [
  // ---- Requests for all six operations ----
  EnvelopeVector(
    id: 'env-req-device-info',
    description: 'Device information request',
    jsonText: '{"id":1,"op":"device.info.get","data":{}}',
    expect: const {'kind': 'request', 'id': 1, 'op': 'device.info.get', 'data': {}},
  ),
  EnvelopeVector(
    id: 'env-req-capabilities',
    description: 'Capability request from the protocol envelope example',
    jsonText: '{"id":12,"op":"communication.capabilities.get","data":{}}',
    expect: const {'kind': 'request', 'id': 12, 'op': 'communication.capabilities.get', 'data': {}},
  ),
  EnvelopeVector(
    id: 'env-req-scan',
    description: 'First network scan request omits cursor',
    jsonText: '{"id":3,"op":"communication.scan","data":{"section":"wifi"}}',
    expect: const {
      'kind': 'request',
      'id': 3,
      'op': 'communication.scan',
      'data': {'section': 'wifi'},
    },
  ),
  EnvelopeVector(
    id: 'env-req-scan-cursor',
    description: 'Network scan request with opaque pagination cursor',
    jsonText: '{"id":4,"op":"communication.scan","data":{"section":"wifi","cursor":"opaque-1"}}',
    expect: const {
      'kind': 'request',
      'id': 4,
      'op': 'communication.scan',
      'data': {'section': 'wifi', 'cursor': 'opaque-1'},
    },
  ),
  EnvelopeVector(
    id: 'env-req-config-set-multi',
    description: 'Multi-section config.set request for Wi-Fi and MQTT',
    jsonText: '{"id":20,"op":"config.set","data":{"wifi":{"ssid":"Office-2.4G","password":"example-password"},'
        '"mqtt":{"enable":true,"host":"mqtt.example.com","port":8883,"username":"device",'
        '"password":"example-secret","tls":true}}}',
    expect: const {
      'kind': 'request',
      'id': 20,
      'op': 'config.set',
      'data': {
        'wifi': {'ssid': 'Office-2.4G', 'password': 'example-password'},
        'mqtt': {
          'enable': true,
          'host': 'mqtt.example.com',
          'port': 8883,
          'username': 'device',
          'password': 'example-secret',
          'tls': true,
        },
      },
    },
  ),
  EnvelopeVector(
    id: 'env-req-config-get',
    description: 'Optional config.get request',
    jsonText: '{"id":21,"op":"config.get","data":{}}',
    expect: const {'kind': 'request', 'id': 21, 'op': 'config.get', 'data': {}},
  ),
  EnvelopeVector(
    id: 'env-req-session-close',
    description: 'session.close request',
    jsonText: '{"id":32,"op":"session.close","data":{}}',
    expect: const {'kind': 'request', 'id': 32, 'op': 'session.close', 'data': {}},
  ),

  // ---- Successful responses ----
  EnvelopeVector(
    id: 'env-resp-device-info-ne101',
    description: 'NE101 battery-powered device information response',
    jsonText: '{"id":1,"op":"device.info.result","ok":true,"data":{"device_name":"NE101-A1B2C3",'
        '"serial_number":"NE101202610270001","model":"NE101","firmware":"1.8.0",'
        '"power":["battery"],"protocol_version":1}}',
    expect: const {
      'kind': 'response',
      'id': 1,
      'op': 'device.info.result',
      'ok': true,
      'data': {
        'device_name': 'NE101-A1B2C3',
        'serial_number': 'NE101202610270001',
        'model': 'NE101',
        'firmware': '1.8.0',
        'power': ['battery'],
        'protocol_version': 1,
      },
    },
  ),
  EnvelopeVector(
    id: 'env-resp-device-info-ne301',
    description: 'NE301 externally powered device information response',
    jsonText: '{"id":1,"op":"device.info.result","ok":true,"data":{"device_name":"NE301-84C102",'
        '"serial_number":"NE301202610270001","model":"NE301","firmware":"1.8.0",'
        '"power":["external"],"protocol_version":1}}',
    expect: const {
      'kind': 'response',
      'id': 1,
      'op': 'device.info.result',
      'ok': true,
      'data': {
        'device_name': 'NE301-84C102',
        'serial_number': 'NE301202610270001',
        'model': 'NE301',
        'firmware': '1.8.0',
        'power': ['external'],
        'protocol_version': 1,
      },
    },
  ),
  EnvelopeVector(
    id: 'env-resp-capabilities-ne301',
    description: 'NE301 capability response including comm',
    jsonText: '{"id":2,"op":"communication.capabilities.result","ok":true,"data":{"sections":['
        '{"name":"wifi","kind":"network","configurable":true,"scannable":true,"fields":["ssid","password","bssid"]},'
        '{"name":"cellular","kind":"network","configurable":true,"fields":["apn","username","password","pin","auth","roaming"]},'
        '{"name":"halow","kind":"network","configurable":true,"scannable":true,"fields":["ssid","password","country"]},'
        '{"name":"ethernet","kind":"network","configurable":false,"fields":[]},'
        '{"name":"comm","kind":"selector","configurable":true,"fields":["type"]},'
        '{"name":"mqtt","kind":"service","configurable":true,"fields":["enable","host","port","client_id","username","password","tls","topic","qos"]},'
        '{"name":"webhook","kind":"service","configurable":true,"fields":["enable","url","secret","header"]}],'
        '"current":{"network":"wifi"}}}',
    expect: const {
      'kind': 'response',
      'id': 2,
      'op': 'communication.capabilities.result',
      'ok': true,
      'data': {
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
            'fields': ['apn', 'username', 'password', 'pin', 'auth', 'roaming'],
          },
          {
            'name': 'halow',
            'kind': 'network',
            'configurable': true,
            'scannable': true,
            'fields': ['ssid', 'password', 'country'],
          },
          {'name': 'ethernet', 'kind': 'network', 'configurable': false, 'fields': []},
          {'name': 'comm', 'kind': 'selector', 'configurable': true, 'fields': ['type']},
          {
            'name': 'mqtt',
            'kind': 'service',
            'configurable': true,
            'fields': ['enable', 'host', 'port', 'client_id', 'username', 'password', 'tls', 'topic', 'qos'],
          },
          {
            'name': 'webhook',
            'kind': 'service',
            'configurable': true,
            'fields': ['enable', 'url', 'secret', 'header'],
          },
        ],
        'current': {'network': 'wifi'},
      },
    },
  ),
  EnvelopeVector(
    id: 'env-resp-capabilities-ne101',
    description: 'NE101 capabilities omit comm, Wi-Fi bssid, and cellular roaming',
    jsonText: '{"id":2,"op":"communication.capabilities.result","ok":true,"data":{"sections":['
        '{"name":"wifi","kind":"network","configurable":true,"scannable":true,"fields":["ssid","password"]},'
        '{"name":"cellular","kind":"network","configurable":true,"fields":["apn","username","password","pin","auth"]},'
        '{"name":"mqtt","kind":"service","configurable":true,"fields":["enable","host","port","client_id","username","password","tls","topic","qos"]},'
        '{"name":"webhook","kind":"service","configurable":true,"fields":["enable","url","secret","header"]}],'
        '"current":null}}',
    expect: const {
      'kind': 'response',
      'id': 2,
      'op': 'communication.capabilities.result',
      'ok': true,
      'data': {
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
            'fields': ['enable', 'host', 'port', 'client_id', 'username', 'password', 'tls', 'topic', 'qos'],
          },
          {
            'name': 'webhook',
            'kind': 'service',
            'configurable': true,
            'fields': ['enable', 'url', 'secret', 'header'],
          },
        ],
        'current': null,
      },
    },
  ),
  EnvelopeVector(
    id: 'env-resp-scan-page1',
    description: 'First scan page with more=true and next-page cursor',
    jsonText: '{"id":3,"op":"communication.scan.result","ok":true,"data":{"section":"wifi",'
        '"items":[{"network_id":"Office-2.4G","display_name":"Office-2.4G","signal":-48,"channel":6}],'
        '"more":true,"cursor":"opaque-2"}}',
    expect: const {
      'kind': 'response',
      'id': 3,
      'op': 'communication.scan.result',
      'ok': true,
      'data': {
        'section': 'wifi',
        'items': [
          {'network_id': 'Office-2.4G', 'display_name': 'Office-2.4G', 'signal': -48, 'channel': 6},
        ],
        'more': true,
        'cursor': 'opaque-2',
      },
    },
  ),
  EnvelopeVector(
    id: 'env-resp-scan-page-last',
    description: 'Final scan page with more=false and empty cursor',
    jsonText: '{"id":4,"op":"communication.scan.result","ok":true,"data":{"section":"wifi",'
        '"items":[{"network_id":"Lab-5G","display_name":"Lab-5G","signal":-71,"channel":36}],'
        '"more":false,"cursor":""}}',
    expect: const {
      'kind': 'response',
      'id': 4,
      'op': 'communication.scan.result',
      'ok': true,
      'data': {
        'section': 'wifi',
        'items': [
          {'network_id': 'Lab-5G', 'display_name': 'Lab-5G', 'signal': -71, 'channel': 36},
        ],
        'more': false,
        'cursor': '',
      },
    },
  ),
  EnvelopeVector(
    id: 'env-resp-config-set',
    description: 'Successful multi-section write with display-only reconnect hint',
    jsonText: '{"id":20,"op":"config.set.result","ok":true,"data":{"stored":["wifi","mqtt"],"apply":"reconnect"}}',
    expect: const {
      'kind': 'response',
      'id': 20,
      'op': 'config.set.result',
      'ok': true,
      'data': {
        'stored': ['wifi', 'mqtt'],
        'apply': 'reconnect',
      },
    },
  ),
  EnvelopeVector(
    id: 'env-resp-config-get',
    description: 'config.get maps sections to stored values with device-defined password masking',
    jsonText: '{"id":21,"op":"config.get.result","ok":true,"data":{"wifi":{"ssid":"Office-2.4G",'
        '"password":"********"}}}',
    expect: const {
      'kind': 'response',
      'id': 21,
      'op': 'config.get.result',
      'ok': true,
      'data': {
        'wifi': {'ssid': 'Office-2.4G', 'password': '********'},
      },
    },
  ),
  EnvelopeVector(
    id: 'env-resp-session-close',
    description: 'session.close succeeds before the server disconnects',
    jsonText: '{"id":32,"op":"session.close.result","ok":true,"data":{}}',
    expect: const {'kind': 'response', 'id': 32, 'op': 'session.close.result', 'ok': true, 'data': {}},
  ),

  // ---- Failed responses, one per error code ----
  EnvelopeVector(
    id: 'env-err-unsupported-operation',
    description: 'UNSUPPORTED_OPERATION for unsupported config.get',
    jsonText: '{"id":21,"op":"config.get.result","ok":false,"error":{"code":"UNSUPPORTED_OPERATION",'
        '"message":"operation is not supported"}}',
    expect: const {
      'kind': 'response',
      'id': 21,
      'op': 'config.get.result',
      'ok': false,
      'error': {'code': 'UNSUPPORTED_OPERATION'},
    },
  ),
  EnvelopeVector(
    id: 'env-err-busy',
    description: 'BUSY for a network scan during storage',
    jsonText: '{"id":3,"op":"communication.scan.result","ok":false,"error":{"code":"BUSY",'
        '"message":"writing configuration"}}',
    expect: const {
      'kind': 'response',
      'id': 3,
      'op': 'communication.scan.result',
      'ok': false,
      'error': {'code': 'BUSY'},
    },
  ),
  EnvelopeVector(
    id: 'env-err-section-not-supported',
    description: 'SECTION_NOT_SUPPORTED for read-only Ethernet or undeclared sections',
    jsonText: '{"id":20,"op":"config.set.result","ok":false,"error":{"code":"SECTION_NOT_SUPPORTED",'
        '"message":"section ethernet is not configurable"}}',
    expect: const {
      'kind': 'response',
      'id': 20,
      'op': 'config.set.result',
      'ok': false,
      'error': {'code': 'SECTION_NOT_SUPPORTED'},
    },
  ),
  EnvelopeVector(
    id: 'env-err-field-not-supported',
    description: 'FIELD_NOT_SUPPORTED for NE101 Wi-Fi bssid',
    jsonText: '{"id":20,"op":"config.set.result","ok":false,"error":{"code":"FIELD_NOT_SUPPORTED",'
        '"message":"field wifi.bssid is not declared"}}',
    expect: const {
      'kind': 'response',
      'id': 20,
      'op': 'config.set.result',
      'ok': false,
      'error': {'code': 'FIELD_NOT_SUPPORTED'},
    },
  ),
  EnvelopeVector(
    id: 'env-err-invalid-argument',
    description: 'INVALID_ARGUMENT for an invalid field type, range, or combination',
    jsonText: '{"id":20,"op":"config.set.result","ok":false,"error":{"code":"INVALID_ARGUMENT",'
        '"message":"mqtt.port out of range"}}',
    expect: const {
      'kind': 'response',
      'id': 20,
      'op': 'config.set.result',
      'ok': false,
      'error': {'code': 'INVALID_ARGUMENT'},
    },
  ),
  EnvelopeVector(
    id: 'env-err-storage-failed',
    description: 'STORAGE_FAILED leaves all sections unchanged',
    jsonText: '{"id":20,"op":"config.set.result","ok":false,"error":{"code":"STORAGE_FAILED",'
        '"message":"nvs commit failed"}}',
    expect: const {
      'kind': 'response',
      'id': 20,
      'op': 'config.set.result',
      'ok': false,
      'error': {'code': 'STORAGE_FAILED'},
    },
  ),
  EnvelopeVector(
    id: 'env-err-internal-error',
    description: 'INTERNAL_ERROR for an unclassified device failure',
    jsonText: '{"id":1,"op":"device.info.result","ok":false,"error":{"code":"INTERNAL_ERROR",'
        '"message":"unexpected"}}',
    expect: const {
      'kind': 'response',
      'id': 1,
      'op': 'device.info.result',
      'ok': false,
      'error': {'code': 'INTERNAL_ERROR'},
    },
  ),
  EnvelopeVector(
    id: 'env-err-unsupported-version',
    description: 'UNSUPPORTED_VERSION for an unsupported protocol version',
    jsonText: '{"id":1,"op":"device.info.result","ok":false,"error":{"code":"UNSUPPORTED_VERSION",'
        '"message":"protocol version not supported"}}',
    expect: const {
      'kind': 'response',
      'id': 1,
      'op': 'device.info.result',
      'ok': false,
      'error': {'code': 'UNSUPPORTED_VERSION'},
    },
  ),
  EnvelopeVector(
    id: 'env-err-invalid-message',
    description: 'INVALID_MESSAGE for invalid JSON or envelope',
    jsonText: '{"id":1,"op":"device.info.result","ok":false,"error":{"code":"INVALID_MESSAGE",'
        '"message":"malformed envelope"}}',
    expect: const {
      'kind': 'response',
      'id': 1,
      'op': 'device.info.result',
      'ok': false,
      'error': {'code': 'INVALID_MESSAGE'},
    },
  ),

  // ---- Async events and invalid inputs ----
  EnvelopeVector(
    id: 'env-event-protocol-error',
    description: 'protocol.error is the only async event and uses monotonic seq',
    jsonText: '{"seq":8,"event":"protocol.error","data":{}}',
    expect: const {'kind': 'event', 'seq': 8, 'event': 'protocol.error', 'data': {}},
  ),
  EnvelopeVector(
    id: 'env-unknown-op-request',
    description: 'Unknown operation can be sent; server should report UNSUPPORTED_OPERATION',
    jsonText: '{"id":99,"op":"device.reboot","data":{}}',
    expect: const {'kind': 'request', 'id': 99, 'op': 'device.reboot', 'data': {}},
  ),
  EnvelopeVector(
    id: 'env-unmatched-response-id',
    description: 'Uncorrelated response ID must be ignored by the client',
    jsonText: '{"id":77,"op":"device.info.result","ok":true,"data":{}}',
    expect: const {'kind': 'response', 'id': 77, 'op': 'device.info.result', 'ok': true, 'ignore': true},
  ),
  EnvelopeVector(
    id: 'env-invalid-bom',
    description: 'Invalid UTF-8 BOM prefix',
    jsonText: '﻿{"id":1,"op":"device.info.get","data":{}}',
    invalidReason: 'bom',
  ),
  EnvelopeVector(
    id: 'env-invalid-not-object',
    description: 'Invalid nonobject root',
    jsonText: '[1,2,3]',
    invalidReason: 'not_object',
  ),
  EnvelopeVector(
    id: 'env-invalid-float-int',
    description: 'Invalid floating-point representation of an integer',
    jsonText: '{"id":12.5,"op":"communication.capabilities.get","data":{}}',
    invalidReason: 'float_int',
  ),
  EnvelopeVector(
    id: 'env-invalid-trailing-garbage',
    description: 'Invalid trailing content after valid JSON',
    jsonText: '{"id":1,"op":"device.info.get","data":{}} extra',
    invalidReason: 'trailing_garbage',
  ),
];
