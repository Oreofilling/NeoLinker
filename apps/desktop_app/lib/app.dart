import 'dart:async';

import 'package:flutter/material.dart';
import 'package:neolinker_ui/neolinker_ui.dart';

import 'l10n/app_localizations.dart';
import 'provisioning/provisioning_controller.dart';
import 'services/device_web_console.dart';
import 'services/mac_wlan.dart';
import 'services/device_web_opener.dart';
import 'services/host_probe.dart';
import 'services/local_network_settings_opener.dart';
import 'services/location_settings_opener.dart';
import 'services/settings_store.dart';
import 'services/wifi_settings_opener.dart';
import 'shell/shell.dart';

/// Application shell with sidebar navigation, theme and language toggles, and
/// phase-driven pages. All UI copy comes from AppLocalizations.
///
/// The initial locale follows system preferences. User language and theme choices
/// persist across restarts. Tests can inject a controller and disable settings storage.
class NeoLinkerApp extends StatefulWidget {
  const NeoLinkerApp({
    super.key,
    this.controller,
    this.settings,
    this.wifiSettingsOpener,
    this.locationSettingsOpener,
    this.localNetworkSettingsOpener,
    this.isMacOs,
    this.hostProbe,
    this.consoleBrowserOpener,
  });

  /// Optional test controller; otherwise created and disposed with this widget.
  final ProvisioningController? controller;

  /// Settings storage; defaults to the platform path. Tests use [SettingsStore.none].
  final SettingsStore? settings;

  /// Injectable action for opening system Wi-Fi settings from the scan page.
  final WifiSettingsOpener? wifiSettingsOpener;

  /// Injectable action for opening macOS Location Services settings.
  final LocationSettingsOpener? locationSettingsOpener;

  /// Injectable action for opening macOS Local Network privacy settings.
  final LocalNetworkSettingsOpener? localNetworkSettingsOpener;

  /// Test override for macOS-specific scan guidance.
  final bool? isMacOs;

  /// Injectable LAN console probe and browser action for the scan page.
  final HostProbe? hostProbe;
  final DeviceWebOpener? consoleBrowserOpener;

  @override
  State<NeoLinkerApp> createState() => _NeoLinkerAppState();
}

class _NeoLinkerAppState extends State<NeoLinkerApp> {
  ThemeMode _mode = ThemeMode.light;
  // null follows the system locale; language and theme choices are persisted.
  Locale? _locale;
  ProvisioningController? _owned;
  late final SettingsStore _settings;

  ProvisioningController get _controller => widget.controller ?? _owned!;

  @override
  void initState() {
    super.initState();
    // Production assembly wires the WebView2 embed here (Windows-only;
    // null elsewhere keeps the browser hold panel) — the controller's own
    // default stays null so widget tests never touch a real WebView2.
    // Web mode therefore renders the console inside the connect page;
    // the system browser remains a manual fallback button there.
    // macOS assembly injects the CoreWLAN joiner the same way (null on
    // Windows, where the controller default stays WinWlanJoiner).
    _owned = widget.controller == null
        ? ProvisioningController(
            apJoiner: defaultMacApJoiner(),
            webConsoleBuilder: defaultWebConsoleBuilder(),
          )
        : null;
    _settings = widget.settings ?? SettingsStore();
    final stored = _settings.load();
    if (stored?.theme != null) _mode = stored!.theme!;
    _locale = stored?.locale;
  }

  @override
  void dispose() {
    _owned?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      onGenerateTitle: (_) => 'NeoLinker',
      debugShowCheckedModeBanner: false,
      theme: nlTheme(Brightness.light),
      darkTheme: nlTheme(Brightness.dark),
      themeMode: _mode,
      locale: _locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: AppShell(
        controller: _controller,
        dark: _mode == ThemeMode.dark,
        wifiSettingsOpener: widget.wifiSettingsOpener,
        locationSettingsOpener: widget.locationSettingsOpener,
        localNetworkSettingsOpener: widget.localNetworkSettingsOpener,
        isMacOs: widget.isMacOs,
        hostProbe: widget.hostProbe,
        consoleBrowserOpener: widget.consoleBrowserOpener,
        onToggleTheme: () {
          setState(
            () => _mode = _mode == ThemeMode.light
                ? ThemeMode.dark
                : ThemeMode.light,
          );
          _persist();
        },
        // v6: the button shows the CURRENT interface language (state, not
        // target; displaying another language here would be misleading);
        // tapping still swaps zh/en. The tooltip carries the action.
        langLabel: lookupAppLocalizations(_effectiveLocale).languageLabel,
        onToggleLocale: () {
          setState(
            () => _locale = _effectiveLocale.languageCode == 'zh'
                ? const Locale('en')
                : const Locale('zh'),
          );
          _persist();
        },
      ),
    );
  }

  /// Currently shown locale: the explicit choice, or the first supported
  /// match against the system preference list.
  Locale get _effectiveLocale =>
      _locale ??
      basicLocaleListResolution(
        WidgetsBinding.instance.platformDispatcher.locales,
        AppLocalizations.supportedLocales,
      );

  void _persist() {
    unawaited(_settings.save(AppSettings(theme: _mode, locale: _locale)));
  }
}
