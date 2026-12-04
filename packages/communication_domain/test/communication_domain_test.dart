import 'package:communication_domain/communication_domain.dart';
import 'package:test/test.dart';

void main() {
  test('four communication modes remain distinct from discovery channels', () {
    expect(CommunicationMode.values.length, 4);
    expect(CommunicationMode.wifi.name, 'wifi');
  });

  test('section types carry their wire section names', () {
    const s = WifiSection(ssid: 'Office-2.4G', password: 'example-password');
    expect(s.name, 'wifi');
    expect(
        WebhookSection(enable: true, url: 'https://ops.example.com/hooks').name,
        'webhook');
  });
}
