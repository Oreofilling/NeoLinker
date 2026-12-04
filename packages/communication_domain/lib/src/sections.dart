/// Seven immutable configuration section types matching docs/ct-config-schema.md.
/// Nullable fields represent omitted user input and are skipped during serialization.
library;

/// Active network type, shared by comm.type and device descriptions.
enum CommunicationMode {
  wifi('wifi'),
  cat1('cellular'),
  wifiHalow('halow'),
  ethernet('ethernet');

  const CommunicationMode(this.wireName);

  /// Protocol wire name used by comm.type.
  final String wireName;
}

/// Base section type; name is the top-level config.set section key.
sealed class ConfigSection {
  const ConfigSection(this.name);
  final String name;
}

final class WifiSection extends ConfigSection {
  const WifiSection({required this.ssid, required this.password, this.bssid})
      : super('wifi');
  const WifiSection.empty() : this(ssid: '', password: '');

  /// 1-31 UTF-8 bytes; hidden networks accept a directly entered SSID.
  final String ssid;

  /// 8-63 bytes; empty means an open network and is omitted from payloads.
  final String password;

  /// Locks to a specific AP, only when bssid is declared by capabilities (NE301).
  final String? bssid;
}

final class CellularSection extends ConfigSection {
  const CellularSection({
    required this.apn,
    this.username,
    this.password,
    this.pin,
    this.auth,
    this.roaming,
  }) : super('cellular');
  const CellularSection.empty() : this(apn: '');

  /// 1-64 bytes; omit for automatic SIMs whose capabilities do not declare apn.
  final String apn;
  final String? username;
  final String? password;

  /// 4-8 decimal digits.
  final String? pin;

  /// none / pap / chap / pap_or_chap; defaults to none.
  final String? auth;

  /// Only for devices declaring roaming in capabilities (NE301).
  final bool? roaming;
}

final class HalowSection extends ConfigSection {
  const HalowSection({
    required this.ssid,
    required this.password,
    this.country,
  }) : super('halow');

  /// 1-32 bytes.
  final String ssid;

  /// 8-63 bytes; empty means an open network.
  final String password;

  /// Two uppercase country/region letters, such as CN or US.
  final String? country;
}

/// Ethernet/PoE IP mode: [ipMode] is 'dhcp' (plug and play) or 'static'
/// (which needs ip/gateway/netmask). A device that declares no fields gets
/// an empty section, i.e. DHCP.
final class EthernetSection extends ConfigSection {
  const EthernetSection({
    this.ipMode = 'dhcp',
    this.ip,
    this.gateway,
    this.netmask,
  }) : super('ethernet');

  /// 'dhcp' | 'static'.
  final String ipMode;
  final String? ip;
  final String? gateway;
  final String? netmask;
}

/// Active network selector; writing switches networks. type must name a declared
/// network section.
final class CommSection extends ConfigSection {
  const CommSection({required this.type}) : super('comm');
  final CommunicationMode type;
}

final class MqttSection extends ConfigSection {
  const MqttSection({
    required this.enable,
    required this.host,
    required this.port,
    this.clientId,
    this.username,
    this.password,
    this.tls,
    this.topic,
    this.qos,
  }) : super('mqtt');

  final bool enable;

  /// Domain name or IP literal, at most 128 bytes.
  final String host;

  /// 1..65535; 8883 is recommended with TLS.
  final int port;
  final String? clientId;
  final String? username;
  final String? password;
  final bool? tls;

  /// Data publishing topic; + and # wildcards are forbidden.
  final String? topic;

  /// 0..2, default 0.
  final int? qos;
}

final class WebhookSection extends ConfigSection {
  const WebhookSection({
    required this.enable,
    required this.url,
    this.secret,
    this.header,
  }) : super('webhook');

  final bool enable;

  /// Absolute HTTP/HTTPS URI, at most 256 bytes.
  final String url;

  /// Signing secret, only when declared by capabilities (NE301).
  final String? secret;

  /// Additional Key: Value header; omit unless declared by capabilities.
  final String? header;
}
