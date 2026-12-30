// Page smoke tests cover phase navigation, busy candidates, connection recovery, scan
// timeout, and capability section selection.
library;

import 'dart:async';
import 'dart:io';

import 'package:ap_discovery_adapter/ap_discovery_adapter.dart';
import 'package:ble_universal/ble_universal.dart';
import 'package:ct_disc_adapter/ct_disc_adapter.dart';
import 'package:ct_prov_core/ct_prov_core.dart' show ProvTransport;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:communication_domain/communication_domain.dart';
import 'package:neolinker_ui/neolinker_ui.dart';
import 'package:provisioning_session/provisioning_session.dart';

import 'package:desktop_app/app.dart';
import 'package:desktop_app/provisioning/provisioning_controller.dart';
import 'package:desktop_app/services/device_web_console.dart';
import 'package:desktop_app/services/device_web_opener.dart';
import 'package:desktop_app/services/environment_probe.dart';
import 'package:desktop_app/services/host_probe.dart';
import 'package:desktop_app/services/local_network_settings_opener.dart';
import 'package:desktop_app/services/location_settings_opener.dart';
import 'package:desktop_app/services/mac_wlan.dart'
    show MacLocationStatus;
import 'package:desktop_app/services/settings_store.dart';
import 'package:desktop_app/services/wifi_settings_opener.dart';
import 'package:desktop_app/shell/pages/connect_page.dart';
import 'package:desktop_app/shell/widgets/scan_radar.dart';

import 'provisioning_fakes.dart';
import 'package:desktop_app/l10n/app_localizations_zh.dart';

final _zh = AppLocalizationsZh();

ProvisioningController wiredController(
  FakeSource source,
  FakeCtDevice device, {
  Duration scanTimeout = const Duration(seconds: 20),
  Duration selfCheckHold = Duration.zero,
  Stream<bool> Function(String deviceId)? linkEvents,
  ApJoiner? apJoiner,
  ProvTransport Function(Uri endpoint)? apTransportFactory,
  DeviceWebOpener? webPageOpener,
  WebConsoleBuilder? webConsoleBuilder,
  Future<int> Function(CtSetNetworkRequest request)? ctDiscSetNetwork,
}) => ProvisioningController(
  environmentProbe: readyProbe(),
  discoverySource: source,
  establishPairing: (_) async {},
  connectChannel: (_, __) async => device,
  // Default empty stream: cases not exercising link loss never touch
  // the universal_ble static (no plugin in the test environment).
  linkEvents: linkEvents ?? ((_) => const Stream<bool>.empty()),
  apJoiner: apJoiner,
  apTransportFactory: apTransportFactory,
  webPageOpener: webPageOpener,
  webConsoleBuilder: webConsoleBuilder,
  ctDiscSetNetwork: ctDiscSetNetwork,
  scanTimeout: scanTimeout,
  selfCheckHold: selfCheckHold,
);

