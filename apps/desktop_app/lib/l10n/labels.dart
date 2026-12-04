import 'package:communication_domain/communication_domain.dart';

import 'app_localizations.dart';

/// Maps navigation groups, items, and page titles to ARB copy. Page titles reuse
/// navigation labels to keep translations consistent.
extension NavL10n on AppLocalizations {
  String groupLabel(String key) => switch (key) {
        'navGroupFlow' => navGroupFlow,
        'navGroupConfig' => navGroupConfig,
        'navGroupDeliver' => navGroupDeliver,
        _ => key,
      };

  String navLabel(String id) => switch (id) {
        'selfcheck' => navSelfcheck,
        'scan' => navScan,
        'empty' => navEmpty,
        'guide' => navGuide,
        'connect' => navConnect,
        'caps' => navCaps,
        'wifi' => navWifi,
        'cat1' => navCat1,
        'svc' => navSvc,
        'deliver' => navDeliver,
        'result' => navResult,
        'history' => navHistory,
        'settings' => navSettings,
        _ => id,
      };

  /// Product-facing section name (wire names stay visible in the mono field
  /// lines so the protocol vocabulary is not hidden from engineers).
  String sectionLabel(String name) => switch (name) {
        'wifi' => secWifi,
        'cellular' => secCellular,
        'halow' => secHalow,
        'ethernet' => secEthernet,
        'comm' => secComm,
        'mqtt' => secMqtt,
        'webhook' => secWebhook,
        _ => name,
      };

  /// Form field label by wire field name (docs/ct-config-schema.md).
  String fieldLabel(String field) => switch (field) {
        'ssid' => formFieldSsid,
        'password' => formFieldPassword,
        'bssid' => formFieldBssid,
        'apn' => formFieldApn,
        'username' => formFieldUsername,
        'pin' => formFieldPin,
        'auth' => formFieldAuth,
        'roaming' => formFieldRoaming,
        'country' => formFieldCountry,
        'type' => formFieldType,
        'enable' => formFieldEnable,
        'host' => formFieldHost,
        'port' => formFieldPort,
        'client_id' => formFieldClientId,
        'tls' => formFieldTls,
        'topic' => formFieldTopic,
        'qos' => formFieldQos,
        'url' => formFieldUrl,
        'secret' => formFieldSecret,
        'header' => formFieldHeader,
        'ip_mode' => formFieldIpMode,
        'ip' => formFieldIp,
        'gateway' => formFieldGateway,
        'netmask' => formFieldNetmask,
        _ => field,
      };

  /// Validation problem text for one field (field name kept for context).
  String problemLabel(FieldProblemCode code, String field) => switch (code) {
        FieldProblemCode.required => problemRequired(field),
        FieldProblemCode.tooShort => problemTooShort(field),
        FieldProblemCode.tooLong => problemTooLong(field),
        FieldProblemCode.invalidFormat => problemInvalidFormat(field),
        FieldProblemCode.invalidValue => problemInvalidValue(field),
        FieldProblemCode.notDeclared => problemNotDeclared(field),
      };
}
