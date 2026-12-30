/// Guides macOS users to System Settings -> Privacy & Security -> Local
/// Network when CT-Disc multicast membership is blocked by macOS Local Network
/// Privacy. Injectable so widget tests observe the launch without shelling out.
library;

import 'dart:io';

/// Launches the macOS Local Network privacy settings pane; returns whether
/// the launch command succeeded.
typedef LocalNetworkSettingsOpener = Future<bool> Function();

/// URL scheme for macOS System Settings -> Privacy & Security -> Local Network.
const String kMacLocalNetworkSettingsPane =
    'x-apple.systempreferences:com.apple.preference.security'
    '?Privacy_LocalNetwork';

/// Opens the Local Network privacy pane on macOS; other platforms return false.
Future<bool> openLocalNetworkSettings() async {
  if (!Platform.isMacOS) return false;
  try {
    final result = await Process.run('open', const [
      kMacLocalNetworkSettingsPane,
    ]);
    return result.exitCode == 0;
  } catch (_) {
    return false;
  }
}
