/// Open the device web console in the user's default browser after the
/// softAP join succeeds (web mode). Injectable so controller/widget tests
/// observe the launch without shelling out — same pattern as
/// [openWifiSettings].
library;

import 'dart:io';

/// Launches the device web page; returns whether the launch command
/// succeeded (the browser owns everything after that).
typedef DeviceWebOpener = Future<bool> Function(Uri url);

/// Returns true when [url] is a safe HTTP(S) device-console address.
///
/// Rejects non-HTTP(S) schemes, embedded credentials (userinfo), control
/// characters, whitespace, percent-encoding, and shell metacharacters
/// before passing the URL to OS launchers.
bool isSafeDeviceWebUrl(Uri url) {
  if (!url.isScheme('http') && !url.isScheme('https')) return false;
  if (url.host.isEmpty || url.userInfo.isNotEmpty) return false;
  final raw = url.toString();
  for (final codeUnit in raw.codeUnits) {
    if (codeUnit <= 0x20 || codeUnit >= 0x7F) return false;
  }
  return !RegExp(r'''[%&|;<>^`"'\\]''').hasMatch(raw);
}

/// Opens [url] in the default browser without invoking a command shell:
/// `rundll32 url.dll,FileProtocolHandler` on Windows, `open` on macOS.
/// Unsafe URLs and other platforms report false.
Future<bool> openDeviceWebPage(Uri url) async {
  if (!isSafeDeviceWebUrl(url)) return false;
  final target = url.toString();
  if (Platform.isWindows) {
    final result = await Process.run('rundll32', [
      'url.dll,FileProtocolHandler',
      target,
    ]);
    return result.exitCode == 0;
  }
  if (Platform.isMacOS) {
    final result = await Process.run('open', [target]);
    return result.exitCode == 0;
  }
  return false;
}
