// Unit tests for device web URL validation before OS browser launch.
library;

import 'package:desktop_app/services/device_web_opener.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('isSafeDeviceWebUrl accepts plain HTTP and HTTPS device URLs', () {
    expect(isSafeDeviceWebUrl(Uri.parse('http://192.168.1.1/')), isTrue);
    expect(isSafeDeviceWebUrl(Uri.parse('https://192.168.10.10/')), isTrue);
    expect(isSafeDeviceWebUrl(Uri.parse('https://10.0.0.1:8443/app')), isTrue);
  });

  test('isSafeDeviceWebUrl rejects non-HTTP schemes, userinfo, and shell chars', () {
    for (final raw in [
      'file:///etc/passwd',
      'javascript:alert(1)',
      'ms-settings:network-wifi',
      'https://192.168.1.1@evil.example/',
      'https://127.0.0.1/?a=1&calc.exe',
      'https://127.0.0.1/?a=1|whoami',
      'https://127.0.0.1/;id',
    ]) {
      expect(isSafeDeviceWebUrl(Uri.parse(raw)), isFalse, reason: raw);
    }
  });

  test('openDeviceWebPage refuses unsafe URLs without shelling out', () async {
    expect(
      await openDeviceWebPage(Uri.parse('https://127.0.0.1/?a=1&calc.exe')),
      isFalse,
    );
    expect(await openDeviceWebPage(Uri.parse('file:///tmp/test')), isFalse);
  });
}
