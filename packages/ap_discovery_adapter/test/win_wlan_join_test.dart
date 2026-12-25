// Pure join tests cover x64 struct layout, open-network profile XML, and
// candidateId-to-SSID mapping. Windows hardware checks cover actual wlanapi calls.
library;

import 'dart:ffi';

import 'package:ap_discovery_adapter/ap_discovery_adapter.dart';
import 'package:test/test.dart';

void main() {
  group('wlanapi enum pins (wlanapitypes.h)', () {
    // The bench hit WlanConnect rc=87 when temporary_profile was misread
    // as 2: that is discovery_secure, an OS-reserved mode that demands a
    // BSSID list. Pin the enum so the value never drifts again.
    test('connection mode: profile=0, temporary_profile=1', () {
      expect(kWlanConnectionModeProfile, 0);
      expect(kWlanConnectionModeTemporaryProfile, 1);
    });

    // autoconf_start..interface_state occupy 0-6; querying anything lower
    // than 7 returns a different payload than WLAN_CONNECTION_ATTRIBUTES.
    test('current_connection query opcode is 7', () {
      expect(kWlanOpcodeCurrentConnection, 7);
    });
  });

  group('FFI struct layout pins (x64)', () {
    // wlanapitypes.h: mode at 0, strProfile at 8, two pointers, then two enums.
    test('WLAN_CONNECTION_PARAMETERS sizeof 40', () {
      expect(sizeOf<WlanConnectionParameters>(), 40);
    });

    // isState@0 mode@4 profileName@8(512) ssid@524(32) … reason@576.
    test('WLAN_CONNECTION_ATTRIBUTES sizeof 580', () {
      expect(sizeOf<WlanConnectionAttributes>(), 580);
    });
  });

  group('openNetworkProfileXml', () {
    test('emits an open infrastructure profile naming the SSID', () {
      final xml = openNetworkProfileXml('NE101-P_BBC6DC');
      expect(xml, contains('<name>NE101-P_BBC6DC</name>'));
      expect(xml, contains('<authentication>open</authentication>'));
      expect(xml, contains('<encryption>none</encryption>'));
      expect(xml, contains('<connectionType>ESS</connectionType>'));
      // An open-network profile must never contain a shared-key element.
      expect(xml.contains('sharedKey'), isFalse);
      expect(xml.contains('keyMaterial'), isFalse);
    });

    test('escapes XML metacharacters in the SSID', () {
      final xml = openNetworkProfileXml('A&B<C>"D"');
      expect(xml, contains('<name>A&amp;B&lt;C&gt;&quot;D&quot;</name>'));
    });
  });

  group('wpa2PskNetworkProfileXml', () {
    test('emits a WPA2-PSK profile carrying the passphrase', () {
      final xml = wpa2PskNetworkProfileXml('EK410_A1B2C3', '12345678');
      expect(xml, contains('<name>EK410_A1B2C3</name>'));
      expect(xml, contains('<authentication>WPA2PSK</authentication>'));
      expect(xml, contains('<encryption>AES</encryption>'));
      expect(
        xml,
        contains(
          '<sharedKey><keyType>passPhrase</keyType>'
          '<protected>false</protected>'
          '<keyMaterial>12345678</keyMaterial></sharedKey>',
        ),
      );
    });

    test('escapes metacharacters in both SSID and passphrase', () {
      final xml = wpa2PskNetworkProfileXml('A&B', '1<2>&"');
      expect(xml, contains('<name>A&amp;B</name>'));
      expect(xml, contains('<keyMaterial>1&lt;2&gt;&amp;&quot;</keyMaterial>'));
    });

    test('no open-profile artifacts leak into the WPA2 profile', () {
      final xml = wpa2PskNetworkProfileXml('EK410_A1B2C3', '12345678');
      expect(xml.contains('<authentication>open'), isFalse);
    });
  });

  group('networkProfileXml (dispatcher)', () {
    test('null password keeps the open profile', () {
      final xml = networkProfileXml('NE101-P_BBC6DC');
      expect(xml, contains('<authentication>open</authentication>'));
      expect(xml.contains('sharedKey'), isFalse);
    });

    test('a password switches to the WPA2-PSK profile', () {
      final xml = networkProfileXml('EK410_A1B2C3', password: '12345678');
      expect(xml, contains('<authentication>WPA2PSK</authentication>'));
      expect(xml, contains('<keyMaterial>12345678</keyMaterial>'));
    });
  });

  group('apSsidFromCandidateId', () {
    test('strips the ap: prefix', () {
      expect(apSsidFromCandidateId('ap:NE101-P_BBC6DC'), 'NE101-P_BBC6DC');
      expect(apSsidFromCandidateId('ap:CT-AP-A1B2C3'), 'CT-AP-A1B2C3');
    });

    test('returns null for non-AP ids (ble/ctdisc)', () {
      expect(apSsidFromCandidateId('ble:11:22:33:44:55:66'), isNull);
      expect(apSsidFromCandidateId('ctdisc:A1B2C3@Ethernet'), isNull);
    });
  });

  group('WlanRestorePoint', () {
    test('profileName null means plain disconnect on restore', () {
      const point = WlanRestorePoint(ssid: 'NE101-P_BBC6DC');
      expect(point.profileName, isNull);
      expect(point.ssid, 'NE101-P_BBC6DC');
    });
  });

  group('selectWlanInterfaceIndex', () {
    test('returns -1 when no interfaces exist', () {
      expect(selectWlanInterfaceIndex(const []), -1);
      expect(selectWlanInterfaceIndex(const [], wantedState: 1), -1);
    });

    test('finds the first interface matching wantedState across all adapters', () {
      // Index 0 is not_ready (0) or disconnected (4), index 1 is connected (1).
      expect(selectWlanInterfaceIndex(const [0, 1], wantedState: 1), 1);
      expect(selectWlanInterfaceIndex(const [4, 1], wantedState: 1), 1);
      expect(selectWlanInterfaceIndex(const [0, 4], wantedState: 1), -1);
    });

    test('without wantedState prefers connected, then ready, then index 0', () {
      expect(selectWlanInterfaceIndex(const [0, 4, 1]), 2);
      expect(selectWlanInterfaceIndex(const [0, 4]), 1);
      expect(selectWlanInterfaceIndex(const [0, 0]), 0);
    });
  });
}
