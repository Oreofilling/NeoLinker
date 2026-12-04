import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:desktop_app/app.dart';
import 'package:desktop_app/provisioning/provisioning_controller.dart';
import 'package:desktop_app/services/settings_store.dart';

import 'provisioning_fakes.dart';
import 'package:desktop_app/l10n/app_localizations_zh.dart';

final _zh = AppLocalizationsZh();

void main() {
  // Use frame pumps because skeleton animations never settle. Inject a blocking
  // self-check for deterministic navigation on any host, and explicitly select the
  // Chinese locale.
  testWidgets('shell navigation, self-check, theme, and language switching', (tester) async {
    final source = FakeSource();
    final controller = ProvisioningController(
      environmentProbe: blockedProbe(),
      discoverySource: source,
      establishPairing: (_) async {},
      connectChannel: (_, __) async => FakeCtDevice(),
    );
    addTearDown(source.close);
    addTearDown(controller.dispose);

    tester.platformDispatcher.localesTestValue = const [Locale('zh')];
    await tester.pumpWidget(
      NeoLinkerApp(controller: controller, settings: SettingsStore.none()),
    );
    // The brand appears in both the sidebar and the self-check card.
    expect(find.text('NeoLinker'), findsNWidgets(2));
    expect(find.text(_zh.navSelfcheck), findsWidgets);
    await tester.pump(); // Self-check completes but remains blocked.

    await tester.tap(find.text(_zh.navScan));
    await tester.pump();

    // The toggle shows the CURRENT language in the Chinese UI; tapping
    // swaps to English (label flips to EN).
    await tester.tap(find.text(_zh.languageLabel));
    await tester.pump();
    expect(find.text('Environment self-check'), findsWidgets);
    expect(find.text('Scan devices'), findsWidgets);
    expect(find.text(_zh.navEmpty), findsNothing);
    expect(find.text('EN'), findsOneWidget);

    // v7c: the theme chip states the CURRENT theme (same convention as the
    // language button) — light start shows Light; tapping flips to Dark.
    await tester.tap(find.text('Light'));
    await tester.pump();
    expect(find.text('Dark'), findsOneWidget);

    await tester.tap(find.text('EN'));
    await tester.pump();
    expect(find.text(_zh.navSelfcheck), findsWidgets);
  });
}