/// Pump individual frames to flush link microtasks; skeleton animations never settle.
Future<void> settle(WidgetTester tester, [int frames = 12]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

/// Pumps the app with an explicit Chinese system locale and disabled settings storage
/// to avoid writing actual application settings.
Future<void> pumpApp(
  WidgetTester tester,
  ProvisioningController controller, {
  SettingsStore? settings,
  WifiSettingsOpener? wifiSettingsOpener,
  LocationSettingsOpener? locationSettingsOpener,
  LocalNetworkSettingsOpener? localNetworkSettingsOpener,
  bool? isMacOs,
  HostProbe? hostProbe,
  DeviceWebOpener? consoleBrowserOpener,
}) async {
  // v7c: the scan page pins the QR strip at the bottom, so the scroll
  // viewport loses ~68px. Exercise a realistic desktop window (1280x900)
  // instead of the 800x600 default, where the first table row's connect
  // button would otherwise sit below the fold.
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  tester.platformDispatcher.localesTestValue = const [Locale('zh')];
  await tester.pumpWidget(
    NeoLinkerApp(
      controller: controller,
      settings: settings ?? SettingsStore.none(),
      wifiSettingsOpener: wifiSettingsOpener,
      locationSettingsOpener: locationSettingsOpener,
      localNetworkSettingsOpener: localNetworkSettingsOpener,
      isMacOs: isMacOs,
      hostProbe: hostProbe,
      consoleBrowserOpener: consoleBrowserOpener,
    ),
  );
}

void main() {
  testWidgets('self-check through device selection and connection into configuration', (tester) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final controller = wiredController(source, device);
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester); // Passing self-check automatically enters scanning.

    source.emit(sampleCandidate());
    await settle(tester);
    expect(controller.phase, SessionPhase.resultsAvailable);
    expect(find.text('NE101'), findsOneWidget);
    expect(find.text(_zh.scanSelect), findsOneWidget);
    // v6: healthy rows fill the status/last-seen cells (idle badge, just now).
    expect(find.text(_zh.scanIdle), findsOneWidget);
    expect(find.text(_zh.scanJustNow), findsOneWidget);

    await tester.tap(find.text(_zh.scanSelect));
    await settle(tester);
    expect(controller.phase, SessionPhase.choosingSections);
    expect(find.text('NE101-AABBCC'), findsOneWidget); // Session context bar.
    expect(find.text(_zh.secWifi), findsOneWidget); // Product-facing section label.
    expect(find.text(_zh.secCellular), findsOneWidget);
    expect(find.text(_zh.secMqtt), findsOneWidget);
    expect(find.text(_zh.capsNetworkNever), findsOneWidget); // Current network in the side panel.
    expect(find.text(_zh.topbarConnected), findsOneWidget); // Context bar connection badge.

    // The module list is the entry point; tapping Wi-Fi opens its form.
    await tester.tap(find.text(_zh.secWifi));
    await settle(tester);
    expect(controller.phase, SessionPhase.editingConfig);
    expect(controller.editingSections, ['wifi']);
    expect(find.text(_zh.cfgBackToModules), findsOneWidget); // Back link from the module form.
    expect(find.text(_zh.cfgRowEmpty), findsNothing); // Module forms have no list-row badges.
  });

  testWidgets('AP web flow opens a browser, holds the link, and restores Wi-Fi on disconnect', (tester) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final joiner = FakeApJoiner();
    final transport = FakeApTransport();
    final openedUrls = <Uri>[];
    final controller = wiredController(
      source,
      device,
      apJoiner: joiner,
      apTransportFactory: (_) => transport,
      webPageOpener: (url) async {
        openedUrls.add(url);
        return true;
      },
    );
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester);

    source.emit(
      sampleCandidate(candidateId: 'ap:NE101-P_BBC6DC')
          .copyWith(channels: const {DiscoveryChannel.accessPoint}),
    );
    await settle(tester);
    expect(controller.phase, SessionPhase.resultsAvailable);

    // AP row connect warns about the Wi-Fi drop first: two choices now —
    // the in-app config entry is hidden, web is the shipped AP path.
    await tester.tap(find.text(_zh.scanSelect));
    await settle(tester);
    expect(find.text(_zh.scanApDialogConfigure), findsNothing);
    expect(find.text(_zh.scanApDialogOpenWeb), findsOneWidget);

    await tester.tap(find.text(_zh.scanApDialogOpenWeb));
    await settle(tester);
    expect(controller.phase, SessionPhase.webBrowsing);
    expect(openedUrls, [Uri.parse('http://192.168.1.1/')]);

    // The connection page becomes a web hold panel with URL and disconnect action.
    expect(find.text(_zh.webHoldTitle), findsOneWidget);
    expect(find.text('http://192.168.1.1/'), findsOneWidget);
    expect(find.text(_zh.webHoldDisconnect), findsOneWidget);

    // Disconnect restores Wi-Fi and resumes scanning; advance past the window to drain
    // timers.
    await tester.tap(find.text(_zh.webHoldDisconnect));
    await settle(tester);
    expect(controller.phase, SessionPhase.scanning);
    expect(joiner.restores, hasLength(1));
    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
  });

  testWidgets('AP embedded flow opens a full-screen console and retains three card actions', (tester) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final joiner = FakeApJoiner();
    final transport = FakeApTransport();
    final openedUrls = <Uri>[];
    final controller = wiredController(
      source,
      device,
      apJoiner: joiner,
      apTransportFactory: (_) => transport,
      webPageOpener: (url) async {
        openedUrls.add(url);
        return true;
      },
      webConsoleBuilder: (url) => Text('embed-console:${url.host}'),
    );
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester);

    source.emit(
      sampleCandidate(candidateId: 'ap:NE101-P_BBC6DC')
          .copyWith(channels: const {DiscoveryChannel.accessPoint}),
    );
    await settle(tester);

    await tester.tap(find.text(_zh.scanSelect));
    await settle(tester);
    await tester.tap(find.text(_zh.scanApDialogOpenWeb));
    await settle(tester);
    expect(controller.phase, SessionPhase.webBrowsing);

    // After joining, embedded mode opens the same full-screen WebConsoleDialog as
    // NE503, with a URL and close action, without launching a browser.
    expect(openedUrls, isEmpty);
    expect(find.text('embed-console:192.168.1.1'), findsOneWidget);
    // The URL appears in the hold card as Text and dialog header as SelectableText.
    expect(find.text('http://192.168.1.1/'), findsNWidgets(2));

    // Closing leaves a hold card with title, URL, and console/browser/disconnect
    // actions. The embedded surface is confined to the dialog.
    await tester.tap(find.byIcon(Icons.close));
    await settle(tester);
    expect(find.text('embed-console:192.168.1.1'), findsNothing);
    expect(find.text(_zh.webHoldTitle), findsOneWidget);
    expect(find.text('http://192.168.1.1/'), findsOneWidget);
    expect(find.text(_zh.scanOpenConsole), findsOneWidget);
    expect(find.text(_zh.webHoldOpenBrowser), findsOneWidget);
    expect(find.text(_zh.webHoldDisconnect), findsOneWidget);

    // The management action reopens the same dialog.
    await tester.tap(find.text(_zh.scanOpenConsole));
    await settle(tester);
    expect(find.text('embed-console:192.168.1.1'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close));
    await settle(tester);

    // Browser fallback is an explicit user action.
    await tester.tap(find.text(_zh.webHoldOpenBrowser));
    await settle(tester);
    expect(openedUrls, [Uri.parse('http://192.168.1.1/')]);

    // Disconnect and restore share the browser-mode cleanup path.
    await tester.tap(find.text(_zh.webHoldDisconnect));
    await settle(tester);
    expect(controller.phase, SessionPhase.scanning);
    expect(joiner.restores, hasLength(1));
    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
  });

  testWidgets('hidden in-app provisioning entry leaves the CT-Prov flow reachable', (tester) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final joiner = FakeApJoiner();
    final transport = FakeApTransport();
    final controller = wiredController(
      source,
      device,
      apJoiner: joiner,
      apTransportFactory: (_) => transport,
      webPageOpener: (_) async => true,
    );
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester);

    final candidate = sampleCandidate(candidateId: 'ap:NE101-P_BBC6DC')
        .copyWith(channels: const {DiscoveryChannel.accessPoint});
    source.emit(candidate);
    await settle(tester);

    // The dialog button is hidden, so the CT-Prov chain is driven through
    // the controller directly (selectCandidate viaWeb: false) — the path
    // the button used to hand off to.
    await controller.selectCandidate(candidate, viaWeb: false);
    await settle(tester);

    // Capabilities load normally into the module list without opening a web page.
    expect(controller.phase, SessionPhase.choosingSections);
    expect(controller.webPageUrl, isNull);
    // Finish with a module form open and no pending scan window.
    await tester.tap(find.text(_zh.secWifi));
    await settle(tester);
    expect(controller.phase, SessionPhase.editingConfig);
  });

  testWidgets('busy candidates show a badge and cannot connect', (tester) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final controller = wiredController(source, device);
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester);

    source.emit(sampleCandidate(busy: true));
    await settle(tester);
    expect(controller.phase, SessionPhase.resultsAvailable);
    expect(find.text(_zh.scanBusy), findsOneWidget);

    await tester.tap(find.text(_zh.scanSelect));
    await settle(tester);
    // Busy devices must not enter the connection sequence (protocol section 4.2.2).
    expect(controller.phase, SessionPhase.resultsAvailable);

    // Results retain a three-second age sweep; rescan and advance to empty to drain
    // timers.
    await tester.tap(find.text(_zh.scanRescan));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
  });

  testWidgets('CT-Disc-only candidate without endpoint has no connection action', (tester) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final controller = wiredController(source, device);
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester);

    // AP-only rows can connect through softAP. Only CT-Disc rows without a supported
    // web endpoint lack a connection path.
    source.emit(
      sampleCandidate(
        candidateId: 'ctdisc:BBC6DC@Ethernet',
        modelHint: 'NE301',
      ).copyWith(channels: const {DiscoveryChannel.ctDisc}),
    );
    await settle(tester);
    expect(controller.phase, SessionPhase.resultsAvailable);
    // Row present with the CT-Disc channel chip, but no connect offer.
    expect(find.text('NE301'), findsOneWidget);
    expect(find.text('CT-Disc'), findsWidgets);
    expect(find.text(_zh.scanChannelPending), findsOneWidget);
    expect(find.text(_zh.scanSelect), findsNothing);

    // Rescan clears the registry; advance past the scan window to drain result sweep
    // timers.
    await tester.tap(find.text(_zh.scanRescan));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
  });

  testWidgets('CT-Disc host shows its IP and opens the embedded console', (tester) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final controller = wiredController(
      source,
      device,
      webConsoleBuilder: (url) => Text('embed-console:${url.host}'),
    );
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller, hostProbe: (_, __) async => true);
    await settle(tester);

    // An NE503 CT-Disc beacon with an IP supplies a LAN endpoint.
    source.emit(
      sampleCandidate(
        candidateId: 'ctdisc:AABBCC@Ethernet',
        modelHint: 'NE503',
        host: '192.168.93.72',
      ).copyWith(channels: const {DiscoveryChannel.ctDisc}),
    );
    await settle(tester);
    expect(controller.phase, SessionPhase.resultsAvailable);

    // The identity row shows MAC suffix and IP; its action uses the same Connect label.
    expect(find.text('NE503'), findsOneWidget);
    expect(find.text('AABBCC · 192.168.93.72'), findsOneWidget);
    expect(find.text(_zh.scanChannelPending), findsNothing);
    expect(find.text(_zh.scanSelect), findsOneWidget);

    // Connect opens the embedded console in a full-screen dialog over HTTPS port 443.
    await tester.tap(find.text(_zh.scanSelect));
    await settle(tester);
    expect(find.text('embed-console:192.168.93.72'), findsOneWidget);
    expect(find.text('https://192.168.93.72/'), findsOneWidget);

    // Close returns to the list; advance to empty so no timers remain.
    await tester.tap(find.byIcon(Icons.close));
    await settle(tester);
    expect(find.text('embed-console:192.168.93.72'), findsNothing);

    await tester.tap(find.text(_zh.scanRescan));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
  });

  testWidgets('unreachable NE503 offers browser fallback and retry recovery', (tester) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final openedUrls = <Uri>[];
    var reachable = false;
    final controller = wiredController(
      source,
      device,
      webConsoleBuilder: (url) => Text('embed-console:${url.host}'),
    );
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(
      tester,
      controller,
      hostProbe: (_, __) async => reachable,
      consoleBrowserOpener: (url) async {
        openedUrls.add(url);
        return true;
      },
    );
    await settle(tester);

    source.emit(
      sampleCandidate(
        candidateId: 'ctdisc:AABBCC@Ethernet',
        modelHint: 'NE503',
        host: '192.168.93.72',
      ).copyWith(channels: const {DiscoveryChannel.ctDisc}),
    );
    await settle(tester);

    // A failed probe shows the no-response panel with IP, retry, and browser fallback.
    await tester.tap(find.text(_zh.scanSelect));
    await settle(tester);
    expect(find.text('embed-console:192.168.93.72'), findsNothing);
    expect(find.text(_zh.webConsoleProbeTitle), findsOneWidget);
    expect(
      find.text(_zh.webConsoleProbeBody('192.168.93.72')),
      findsOneWidget,
    );
    expect(find.text(_zh.webConsoleRetry), findsOneWidget);
    expect(find.text(_zh.webHoldOpenBrowser), findsOneWidget);

    // The injected browser opener receives the same HTTPS endpoint.
    await tester.tap(find.text(_zh.webHoldOpenBrowser));
    await settle(tester);
    expect(openedUrls, [Uri.parse('https://192.168.93.72/')]);

    // Retry closes and reopens; a recovered probe enters the embedded console.
    reachable = true;
    await tester.tap(find.text(_zh.webConsoleRetry));
    await settle(tester);
    expect(find.text(_zh.webConsoleProbeTitle), findsNothing);
    expect(find.text('embed-console:192.168.93.72'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close));
    await settle(tester);
    await tester.tap(find.text(_zh.scanRescan));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
  });

  testWidgets('table model and channel filters compose and can be reset', (tester) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final controller = wiredController(source, device);
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester);

    source.emit(sampleCandidate(candidateId: 'ble:1', macSuffix: 'AAA001'));
    source.emit(
      sampleCandidate(
        candidateId: 'ble:2',
        macSuffix: 'AAA002',
        modelHint: 'NE301',
      ),
    );
    source.emit(
      sampleCandidate(
        candidateId: 'ble:3',
        macSuffix: 'BBB003',
        modelHint: 'NE301',
      ).copyWith(channels: const {DiscoveryChannel.accessPoint}),
    );
    await settle(tester);
    // Without filters, all three rows appear and no match badge is shown.
    expect(find.text('AAA001'), findsOneWidget);
    expect(find.text('AAA002'), findsOneWidget);
    expect(find.text('BBB003'), findsOneWidget);
    expect(find.text(_zh.scanFilterCount(1, 3)), findsNothing);

    // Select NE301 from the column menu; .last picks the overlay item rather than the
    // existing row label.
    await tester.tap(find.byKey(const Key('scan-model-filter')));
    await settle(tester);
    await tester.tap(find.text('NE301').last);
    await settle(tester);
    expect(find.text('AAA001'), findsNothing);
    expect(find.text('AAA002'), findsOneWidget);
    expect(find.text('BBB003'), findsOneWidget);
    expect(find.text(_zh.scanFilterCount(2, 3)), findsOneWidget);

    // Adding the AP channel filter leaves only the row matching both filters.
    await tester.tap(find.byKey(const Key('scan-channel-filter')));
    await settle(tester);
    await tester.tap(find.text('AP').last);
    await settle(tester);
    expect(find.text('BBB003'), findsOneWidget);
    expect(find.text('AAA002'), findsNothing);
    expect(find.text(_zh.scanFilterCount(1, 3)), findsOneWidget);

    // Reset the model filter; the AP channel filter remains active.
    await tester.tap(find.byKey(const Key('scan-model-filter')));
    await settle(tester);
    await tester.tap(find.text(_zh.scanFilterAllModels));
    await settle(tester);
    expect(find.text('AAA001'), findsNothing);
    expect(find.text('AAA002'), findsNothing);
    expect(find.text('BBB003'), findsOneWidget);
    expect(find.text(_zh.scanFilterCount(1, 3)), findsOneWidget);

    // NE101 and AP have no intersection: show an empty row and zero-match badge.
    await tester.tap(find.byKey(const Key('scan-model-filter')));
    await settle(tester);
    await tester.tap(find.text('NE101').last);
    await settle(tester);
    expect(find.text(_zh.scanNoMatch), findsOneWidget);
    expect(find.text(_zh.scanFilterCount(0, 3)), findsOneWidget);

    // Reset the channel filter while retaining the model filter.
    await tester.tap(find.byKey(const Key('scan-channel-filter')));
    await settle(tester);
    await tester.tap(find.text(_zh.scanFilterAllChannels));
    await settle(tester);
    expect(find.text('AAA001'), findsOneWidget);
    expect(find.text('BBB003'), findsNothing);
    expect(find.text(_zh.scanFilterCount(1, 3)), findsOneWidget);

    // Reset the model filter too; all rows return and the badge disappears.
    await tester.tap(find.byKey(const Key('scan-model-filter')));
    await settle(tester);
    await tester.tap(find.text(_zh.scanFilterAllModels));
    await settle(tester);
    expect(find.text('AAA001'), findsOneWidget);
    expect(find.text('AAA002'), findsOneWidget);
    expect(find.text('BBB003'), findsOneWidget);
    expect(find.text(_zh.scanFilterCount(1, 3)), findsNothing);

    // Stop the sweep timer with the same rescan/timeout cleanup as the busy test.
    await tester.tap(find.text(_zh.scanRescan));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
  });

  testWidgets('table pagination has eight rows and QR focus selects the target page', (tester) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final controller = wiredController(source, device);
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester);

    for (var i = 1; i <= 9; i++) {
      source.emit(
        sampleCandidate(
          candidateId: 'ble:$i',
          macSuffix: 'AAA00$i', // AAA001..AAA009 in registry arrival order.
        ),
      );
    }
    await settle(tester);
    // Page one shows eight rows and pagination; row nine is on the next page.
    expect(find.text('AAA008'), findsOneWidget);
    expect(find.text('AAA009'), findsNothing);
    expect(find.text(_zh.scanPageInfo(1, 2)), findsOneWidget);

    await tester.tap(find.text(_zh.scanNextPage));
    await settle(tester);
    expect(find.text('AAA001'), findsNothing);
    expect(find.text('AAA009'), findsOneWidget);
    expect(find.text(_zh.scanPageInfo(2, 2)), findsOneWidget);

    // QR focus returns to the page containing the target so the highlighted row stays
    // visible.
    controller.focusQrCandidate('AAA001');
    await settle(tester);
    expect(find.text('AAA001'), findsOneWidget);
    expect(find.text(_zh.scanPageInfo(1, 2)), findsOneWidget);

    // Drain the sweep timer before finishing.
    await tester.tap(find.text(_zh.scanRescan));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
  });

  testWidgets('QR entry lives in the empty panel or results footer', (tester) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final controller = wiredController(source, device);
    addTearDown(source.close);
    addTearDown(device.close);
    // Finish in scanning with the guide open; dispose synchronously in the test body
    // without a second addTearDown disposal.

    await pumpApp(tester, controller);
    await settle(tester);
    // With results, QR entry is a lightweight footer prompt and ghost button.
    source.emit(sampleCandidate());
    await settle(tester);
    expect(find.text(_zh.noHit), findsOneWidget); // Footer prompt.
    expect(find.text(_zh.btnQrAddShort), findsOneWidget); // Footer action.

    // In the empty state, QR entry moves inside the panel without a duplicate footer.
    await tester.tap(find.text(_zh.scanRescan));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
    expect(find.text(_zh.btnQrAddShort), findsOneWidget);
    expect(find.text(_zh.noHit), findsNothing); // No duplicate footer prompt.

    // The empty-state action opens the guide while background scanning restarts.
    await tester.tap(find.text(_zh.btnQrAddShort));
    await settle(tester);
    expect(controller.phase, SessionPhase.scanning);
    controller.dispose();
  });

  testWidgets('connection failure shows its reason and returns to the retained device list', (tester) async {
    final source = FakeSource();
    final controller = ProvisioningController(
      environmentProbe: readyProbe(),
      discoverySource: source,
      establishPairing: (_) async {},
      connectChannel: (_, __) async => throw Exception('gatt link gone'),
      selfCheckHold: Duration.zero,
    );
    addTearDown(source.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester);

    source.emit(sampleCandidate());
    await settle(tester);
    await tester.tap(find.text(_zh.scanSelect));
    await settle(tester);
    expect(controller.phase, SessionPhase.connectionError);
    expect(find.text(_zh.connectErrorTitle), findsOneWidget);
    expect(
      find.textContaining('gatt link gone'),
      findsOneWidget,
    ); // Diagnostic detail includes the exception prefix unchanged.

    await tester.tap(find.text(_zh.connectBackToList));
    await settle(tester);
    expect(controller.phase, SessionPhase.resultsAvailable);
    expect(find.text('NE101'), findsOneWidget); // Candidates remain available for immediate retry.

    // Results retain a three-second age sweep; rescan and advance to empty to drain
    // timers.
    await tester.tap(find.text(_zh.scanRescan));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
  });

  testWidgets('scan timeout enters the empty page and allows rescan', (tester) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    // Use the default 20-second scan window. Advance to timeout, then pump small steps
    // after rescan to avoid another timeout.
    final controller = wiredController(source, device);
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester); // Enter scanning.
    // The radar has no persistent QR bar. QR entry belongs to the empty panel or
    // results footer.
    expect(find.text(_zh.noHit), findsNothing);
    await tester.pump(const Duration(seconds: 21)); // Trigger scan timeout.

    expect(controller.phase, SessionPhase.scanEmpty);
    expect(find.text(_zh.emptyTitle), findsOneWidget); // Empty-state title.
    expect(find.textContaining(_zh.emptyHint), findsOneWidget);

    await tester.tap(find.text(_zh.scanRescan));
    await tester.pump(const Duration(milliseconds: 16)); // Flush microtasks into scanning.
    expect(controller.phase, SessionPhase.scanning);

    // Without candidates, another timeout returns to empty and drains pending timers.
    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
  });

  testWidgets('QR guide stays open while background scans restart', (tester) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final controller = wiredController(source, device);
    addTearDown(source.close);
    addTearDown(device.close);

    await pumpApp(tester, controller);
    await settle(tester);
    await tester.pump(
      const Duration(seconds: 21),
    ); // window burns out -> empty hint
    expect(controller.phase, SessionPhase.scanEmpty);
    // v7c: empty result stays on this page — inline no-devices hint,
    // QR entry at the bottom.
    expect(find.text(_zh.emptyTitle), findsOneWidget);
    expect(find.textContaining(_zh.emptyHint), findsOneWidget);

    await tester.tap(find.text(_zh.btnQrAddShort));
    await settle(tester); // Post-frame rescan: scanEmpty -> cleaning -> scanning.
    expect(controller.phase, SessionPhase.scanning);
    // Regression: cleaning must not dismiss the guide after one frame and make the
    // action appear unresponsive.
    expect(find.text(_zh.qrStep1), findsNWidgets(2)); // Step heading and card title.

    // Timeout while the guide is open restarts scanning, allowing late device wake-up.
    await tester.pump(const Duration(seconds: 21));
    await settle(tester, 2);
    expect(controller.phase, SessionPhase.scanning);
    expect(find.text(_zh.qrStep1), findsNWidgets(2)); // Step heading and card title.

    // Finish in scanning; dispose synchronously while scan and sweep timers are active.
    controller.dispose();
  });

  testWidgets('M3 PoE: ethernet readonly row carries the PoE badge', (
    tester,
  ) async {
    final source = FakeSource();
    final device = FakeCtDevice(capsShape: 'ne301', power: const ['poe']);
    final controller = wiredController(source, device);
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester);
    source.emit(sampleCandidate());
    await settle(tester);
    await tester.tap(find.text(_zh.scanSelect));
    await settle(tester);
    expect(controller.phase, SessionPhase.choosingSections);
    // §13.3 Ethernet: readonly row plus the PoE power attribute badge.
    expect(find.text(_zh.secEthernet), findsOneWidget); // Product-facing section label.
    expect(find.text(_zh.capsPoePower), findsOneWidget);
  });

  testWidgets('ne301 firmware shape: ethernet form takes a static IP', (
    tester,
  ) async {
    final source = FakeSource();
    final device = FakeCtDevice(capsShape: 'ne301-firmware');
    final controller = wiredController(source, device);
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester);
    source.emit(sampleCandidate());
    await settle(tester);
    await tester.tap(find.text(_zh.scanSelect));
    await settle(tester);
    expect(controller.phase, SessionPhase.choosingSections);
    expect(find.text(_zh.secEthernet), findsOneWidget);

    // The firmware declares its Ethernet node configurable: the row opens a
    // form instead of the read-only note.
    await tester.tap(find.text(_zh.secEthernet));
    await settle(tester);
    expect(controller.phase, SessionPhase.editingConfig);
    expect(controller.editingSections, ['ethernet']);
    expect(find.text(_zh.formFieldIpMode), findsOneWidget);
    expect(find.text(_zh.formFieldIp), findsOneWidget);
    expect(find.text(_zh.formFieldGateway), findsOneWidget);
    expect(find.text(_zh.formFieldNetmask), findsOneWidget);
    expect(find.text(_zh.formEthernetNote), findsNothing);
    expect(find.byType(DropdownButtonFormField<String>), findsOneWidget);

    // The form shows the three address fields whatever the mode, and it
    // starts on DHCP.
    final addresses = find.byType(TextField);
    expect(addresses, findsNWidgets(3));
    expect(find.text('dhcp'), findsOneWidget);

    // Picking static and typing the addresses puts all four fields on the
    // wire.
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('static').last);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.enterText(addresses.at(0), '192.168.50.20');
    await tester.enterText(addresses.at(1), '192.168.50.1');
    await tester.enterText(addresses.at(2), '255.255.255.0');
    await tester.pump();

    await tester.ensureVisible(find.text(_zh.formSubmit));
    await tester.pump();
    await tester.tap(find.text(_zh.formSubmit));
    await settle(tester);
    expect(controller.phase, SessionPhase.completed);
    expect(device.lastConfigSet, {
      'ethernet': {
        'ip_mode': 'static',
        'ip': '192.168.50.20',
        'gateway': '192.168.50.1',
        'netmask': '255.255.255.0',
      },
    });
  });

  testWidgets(
    'M3 full flow: pick sections -> prefilled form -> deliver -> result -> back to scan',
    (tester) async {
      final source = FakeSource();
      final device = FakeCtDevice();
      final controller = wiredController(source, device);
      addTearDown(source.close);
      addTearDown(device.close);
      addTearDown(controller.dispose);

      await pumpApp(tester, controller);
      await settle(tester);
      source.emit(sampleCandidate());
      await settle(tester);
      await tester.tap(find.text(_zh.scanSelect));
      await settle(tester);
      expect(controller.phase, SessionPhase.choosingSections);

      // v7: open the wifi module directly from the list.
      await tester.tap(find.text(_zh.secWifi));
      await settle(tester);
      expect(controller.phase, SessionPhase.editingConfig);

      // config.get prefill: ssid filled, masked password left empty (an open
      // network is legal).
      expect((controller.drafts['wifi'] as WifiSection).ssid, 'Office-2.4G');

      // Type a password, submit.
      await tester.enterText(find.byType(TextField).at(1), 'example-password');
      await tester.pump();
      await tester.ensureVisible(find.text(_zh.formSubmit));
      await tester.pump();
      await tester.tap(find.text(_zh.formSubmit));
      await settle(tester);

      // Result page: stored list + apply hint + next-device primary.
      expect(controller.phase, SessionPhase.completed);
      expect(find.text(_zh.resultStoredCount(1)), findsOneWidget);
      expect(find.text(_zh.secWifi), findsOneWidget);
      expect(find.text(_zh.resultApplyReconnect), findsOneWidget);
      // v7d: explicit identity block + copy/export beside the primary.
      expect(find.text(_zh.resultSerialLabel), findsOneWidget);
      expect(find.text('NL24Q4001234'), findsOneWidget);
      expect(find.text(_zh.resultAppliedAtLabel), findsOneWidget);
      expect(find.text(_zh.resultNextDevice), findsOneWidget);
      expect(find.text(_zh.btnCopyResult), findsOneWidget);
      expect(find.text(_zh.btnExportReceipt), findsOneWidget);

      await tester.tap(find.text(_zh.resultNextDevice));
      await settle(tester);
      expect(controller.phase, SessionPhase.scanning);
      // Pump past the scan window to converge back to empty (also guarantees
      // no pending timers at teardown).
      await tester.pump(const Duration(seconds: 21));
      expect(controller.phase, SessionPhase.scanEmpty);
    },
  );

  testWidgets(
    'v7 round: back keeps drafts, second module joins in capability order',
    (tester) async {
      final source = FakeSource();
      final device = FakeCtDevice();
      final controller = wiredController(source, device);
      addTearDown(source.close);
      addTearDown(device.close);
      addTearDown(controller.dispose);

      await pumpApp(tester, controller);
      await settle(tester);
      source.emit(sampleCandidate());
      await settle(tester);
      await tester.tap(find.text(_zh.scanSelect));
      await settle(tester);
      expect(controller.phase, SessionPhase.choosingSections);

      // Open wifi, type a password — the entry must survive every move.
      await tester.tap(find.text(_zh.secWifi));
      await settle(tester);
      expect(controller.phase, SessionPhase.editingConfig);
      await tester.enterText(find.byType(TextField).at(1), 'keep-me');

      // Back to the module list: wifi row shows progress, others stay empty.
      await tester.tap(find.text(_zh.cfgBackToModules));
      await settle(tester);
      // Prefilled ssid + typed password both count as content.
      expect(find.text(_zh.cfgRowFilled(2)), findsOneWidget);
      expect(find.text(_zh.cfgRowEmpty), findsNWidgets(2)); // cellular + mqtt
      // The side rail answers "what ships": one module opened so far.
      expect(find.text(_zh.cfgDeliverCount(1)), findsOneWidget);

      // Open cellular: the round grows in capability order (wifi first).
      await tester.tap(find.text(_zh.secCellular));
      await settle(tester);
      expect(controller.editingSections, ['wifi', 'cellular']);
      expect((controller.drafts['wifi'] as WifiSection).password, 'keep-me');
      expect(find.text(_zh.cfgBackToModules), findsOneWidget);
      expect(find.text(_zh.cfgDeliverCount(2)), findsOneWidget);
    },
  );

  testWidgets(
    'M3 rejection: banner shows the code, back-to-edit keeps values',
    (tester) async {
      final source = FakeSource();
      final device = FakeCtDevice(rejectConfigSet: 'FIELD_NOT_SUPPORTED');
      final controller = wiredController(source, device);
      addTearDown(source.close);
      addTearDown(device.close);
      addTearDown(controller.dispose);

      await pumpApp(tester, controller);
      await settle(tester);
      source.emit(sampleCandidate());
      await settle(tester);
      await tester.tap(find.text(_zh.scanSelect));
      await settle(tester);

      // v7: open the wifi module directly from the list.
      await tester.tap(find.text(_zh.secWifi));
      await settle(tester);

      await tester.enterText(find.byType(TextField).at(1), 'example-password');
      await tester.pump();
      await tester.ensureVisible(find.text(_zh.formSubmit));
      await tester.pump();
      await tester.tap(find.text(_zh.formSubmit));
      await settle(tester);

      expect(controller.phase, SessionPhase.operationError);
      expect(find.text(_zh.formErrorTitle), findsOneWidget);
      expect(find.textContaining('FIELD_NOT_SUPPORTED'), findsOneWidget);

      // The earlier ensureVisible on the delivery action leaves the banner above the
      // fold — scroll back to it before tapping.
      await tester.ensureVisible(find.text(_zh.formBackToEdit));
      await tester.pump();
      await tester.tap(find.text(_zh.formBackToEdit));
      await settle(tester);
      expect(controller.phase, SessionPhase.editingConfig);
      // Entries preserved: prefilled ssid + typed password still in the draft.
      final wifi = controller.drafts['wifi'] as WifiSection;
      expect(wifi.ssid, 'Office-2.4G');
      expect(wifi.password, 'example-password');
    },
  );

  testWidgets('M3 network scan: list pick fills ssid, cursor loads page 2', (
    tester,
  ) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final controller = wiredController(source, device);
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester);
    source.emit(sampleCandidate());
    await settle(tester);
    await tester.tap(find.text(_zh.scanSelect));
    await settle(tester);

    // v7: open the wifi module directly from the list.
    await tester.tap(find.text(_zh.secWifi));
    await settle(tester);

    await tester.ensureVisible(find.text(_zh.formScanNetworks));
    await tester.pump();
    await tester.tap(find.text(_zh.formScanNetworks));
    await settle(tester);
    expect(controller.scanItems, hasLength(2)); // Office-2.4G + CT-HaLow

    // Cursor paging: page-2 entry appears.
    await tester.ensureVisible(find.text(_zh.formLoadMore));
    await tester.pump();
    await tester.tap(find.text(_zh.formLoadMore));
    await settle(tester);
    expect(controller.scanItems, hasLength(3));

    // Picking a tile writes the ssid draft.
    await tester.ensureVisible(find.text('CT-HaLow'));
    await tester.pump();
    await tester.tap(find.text('CT-HaLow'));
    await settle(tester);
    expect((controller.drafts['wifi'] as WifiSection).ssid, 'CT-HaLow');
  });

  testWidgets('M3b countdown: prominent digits, stay, then scan now', (
    tester,
  ) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final controller = wiredController(
      source,
      device,
      selfCheckHold: const Duration(seconds: 5),
    );
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester); // Report landed; the v6 walk sits on the first row.
    expect(controller.phase, SessionPhase.selfChecking);
    // v6 walk: first row mid-check (spinner + checking), later rows queued.
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text(_zh.selfcheckQueued), findsNWidgets(2));
    // v7d: the pause control appears only with the countdown — during the
    // walk there is nothing to pause yet.
    expect(find.byIcon(Icons.pause_circle_outline), findsNothing);

    // Walk ticks (600ms/row) land for all three channels, then the countdown
    // arms — the digit is the proof the walk finished first.
    await tester.pump(const Duration(seconds: 2));
    // Round-2 A1: big countdown digits plus the suffix hint — unmissable.
    expect(find.text('5'), findsOneWidget);
    expect(find.text(_zh.selfcheckCountdownHint), findsOneWidget);
    // v6: the stay button is gone — v7d replaces click-anywhere with the
    // explicit pause button beside the digits.
    expect(find.text(_zh.btnStay), findsNothing);
    expect(find.byIcon(Icons.pause_circle_outline), findsOneWidget);

    await tester.tap(find.byIcon(Icons.pause_circle_outline));
    await settle(tester);
    expect(controller.selfCheckCountdown, isNull);
    expect(controller.selfCheckHeld, isTrue);
    expect(find.textContaining(_zh.selfcheckHeld), findsOneWidget);

    await tester.ensureVisible(find.text(_zh.btnScanNow));
    await tester.pump();
    await tester.tap(find.text(_zh.btnScanNow));
    await settle(tester);
    expect(controller.phase, SessionPhase.scanning);
    // Advance past the scan window to empty so no timers remain.
    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
  });

  testWidgets('v6 icon pass: topbar toggles and page decorations carry icons', (
    tester,
  ) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final controller = wiredController(source, device);
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester); // Self-check passed -> scanning page.

    // Topbar right corner: language and theme toggle icons beside badges.
    expect(find.byIcon(Icons.translate), findsOneWidget);
    // v7c: the chip states the CURRENT theme — light UI carries the sun.
    expect(find.byIcon(Icons.light_mode_outlined), findsOneWidget);
    // Scan page: leading title icon and the radar loading panel (no
    // skeleton rows left).
    expect(find.byIcon(Icons.radar_outlined), findsWidgets);
    expect(find.byType(ScanRadar), findsOneWidget);

    // Pump past the scan window so no timer dangles at teardown.
    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
  });

  testWidgets('M3b A2: history page stays put mid-scan (refresh immunity)', (
    tester,
  ) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final controller = wiredController(source, device);
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester); // Self-check passed -> scanning.

    // Hop to the history page from the sidebar.
    await tester.tap(find.text(_zh.navHistory));
    await settle(tester);
    expect(find.textContaining(_zh.histEmpty), findsOneWidget);
    // v7d: the scope is part of the contract — run-scope badge, lifecycle
    // hint, and export disabled while there is nothing to export.
    expect(find.text(_zh.histRunScope), findsOneWidget);
    expect(find.textContaining(_zh.histSub), findsOneWidget);
    expect(
      tester.widget<NLButton>(find.widgetWithText(NLButton, _zh.btnExportHistory)).onPressed,
      isNull,
    );

    // Pump past the whole scan window: the phase migrates scanning ->
    // scanEmpty, but the shell must keep the manual page selection.
    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
    expect(find.textContaining(_zh.histEmpty), findsOneWidget); // Still history.

    // Back to the scan destination: the empty page shows up.
    await tester.tap(find.text(_zh.navScan));
    await settle(tester);
    expect(find.text(_zh.emptyTitle), findsOneWidget);
  });

  testWidgets('NIC settings toggle updates scan-card membership labels', (tester) async {
    // A real ct-disc child behind a microtask-only socket: widget tests
    // run under a fake clock, so the rebind's stop/start cycle must not
    // touch real OS sockets (see _FakeDgramSocket).
    final ctSource = CtDiscDiscoverySource(
      nicEnumerator: ({bool includeVirtual = false}) async => [
        NicEndpoint(
          interfaceName: includeVirtual ? 'Tailscale' : 'Ethernet',
          address: InternetAddress.loopbackIPv4,
          nicClass: includeVirtual ? NicClass.virtualOrVpn : NicClass.physical,
        ),
      ],
      socketFactory: (names) async => _FakeDgramSocket(),
    );
    final controller = ProvisioningController(
      environmentProbe: readyProbe(),
      discoverySource: CompositeDiscoverySource([ctSource]),
      establishPairing: (_) async {},
      connectChannel: (_, __) async => FakeCtDevice(),
      linkEvents: (_) => const Stream<bool>.empty(),
      selfCheckHold: Duration.zero,
    );
    addTearDown(controller.dispose);
    addTearDown(ctSource.stop);

    await pumpApp(tester, controller);
    await settle(tester); // Self-check enters scanning and CT-Disc joins multicast.

    // The scan card mirrors physical-interface selection and has no old toggle action.
    await tester.tap(find.text(_zh.scanChannelsMore));
    await settle(tester);
    expect(find.text('Ethernet (127.0.0.1)'), findsOneWidget);
    expect(find.byKey(const ValueKey('scan-nic-virtual-toggle')), findsNothing);

    // Settings owns NIC selection; the chip shows the current interface pool.
    await tester.tap(find.text(_zh.navSettings));
    await settle(tester);
    final toggle = find.byKey(const ValueKey('settings-nic-toggle'));
    expect(find.text(_zh.setNic), findsOneWidget);
    expect(tester.widget<NLButton>(toggle).label, _zh.scanNicPhysicalOnly);

    await tester.tap(toggle);
    // The rebind is stop() + start(); pump until the controller state
    // flips — the source flag moves synchronously on entry, so a stall
    // after it names the rebind itself.
    expect(
      ctSource.includeVirtualNics,
      isTrue,
      reason: 'tap never reached the source',
    );
    for (
      var i = 0;
      i < 50 && !controller.ctDiscNicLabels.contains('Tailscale (127.0.0.1)');
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(controller.ctDiscNicLabels, contains('Tailscale (127.0.0.1)'));
    await settle(tester);
    expect(tester.widget<NLButton>(toggle).label, _zh.scanNicIncludeVirtual);

    // Back on scanning, card labels reflect the expanded multicast membership.
    await tester.tap(find.text(_zh.navScan));
    await settle(tester);
    await tester.tap(find.text(_zh.scanChannelsMore));
    await settle(tester);
    expect(find.text('Tailscale (127.0.0.1)'), findsOneWidget);

    // End past the scan window (suite convention: every page test exits
    // into a quiet phase, so no scan/sweep timer is still armed at
    // teardown).
    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
  });

  testWidgets('M3d recheck feedback: running label, then last-checked stamp', (
    tester,
  ) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    // Gated probe: the BLE leg resolves only when the test completes it,
    // so the in-flight window is observable.
    var gate = Completer<CtEnvironmentReport>();
    CtEnvironmentReport readyReport() => const CtEnvironmentReport(
      readiness: CtBleReadiness.ready,
      detail: 'radio on',
    );
    final controller = ProvisioningController(
      environmentProbe: DesktopEnvironmentProbe(
        probeBle: () => gate.future,
        enumerateAdapters: () async => '[{"Name":"Wi-Fi","Status":"Up","PhysicalMediaType":"Native 802.11"}]',
        nicEnumerator: ({bool includeVirtual = false}) async => [
          NicEndpoint(
            interfaceName: 'Ethernet',
            address: InternetAddress('192.168.93.20'),
            nicClass: NicClass.physical,
          ),
        ],
      ),
      discoverySource: source,
      establishPairing: (_) async {},
      connectChannel: (_, __) async => device,
      selfCheckHold: const Duration(seconds: 5),
    );
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await tester.pump(); // post-frame runSelfCheck fired; gate still pending
    expect(find.text(_zh.selfcheckRunning), findsOneWidget); // in-flight label
    expect(controller.selfCheckAt, isNull);

    gate.complete(readyReport());
    await settle(tester); // report landed; v6 walk on the first row
    expect(find.text(_zh.selfcheckQueued), findsNWidgets(2));
    await tester.pump(
      const Duration(seconds: 2),
    ); // walk plays out -> countdown
    expect(find.text('5'), findsOneWidget);
    expect(find.textContaining(_zh.selfcheckLastRun('')), findsOneWidget); // stamp proves it ran

    // Re-check: countdown cancelled, running label back, then a fresh stamp.
    final firstAt = controller.selfCheckAt;
    gate = Completer<CtEnvironmentReport>();
    // v6: re-check is the refresh icon pinned to the card's top-right.
    await tester.tap(find.byIcon(Icons.refresh));
    await settle(tester);
    expect(find.text(_zh.selfcheckRunning), findsOneWidget);
    expect(controller.selfCheckCountdown, isNull);
    gate.complete(readyReport());
    await settle(tester);
    await tester.pump(const Duration(seconds: 2)); // walk replays -> countdown
    expect(identical(controller.selfCheckAt, firstAt), isFalse);
    expect(find.text('5'), findsOneWidget); // countdown restarted

    // Converge: enter the scan, pump past the window (no pending timers).
    await tester.ensureVisible(find.text(_zh.btnScanNow));
    await tester.pump();
    await tester.tap(find.text(_zh.btnScanNow));
    await settle(tester);
    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
  });

  testWidgets('stale candidate retains its row with a signal-lost badge', (tester) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final controller = wiredController(source, device);
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester);
    // Backdate lastSeen by 30 seconds, beyond the 12-second TTL, so the row is already
    // stale.
    source.emit(
      sampleCandidate(
        seen: DateTime.now().subtract(const Duration(seconds: 30)),
      ),
    );
    await settle(tester);
    expect(controller.phase, SessionPhase.resultsAvailable);

    expect(find.text('NE101'), findsOneWidget); // The row remains visible.
    expect(find.text(_zh.scanStale), findsOneWidget); // Stale badge.
    expect(find.textContaining(_zh.scanLastSeen(30)), findsOneWidget); // Age label.
    expect(find.text(_zh.scanSelect), findsOneWidget); // Still clickable; connection failures handle unavailable devices.

    // Results retain a three-second age sweep; rescan and advance to empty to drain
    // timers.
    await tester.tap(find.text(_zh.scanRescan));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
  });

  testWidgets('locale follows system preferences, toggles, and restores saved choices', (tester) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final controller = wiredController(source, device);
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);
    final dir = Directory.systemTemp.createTempSync('neolinker_settings_test');
    addTearDown(() => dir.deleteSync(recursive: true));

    // With no saved settings, follow the English system locale.
    tester.platformDispatcher.localesTestValue = const [Locale('en')];
    await tester.pumpWidget(
      NeoLinkerApp(controller: controller, settings: SettingsStore.none()),
    );
    await settle(tester);
    expect(find.text('Scan devices'), findsWidgets);
    expect(
      find.text('EN'),
      findsOneWidget,
    ); // v6: toggle states the CURRENT language

    // The language toggle updates the UI immediately; assertions do not depend on the
    // fire-and-forget settings write.
    await tester.tap(find.text('EN'));
    await tester.pump();
    expect(find.text(_zh.navScan), findsWidgets);
    expect(find.text(_zh.languageLabel), findsOneWidget); // The effective locale is now Chinese.

    // Drain scan timers before checking restart restoration.
    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);

    // A new app instance with saved Chinese settings must override an English system
    // locale. Write settings synchronously to avoid a race.
    File.fromUri(dir.uri.resolve('settings.json')).writeAsStringSync('{"locale":"zh"}\n');
    await tester.pumpWidget(
      NeoLinkerApp(
        controller: controller,
        settings: SettingsStore(directory: dir.path),
      ),
    );
    await settle(tester);
    expect(find.text(_zh.navScan), findsWidgets);
    expect(find.text(_zh.languageLabel), findsOneWidget); // Saved locale overrides English system preferences.
  });

  testWidgets('link-loss dialog retains drafts and reconnect resumes editing in place', (tester) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final link = StreamController<bool>.broadcast();
    final controller = wiredController(
      source,
      device,
      linkEvents: (_) => link.stream,
    );
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(link.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester);
    source.emit(sampleCandidate());
    await settle(tester);
    await tester.tap(find.text(_zh.scanSelect));
    await settle(tester);
    await tester.tap(find.text(_zh.secWifi));
    await settle(tester);
    await tester.enterText(find.byType(TextField).at(0), 'Home-2.4G');
    await settle(tester, 2);
    expect(controller.phase, SessionPhase.editingConfig);

    // Link drops -> the modal sits over the frozen form (drafts kept).
    link.add(false);
    await settle(tester, 2);
    expect(controller.phase, SessionPhase.linkLost);
    expect(find.text(_zh.linkLostTitle), findsOneWidget);
    expect(find.textContaining(_zh.linkLostBody), findsOneWidget);
    expect(find.text(_zh.linkLostReconnect), findsOneWidget);
    expect(find.text(_zh.connectBackToList), findsOneWidget);

    // Reconnect succeeds -> modal gone, form back in place, values kept.
    await tester.tap(find.text(_zh.linkLostReconnect));
    await settle(tester);
    expect(controller.phase, SessionPhase.editingConfig);
    expect(find.text(_zh.linkLostTitle), findsNothing);
    expect(find.text('Home-2.4G'), findsWidgets);

    // Drop again -> back to the device list -> scanning, round cleared.
    link.add(false);
    await settle(tester, 2);
    expect(controller.phase, SessionPhase.linkLost);
    await tester.tap(find.text(_zh.connectBackToList));
    await settle(tester);
    expect(controller.phase, SessionPhase.scanning);
    expect(controller.editingSections, isEmpty);
    expect(controller.drafts, isEmpty);
    // Pump past the scan window to settle on empty; no dangling timers.
    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
  });

  testWidgets('compact channel status expands to three detail cards and collapses', (tester) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final controller = wiredController(source, device);
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester); // Self-check passed -> scanning page.

    // Collapsed by default: short segment text, full channel names hidden.
    expect(find.text(_zh.scanChannelsMore), findsOneWidget);
    expect(find.text('BLE ${_zh.capAvailable}'), findsOneWidget);
    expect(find.text(_zh.channelBle), findsNothing);

    await tester.tap(find.text(_zh.scanChannelsMore));
    await settle(tester, 2);
    expect(find.text(_zh.scanChannelsLess), findsOneWidget);
    expect(find.text(_zh.channelBle), findsOneWidget);
    expect(find.text(_zh.channelAp), findsOneWidget);
    expect(find.text(_zh.channelCtDisc), findsOneWidget);
    // Available channels have no Wi-Fi settings shortcut; only limited cards show it.
    expect(find.text(_zh.scanChannelOpenWifiSettings), findsNothing);

    await tester.tap(find.text(_zh.scanChannelsLess));
    await settle(tester, 2);
    expect(find.text(_zh.channelBle), findsNothing);
    expect(find.text(_zh.scanChannelsMore), findsOneWidget);

    // Pump past the scan window so no timer dangles at teardown.
    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
  });

  testWidgets('limited AP from disabled adapters offers a Wi-Fi settings shortcut', (tester) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    // All WLAN adapters Disabled means AP limited with wlan_disabled.
    final controller = ProvisioningController(
      environmentProbe: DesktopEnvironmentProbe(
        probeBle: () async => const CtEnvironmentReport(
          readiness: CtBleReadiness.ready,
          detail: 'fake ready',
        ),
        enumerateAdapters: () async => '[{"Name":"Wi-Fi","Status":"Disabled","PhysicalMediaType":"Native 802.11"}]',
        nicEnumerator: ({bool includeVirtual = false}) async => [],
      ),
      discoverySource: source,
      establishPairing: (_) async {},
      connectChannel: (_, __) async => device,
      linkEvents: (_) => const Stream<bool>.empty(),
      // Zero delay skips the channel walkthrough and countdown, matching
      // wiredController.
      selfCheckHold: Duration.zero,
    );
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    var opened = 0;
    await pumpApp(
      tester,
      controller,
      wifiSettingsOpener: () async {
        opened++;
        return true;
      },
    );
    await settle(tester); // Passing self-check enters scanning.

    // The compact status shows limited; the shortcut appears only in expanded details.
    expect(find.text('AP ${_zh.capLimited}'), findsOneWidget);
    expect(find.text(_zh.scanChannelOpenWifiSettings), findsNothing);
    await tester.tap(find.text(_zh.scanChannelsMore));
    await settle(tester, 2);
    expect(find.text(_zh.scanChannelOpenWifiSettings), findsOneWidget);

    await tester.tap(find.text(_zh.scanChannelOpenWifiSettings));
    await settle(tester, 2);
    expect(opened, 1);

    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
  });

  testWidgets(
      'macOS location denied: AP channel is limited and the detail card '
      'offers the location settings', (tester) async {
    // Arrange: Wi-Fi adapter on, but CoreWLAN hides SSIDs because Location
    // Services authorization is missing → AP limited / location_denied.
    final source = FakeSource();
    final device = FakeCtDevice();
    final controller = ProvisioningController(
      environmentProbe: DesktopEnvironmentProbe(
        probeBle: () async => const CtEnvironmentReport(
          readiness: CtBleReadiness.ready,
          detail: 'fake ready',
        ),
        enumerateAdapters: () async =>
            '[{"Name":"Wi-Fi","Status":"Up","PhysicalMediaType":"Native 802.11"}]',
        locationStatus: () async => MacLocationStatus.denied,
        nicEnumerator: ({bool includeVirtual = false}) async => [],
      ),
      discoverySource: source,
      establishPairing: (_) async {},
      connectChannel: (_, __) async => device,
      linkEvents: (_) => const Stream<bool>.empty(),
      selfCheckHold: Duration.zero,
    );
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    var opened = 0;
    await pumpApp(
      tester,
      controller,
      locationSettingsOpener: () async {
        opened++;
        return true;
      },
    );
    await settle(tester); // self-check passes → scan page

    // Assert: the strip shows the limited channel; the remedy lives on the
    // expanded detail card only, in the slot the Wi-Fi remedy uses.
    expect(find.text('AP ${_zh.capLimited}'), findsOneWidget);
    expect(find.text(_zh.scanChannelOpenLocationSettings), findsNothing);
    await tester.tap(find.text(_zh.scanChannelsMore));
    await settle(tester, 2);
    expect(find.text(_zh.scanChannelOpenLocationSettings), findsOneWidget);
    // The blocker is location, not the adapter: no Wi-Fi remedy here.
    expect(find.text(_zh.scanChannelOpenWifiSettings), findsNothing);

    // Act: the remedy opens the system location settings.
    await tester.tap(find.text(_zh.scanChannelOpenLocationSettings));
    await settle(tester, 2);
    expect(opened, 1);

    // Pump past the scan window so no timer dangles at teardown.
    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
  });

  testWidgets('AP connection warns about Wi-Fi changes and cancel preserves the device list', (tester) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final joiner = FakeApJoiner();
    final transport = FakeApTransport();
    final controller = wiredController(
      source,
      device,
      apJoiner: joiner,
      apTransportFactory: (_) => transport,
    );
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester); // Passing self-check enters scanning.
    source.emit(apCandidate());
    await settle(tester);
    expect(controller.phase, SessionPhase.resultsAvailable);

    await tester.tap(find.text(_zh.scanSelect));
    await settle(tester, 12); // dialog open animation
    // The prompt names both the device hotspot and current network to disconnect
    // temporarily. The in-app provisioning entry is hidden.
    expect(find.text(_zh.scanApDialogTitle), findsOneWidget);
    expect(find.text(_zh.scanApDialogBody('NE101-P_BBC6DC')), findsOneWidget);
    expect(
      find.text(_zh.scanApDialogOffline('TP-LINK-5G')),
      findsOneWidget,
    );
    expect(find.text(_zh.scanApDialogConfigure), findsNothing);

    // Cancel stays on the candidate list without changing the radio.
    await tester.tap(find.text(_zh.scanApDialogCancel));
    await settle(tester, 12); // route exit animation
    expect(find.text(_zh.scanApDialogTitle), findsNothing);
    expect(controller.phase, SessionPhase.resultsAvailable);
    expect(joiner.joins, isEmpty);

    // Hidden-button regression: the softAP CT-Prov chain still runs via
    // selectCandidate (web choice is covered by the web-mode case above).
    final candidate = apCandidate();
    await controller.selectCandidate(candidate, viaWeb: false);
    await settle(tester);
    expect(joiner.joins, ['NE101-P_BBC6DC']);
    expect(controller.phase, SessionPhase.choosingSections);
    expect(find.text('NE101-P_BBC6DC'), findsOneWidget); // Session context bar.

    // Cleanup restores Wi-Fi; rescan and advance to empty to drain timers.
    expect(joiner.restores, isEmpty);
    await controller.rescan();
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
    expect(joiner.restores, [
      const WlanRestorePoint(ssid: 'TP-LINK-5G', profileName: 'TP-LINK-5G'),
    ]);
  });

  testWidgets('cancelling with input confirms retention or discarding of drafts', (tester) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final controller = wiredController(source, device);
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester);
    source.emit(sampleCandidate());
    await settle(tester);
    await tester.tap(find.text(_zh.scanSelect));
    await settle(tester);
    await tester.tap(find.text(_zh.secWifi));
    await settle(tester);
    expect(controller.phase, SessionPhase.editingConfig);

    // Prefilled ssid counts as content — cancel must ask first.
    await tester.ensureVisible(find.text(_zh.btnCancelSession));
    await tester.pump();
    await tester.tap(find.text(_zh.btnCancelSession));
    await settle(tester, 12); // dialog open animation is 150ms
    expect(find.text(_zh.cfgCancelDialogTitle), findsOneWidget);
    expect(find.text(_zh.cfgCancelKeep), findsOneWidget);
    expect(find.text(_zh.cfgCancelDiscard), findsOneWidget);

    // Keep editing: dialog closes, the round and drafts stay.
    await tester.tap(find.text(_zh.cfgCancelKeep));
    await settle(tester, 12); // let the route exit animation finish
    expect(controller.phase, SessionPhase.editingConfig);
    expect(find.text(_zh.cfgCancelDialogTitle), findsNothing);
    expect((controller.drafts['wifi'] as WifiSection).ssid, 'Office-2.4G');

    // Discard: back to scanning with the round cleared.
    await tester.ensureVisible(find.text(_zh.btnCancelSession));
    await tester.pump();
    await tester.tap(find.text(_zh.btnCancelSession));
    await settle(tester, 12);
    await tester.tap(find.text(_zh.cfgCancelDiscard));
    await settle(tester);
    expect(controller.phase, SessionPhase.scanning);
    expect(controller.editingSections, isEmpty);
    expect(controller.drafts, isEmpty);

    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
  });

  testWidgets('cancelling without input exits without confirmation', (tester) async {
    final source = FakeSource();
    final device = FakeCtDevice();
    final controller = wiredController(source, device);
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester);
    source.emit(sampleCandidate());
    await settle(tester);
    await tester.tap(find.text(_zh.scanSelect));
    await settle(tester);
    await tester.tap(find.text(_zh.secWifi));
    await settle(tester);

    // Clear the prefilled ssid: nothing left worth confirming about.
    await tester.enterText(find.byType(TextField).at(0), '');
    await tester.pump();
    await tester.ensureVisible(find.text(_zh.btnCancelSession));
    await tester.pump();
    await tester.tap(find.text(_zh.btnCancelSession));
    await settle(tester, 2);
    expect(find.text(_zh.cfgCancelDialogTitle), findsNothing); // straight out
    expect(controller.phase, SessionPhase.scanning);

    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
  });

  testWidgets('cancelling with untouched default ethernet module exits directly',
      (tester) async {
    final source = FakeSource();
    final device = FakeCtDevice(
      model: 'NE301',
      capsShape: 'ne301-firmware',
      supportsConfigGet: false,
    );
    final controller = wiredController(source, device);
    addTearDown(source.close);
    addTearDown(device.close);
    addTearDown(controller.dispose);

    await pumpApp(tester, controller);
    await settle(tester);
    source.emit(sampleCandidate(modelHint: 'NE301'));
    await settle(tester);
    await tester.tap(find.text(_zh.scanSelect));
    await settle(tester);

    // Opening Ethernet with default ip_mode='dhcp' and no user edits must not
    // falsely prompt for discarding unsaved changes.
    await tester.tap(find.text(_zh.secEthernet));
    await settle(tester);
    expect(controller.phase, SessionPhase.editingConfig);

    await tester.ensureVisible(find.text(_zh.btnCancelSession));
    await tester.pump();
    await tester.tap(find.text(_zh.btnCancelSession));
    await settle(tester, 2);
    expect(find.text(_zh.cfgCancelDialogTitle), findsNothing);
    expect(controller.phase, SessionPhase.scanning);

    await tester.pump(const Duration(seconds: 21));
    expect(controller.phase, SessionPhase.scanEmpty);
  });

  group('connect timeline step mapping', () {
    test('BLE stays on step 0 while pairing and advances on opening gatt', () {
      expect(
        connectTimelineIndex(
          phase: SessionPhase.connecting,
          connectSteps: const ['pairing'],
          hasDeviceInfo: false,
          viaAp: false,
        ),
        0,
      );
      expect(
        connectTimelineIndex(
          phase: SessionPhase.connecting,
          connectSteps: const ['pairing', 'opening gatt', 'open: connected'],
          hasDeviceInfo: false,
          viaAp: false,
        ),
        1,
      );
      expect(
        connectTimelineIndex(
          phase: SessionPhase.readingCapabilities,
          connectSteps: const ['pairing', 'opening gatt', 'reading device info'],
          hasDeviceInfo: false,
          viaAp: false,
        ),
        2,
      );
      expect(
        connectTimelineIndex(
          phase: SessionPhase.readingCapabilities,
          connectSteps: const [
            'pairing',
            'opening gatt',
            'reading device info',
            'reading capabilities',
          ],
          hasDeviceInfo: true,
          viaAp: false,
        ),
        3,
      );
    });

    test('softAP stays on step 0 during wlan sub-steps and uses milestone stamps',
        () {
      final t0 = DateTime(2026, 12, 25, 11, 0, 0);
      final steps = [
        'joining wlan',
        'requesting wlan connect',
        'waiting association',
        'waiting gateway',
        'device link',
        'reading device info',
      ];
      final times = [
        for (var i = 0; i < steps.length; i++) t0.add(Duration(seconds: i)),
      ];

      expect(
        connectTimelineIndex(
          phase: SessionPhase.connecting,
          connectSteps: steps.sublist(0, 4),
          hasDeviceInfo: false,
          viaAp: true,
        ),
        0,
      );
      expect(
        connectTimelineIndex(
          phase: SessionPhase.connecting,
          connectSteps: steps.sublist(0, 5),
          hasDeviceInfo: false,
          viaAp: true,
        ),
        1,
      );
      expect(
        connectTimelineStartTime(
          stepIndex: 0,
          connectSteps: steps,
          connectStepTimes: times,
          viaAp: true,
        ),
        times[0],
      );
      expect(
        connectTimelineStartTime(
          stepIndex: 1,
          connectSteps: steps,
          connectStepTimes: times,
          viaAp: true,
        ),
        times[4],
      );
      expect(
        connectTimelineStartTime(
          stepIndex: 2,
          connectSteps: steps,
          connectStepTimes: times,
          viaAp: true,
        ),
        times[5],
      );
    });
  });

  group('CT-Disc network settings dialog', () {
    testWidgets('reconfigures cross-subnet NE503 from row action and surfaces updated IP',
        (tester) async {
      final source = ProbingFakeSource();
      final device = FakeCtDevice();
      final sentRequests = <CtSetNetworkRequest>[];
      final controller = wiredController(
        source,
        device,
        webConsoleBuilder: (url) => Text('embed-console:${url.host}'),
        ctDiscSetNetwork: (request) async {
          sentRequests.add(request);
          return 1;
        },
      );
      addTearDown(source.close);
      addTearDown(device.close);
      addTearDown(controller.dispose);

      await pumpApp(tester, controller, hostProbe: (_, __) async => true);
      await settle(tester);

      source.emit(
        DiscoveryCandidate(
          candidateId: 'ctdisc:AABBCC@Ethernet',
          macSuffix: 'AABBCC',
          macAddress: 'aa:bb:cc:aa:bb:cc',
          serialNumber: 'CT503-2026-00001',
          modelHint: 'NE503',
          host: '10.99.0.50',
          channels: const {DiscoveryChannel.ctDisc},
          provisionable: true,
          busy: false,
          lastSeen: DateTime.now(),
        ),
      );
      await settle(tester);

      expect(find.text(_zh.scanNetworkSettings), findsOneWidget);
      await tester.tap(find.text(_zh.scanNetworkSettings));
      await settle(tester);
      expect(find.text(_zh.ctNetDialogTitle), findsOneWidget);

      // Invalid IP shows inline validation error without sending.
      await tester.enterText(find.byKey(const Key('ct-net-ip')), '999.1.1.1');
      await tester.tap(find.byKey(const Key('ct-net-submit')));
      await settle(tester);
      expect(find.text(_zh.ctNetErrIpRequired), findsOneWidget);
      expect(sentRequests, isEmpty);

      // Enter valid static IP settings and submit.
      await tester.enterText(
        find.byKey(const Key('ct-net-ip')),
        '192.168.1.120',
      );
      await tester.enterText(
        find.byKey(const Key('ct-net-mask')),
        '255.255.255.0',
      );
      await tester.enterText(
        find.byKey(const Key('ct-net-gateway')),
        '192.168.1.1',
      );
      await tester.enterText(find.byKey(const Key('ct-net-dns1')), '8.8.8.8');
      final probesBefore = source.probeCount;
      await tester.tap(find.byKey(const Key('ct-net-submit')));
      await settle(tester);

      expect(sentRequests, hasLength(1));
      expect(sentRequests.single.toJson(), {
        'type': 'ct-set-network',
        'sn': 'CT503-2026-00001',
        'mac': 'aa:bb:cc:aa:bb:cc',
        'interface': 'eth0',
        'mode': 'static',
        'ip_address': '192.168.1.120',
        'subnet_mask': '255.255.255.0',
        'gateway': '192.168.1.1',
        'dns1': '8.8.8.8',
      });
      expect(source.probeCount, greaterThan(probesBefore));
      expect(find.text(_zh.ctNetSentTitle), findsOneWidget);

      // Simulate device announcing its new IP; dialog offers direct Web Console open.
      source.emit(
        DiscoveryCandidate(
          candidateId: 'ctdisc:AABBCC@Ethernet',
          macSuffix: 'AABBCC',
          macAddress: 'aa:bb:cc:aa:bb:cc',
          serialNumber: 'CT503-2026-00001',
          modelHint: 'NE503',
          host: '192.168.1.120',
          channels: const {DiscoveryChannel.ctDisc},
          provisionable: true,
          busy: false,
          lastSeen: DateTime.now(),
        ),
      );
      await settle(tester);
      expect(find.text(_zh.ctNetUpdatedIp('192.168.1.120')), findsOneWidget);
      await tester.tap(find.text(_zh.ctNetOpenConsole));
      await settle(tester);
      expect(find.text('embed-console:192.168.1.120'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.close));
      await settle(tester);
      await tester.tap(find.text(_zh.scanRescan));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(seconds: 21));
      expect(controller.phase, SessionPhase.scanEmpty);
    });

    testWidgets('unreachable NE503 panel opens Network Settings and sends DHCP',
        (tester) async {
      final source = FakeSource();
      final device = FakeCtDevice();
      final sentRequests = <CtSetNetworkRequest>[];
      final controller = wiredController(
        source,
        device,
        ctDiscSetNetwork: (request) async {
          sentRequests.add(request);
          return 1;
        },
      );
      addTearDown(source.close);
      addTearDown(device.close);
      addTearDown(controller.dispose);

      await pumpApp(tester, controller, hostProbe: (_, __) async => false);
      await settle(tester);

      source.emit(
        DiscoveryCandidate(
          candidateId: 'ctdisc:AABBCC@Ethernet',
          macSuffix: 'AABBCC',
          macAddress: 'aa:bb:cc:aa:bb:cc',
          serialNumber: 'CT503-2026-00002',
          modelHint: 'NE503',
          host: '10.99.0.51',
          channels: const {DiscoveryChannel.ctDisc},
          provisionable: true,
          busy: false,
          lastSeen: DateTime.now(),
        ),
      );
      await settle(tester);

      // Connect probes TCP/443 -> unreachable panel offers Network Settings button.
      await tester.tap(find.text(_zh.scanSelect));
      await settle(tester);
      expect(find.text(_zh.webConsoleProbeTitle), findsOneWidget);
      await tester.tap(find.text(_zh.scanNetworkSettings).last);
      await settle(tester);
      expect(find.text(_zh.ctNetDialogTitle), findsOneWidget);

      // Switch to DHCP and send.
      await tester.tap(find.byKey(const Key('ct-net-mode-dhcp')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('ct-net-submit')));
      await settle(tester);

      expect(sentRequests, hasLength(1));
      expect(sentRequests.single.toJson(), {
        'type': 'ct-set-network',
        'sn': 'CT503-2026-00002',
        'mac': 'aa:bb:cc:aa:bb:cc',
        'interface': 'eth0',
        'mode': 'dhcp',
      });

      await tester.tap(find.text(_zh.ctNetClose));
      await settle(tester);
      await tester.tap(find.text(_zh.scanRescan));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(seconds: 21));
      expect(controller.phase, SessionPhase.scanEmpty);
    });
  });

  group('multi-channel Web Console entry', () {
    testWidgets('BLE + SoftAP merged row allows manual SoftAP Web Console without BLE lock-in',
        (tester) async {
      final source = FakeSource();
      final device = FakeCtDevice(model: 'NE302');
      final joiner = FakeApJoiner();
      final openedUrls = <Uri>[];
      final controller = wiredController(
        source,
        device,
        apJoiner: joiner,
        webPageOpener: (url) async {
          openedUrls.add(url);
          return true;
        },
      );
      addTearDown(source.close);
      addTearDown(device.close);
      addTearDown(controller.dispose);

      await pumpApp(tester, controller);
      await settle(tester);

      // Same NE302 discovered over BLE first, then SoftAP (merged by macSuffix).
      source.emit(
        sampleCandidate(
          candidateId: 'ble:ne302-1',
          macSuffix: 'AABBCC',
          modelHint: 'NE302',
        ),
      );
      source.emit(
        DiscoveryCandidate(
          candidateId: 'ap:NE302_AABBCC',
          macSuffix: 'AABBCC',
          modelHint: 'NE302',
          apSsid: 'NE302_AABBCC',
          channels: const {DiscoveryChannel.accessPoint},
          provisionable: true,
          busy: false,
          lastSeen: DateTime.now(),
        ),
      );
      await settle(tester);

      expect(find.text(_zh.scanSelect), findsOneWidget);
      expect(find.text(_zh.scanWebConsole), findsOneWidget);

      // Tap Web Console -> SoftAP join consent names the merged AP SSID and joins SoftAP web mode.
      await tester.tap(find.text(_zh.scanWebConsole));
      await settle(tester);
      expect(find.text(_zh.scanApDialogBody('NE302_AABBCC')), findsOneWidget);
      await tester.tap(find.text(_zh.scanApDialogOpenWeb));
      await settle(tester);

      expect(controller.phase, SessionPhase.webBrowsing);
      expect(joiner.joins, ['NE302_AABBCC']);
      expect(openedUrls, [Uri.parse('http://192.168.10.10/')]);

      await tester.tap(find.text(_zh.webHoldDisconnect));
      await settle(tester);
      await tester.pump(const Duration(seconds: 21));
      expect(controller.phase, SessionPhase.scanEmpty);
    });

    testWidgets('BLE + SoftAP + CT-Disc row offers LAN HTTPS and SoftAP HTTP Web Console menu',
        (tester) async {
      final source = FakeSource();
      final device = FakeCtDevice(model: 'NE302');
      final joiner = FakeApJoiner();
      final controller = wiredController(
        source,
        device,
        apJoiner: joiner,
        webConsoleBuilder: (url) => Text('embed-console:${url.scheme}:${url.host}'),
      );
      addTearDown(source.close);
      addTearDown(device.close);
      addTearDown(controller.dispose);

      await pumpApp(tester, controller, hostProbe: (_, __) async => true);
      await settle(tester);

      source.emit(
        sampleCandidate(
          candidateId: 'ble:ne302-all',
          macSuffix: '112233',
          modelHint: 'NE302',
        ),
      );
      source.emit(
        DiscoveryCandidate(
          candidateId: 'ap:NE302_112233',
          macSuffix: '112233',
          modelHint: 'NE302',
          apSsid: 'NE302_112233',
          channels: const {DiscoveryChannel.accessPoint},
          provisionable: true,
          busy: false,
          lastSeen: DateTime.now(),
        ),
      );
      source.emit(
        DiscoveryCandidate(
          candidateId: 'ctdisc:112233@eth0',
          macSuffix: '112233',
          macAddress: 'aa:bb:cc:11:22:33',
          serialNumber: 'NE302-001',
          modelHint: 'NE302',
          host: '192.168.1.88',
          channels: const {DiscoveryChannel.ctDisc},
          provisionable: true,
          busy: false,
          lastSeen: DateTime.now(),
        ),
      );
      await settle(tester);

      // Open Web Console menu and choose LAN HTTPS console.
      await tester.tap(find.byKey(const Key('row-web-console-ble:ne302-all')));
      await settle(tester);
      expect(find.text(_zh.scanWebConsoleLan), findsOneWidget);
      expect(find.text(_zh.scanWebConsoleAp), findsOneWidget);

      await tester.tap(find.text(_zh.scanWebConsoleLan));
      await settle(tester);
      expect(find.text('embed-console:https:192.168.1.88'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.close));
      await settle(tester);

      // Open Web Console menu again and choose SoftAP HTTP console.
      await tester.tap(find.byKey(const Key('row-web-console-ble:ne302-all')));
      await settle(tester);
      await tester.tap(find.text(_zh.scanWebConsoleAp));
      await settle(tester);
      await tester.tap(find.text(_zh.scanApDialogOpenWeb));
      await settle(tester);
      expect(controller.phase, SessionPhase.webBrowsing);
      expect(joiner.joins, ['NE302_112233']);
      expect(find.text('embed-console:http:192.168.10.10'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.close));
      await settle(tester);
      await tester.tap(find.text(_zh.webHoldDisconnect));
      await settle(tester);
      await tester.pump(const Duration(seconds: 21));
      expect(controller.phase, SessionPhase.scanEmpty);
    });

    testWidgets('SoftAP + CT-Disc row without BLE lets user open LAN Web Console directly',
        (tester) async {
      final source = FakeSource();
      final device = FakeCtDevice(model: 'NE301');
      final joiner = FakeApJoiner();
      final controller = wiredController(
        source,
        device,
        apJoiner: joiner,
        webConsoleBuilder: (url) => Text('embed-console:${url.host}'),
      );
      addTearDown(source.close);
      addTearDown(device.close);
      addTearDown(controller.dispose);

      await pumpApp(tester, controller, hostProbe: (_, __) async => true);
      await settle(tester);

      source.emit(
        DiscoveryCandidate(
          candidateId: 'ap:NE301_445566',
          macSuffix: '445566',
          modelHint: 'NE301',
          apSsid: 'NE301_445566',
          channels: const {DiscoveryChannel.accessPoint},
          provisionable: true,
          busy: false,
          lastSeen: DateTime.now(),
        ),
      );
      source.emit(
        DiscoveryCandidate(
          candidateId: 'ctdisc:445566@eth0',
          macSuffix: '445566',
          macAddress: 'aa:bb:cc:44:55:66',
          modelHint: 'NE301',
          host: '192.168.1.77',
          channels: const {DiscoveryChannel.ctDisc},
          provisionable: true,
          busy: false,
          lastSeen: DateTime.now(),
        ),
      );
      await settle(tester);

      // Tapping Web Console opens LAN HTTPS directly without switching Wi-Fi.
      await tester.tap(find.text(_zh.scanWebConsole));
      await settle(tester);
      expect(find.text('embed-console:192.168.1.77'), findsOneWidget);
      expect(joiner.joins, isEmpty);

      await tester.tap(find.byIcon(Icons.close));
      await settle(tester);
      await tester.tap(find.text(_zh.scanRescan));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(seconds: 21));
      expect(controller.phase, SessionPhase.scanEmpty);
    });

    testWidgets(
        'CT-Disc multicast join block shows macOS Local Network warning & settings button and clears upon NIC join recovery',
        (tester) async {
      var allowJoin = false;
      var openedLocalNetworkSettings = 0;
      final ble = FakeSource(channel: DiscoveryChannel.ble);
      final ctDisc = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async => [
          NicEndpoint(
            interfaceName: 'en0',
            address: InternetAddress('192.168.1.20'),
            nicClass: NicClass.physical,
          ),
        ],
        socketFactory: (_) async => _FakeDgramSocket(),
        multicastJoiner: (_, __, ___) {
          if (!allowJoin) {
            throw const SocketException(
              'No route to host',
              osError: OSError('No route to host', 65),
            );
          }
        },
        probeSender: (_, __) async {},
        reconcileInterval: Duration.zero,
      );
      final controller = ProvisioningController(
        environmentProbe: readyProbe(),
        discoverySource: CompositeDiscoverySource([ble, ctDisc]),
        establishPairing: (_) async {},
        connectChannel: (_, __) async => FakeCtDevice(),
        linkEvents: (_) => const Stream<bool>.empty(),
        selfCheckHold: Duration.zero,
      );
      addTearDown(ble.close);
      addTearDown(controller.dispose);

      await pumpApp(
        tester,
        controller,
        isMacOs: true,
        localNetworkSettingsOpener: () async {
          openedLocalNetworkSettings++;
          return true;
        },
      );
      await settle(tester);

      // Collapsed strip shows CT-Disc as Limited (not healthy green Available)
      // alongside the macOS Local Network guidance and settings button.
      expect(
        find.text('${_zh.chanShortDisc} ${_zh.capLimited}'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('scan-ctdisc-warning')), findsOneWidget);
      expect(find.text(_zh.scanCtDiscJoinBlocked('en0')), findsOneWidget);
      expect(find.text(_zh.scanCtDiscMacLocalNetworkHint), findsOneWidget);

      await tester.tap(find.text(_zh.scanChannelOpenLocalNetworkSettings));
      await settle(tester);
      expect(openedLocalNetworkSettings, 1);

      // Expanding details shows the warning inside the CT-Disc card too.
      await tester.tap(find.text(_zh.scanChannelsMore));
      await settle(tester);
      expect(
        find.byKey(const ValueKey('scan-ctdisc-card-warning')),
        findsOneWidget,
      );

      // Simulate macOS Local Network permission granted mid-scan.
      allowJoin = true;
      await ctDisc.reconcileNics();
      await settle(tester);

      // Warning disappears, strip returns to Available, joined NIC renders.
      expect(find.byKey(const ValueKey('scan-ctdisc-warning')), findsNothing);
      expect(
        find.byKey(const ValueKey('scan-ctdisc-card-warning')),
        findsNothing,
      );
      expect(
        find.text('${_zh.chanShortDisc} ${_zh.capAvailable}'),
        findsOneWidget,
      );
      expect(find.text('en0 (192.168.1.20)'), findsOneWidget);

      await tester.pump(const Duration(seconds: 21));
      expect(controller.phase, SessionPhase.scanEmpty);
    });

    testWidgets(
        'CT-Disc bind failure displays degraded warning instead of healthy green state',
        (tester) async {
      final ble = FakeSource(channel: DiscoveryChannel.ble);
      final ctDisc = CtDiscDiscoverySource(
        nicEnumerator: ({bool includeVirtual = false}) async => [],
        socketFactory: (_) async => throw const SocketException('bind denied'),
        reconcileInterval: Duration.zero,
      );
      final controller = ProvisioningController(
        environmentProbe: readyProbe(),
        discoverySource: CompositeDiscoverySource([ble, ctDisc]),
        establishPairing: (_) async {},
        connectChannel: (_, __) async => FakeCtDevice(),
        linkEvents: (_) => const Stream<bool>.empty(),
        selfCheckHold: Duration.zero,
      );
      addTearDown(ble.close);
      addTearDown(controller.dispose);

      await pumpApp(tester, controller, isMacOs: false);
      await settle(tester);

      expect(
        find.text('${_zh.chanShortDisc} ${_zh.capLimited}'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('scan-ctdisc-warning')), findsOneWidget);
      expect(find.text(_zh.scanCtDiscBindFailed), findsOneWidget);
      expect(find.text(_zh.scanCtDiscMacLocalNetworkHint), findsNothing);

      await tester.pump(const Duration(seconds: 21));
      expect(controller.phase, SessionPhase.scanEmpty);
    });
  });
}

/// Widget tests run under a fake async clock, where a socket stream
/// subscription's cancel() NEVER completes (its settlement needs a live
/// event-loop turn, not microtasks — verified empirically: both a plain
/// StreamController's and Stream.empty()'s cancel stay pending across
/// pumps). The NIC picker's stop() would hang the rebind forever. This
/// stub keeps every leg microtask-only — including a cancel() that
/// settles immediately — so both the initial bind and the picker's
/// stop/start rebind converge inside pump(). Real-socket rebinding,
/// real cancel semantics, is covered by the controller test.
final class _FakeDgramSocket implements RawDatagramSocket {
  @override
  StreamSubscription<RawSocketEvent> listen(
    void Function(RawSocketEvent event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _NeverEventsSubscription();

  @override
  Datagram? receive() => null;

  @override
  int send(List<int> buffer, InternetAddress address, int port) =>
      buffer.length;

  @override
  void setRawOption(RawSocketOption option) {}

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A subscription to a stream that never emits and cancels without
/// touching the event loop.
final class _NeverEventsSubscription
    implements StreamSubscription<RawSocketEvent> {
  @override
  Future<void> cancel() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
