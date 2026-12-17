import 'package:desktop_app/l10n/app_localizations.dart';
import 'package:desktop_app/provisioning/provisioning_controller.dart';
import 'package:desktop_app/shell/pages/history_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neolinker_ui/neolinker_ui.dart';

SessionReceipt receipt(String serial, String name, int day) => SessionReceipt(
      deviceName: name,
      serialNumber: serial,
      model: 'NE101',
      sections: const ['wifi', 'mqtt'],
      appliedAt: DateTime(2026, 12, day, 9, 30, 5),
    );

void main() {
  late ProvisioningController controller;
  late List<(String, String)> exports;
  late bool saveResult;
  final older = receipt('SERIAL-OLD', 'Camera Alpha', 1);
  final newer = receipt('SERIAL-NEW', 'Camera Beta', 2);

  setUp(() {
    controller = ProvisioningController();
    controller.sessionHistory.addAll([older, newer]);
    exports = [];
    saveResult = true;
  });
  tearDown(() => controller.dispose());

  Future<void> pumpHistory(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nlTheme(Brightness.light),
        home: Scaffold(
          body: HistoryPage(
            controller: controller,
            exportText: (name, text) async {
              exports.add((name, text));
              return saveResult;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('searches by serial, name and model, then clears the filter', (
    tester,
  ) async {
    await pumpHistory(tester);
    expect(
      tester.getTopLeft(find.text('Camera Beta')).dy,
      lessThan(tester.getTopLeft(find.text('Camera Alpha')).dy),
    );
    await tester.enterText(find.byType(TextField), '  serial-old  ');
    await tester.pump();
    expect(find.text('Camera Alpha'), findsOneWidget);
    expect(find.text('Camera Beta'), findsNothing);

    await tester.enterText(find.byType(TextField), 'BETA');
    await tester.pump();
    expect(find.text('Camera Alpha'), findsNothing);
    expect(find.text('Camera Beta'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'ne101');
    await tester.pump();
    expect(find.text('Camera Alpha'), findsOneWidget);
    expect(find.text('Camera Beta'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'missing');
    await tester.pump();
    expect(find.text('No matching receipts'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.clear));
    await tester.pump();
    expect(find.text('Camera Alpha'), findsOneWidget);
    expect(find.text('Camera Beta'), findsOneWidget);
  });

  testWidgets('opens the selected receipt and exports only that receipt', (
    tester,
  ) async {
    await pumpHistory(tester);
    await tester.tap(find.text('View receipt').last);
    await tester.pumpAndSettle();
    final text =
        tester.widget<SelectableText>(find.byType(SelectableText)).data!;
    expect(text, contains('SERIAL-OLD'));
    expect(text, contains('Camera Alpha'));
    expect(text, contains('NE101'));
    expect(text, contains('wifi, mqtt'));
    expect(text, contains('2026-12-01 09:30:05'));
    expect(text, isNot(contains('SERIAL-NEW')));

    saveResult = false;
    await tester.tap(find.text('Export receipt'));
    await tester.pump();
    expect(find.text('Exported'), findsNothing);
    saveResult = true;
    await tester.tap(find.text('Export receipt'));
    await tester.pump();
    expect(exports.last, ('neolinker-receipt-SERIAL-OLD.txt', text));
    expect(find.text('Exported'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('copies the selected receipt and dismisses with Escape', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });
    await pumpHistory(tester);
    await tester.tap(find.text('View receipt').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy result'));
    await tester.pump();
    expect(copied, contains('SERIAL-OLD'));
    expect(copied, isNot(contains('SERIAL-NEW')));
    expect(find.text('Copied'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets(
      'whole-run export remains available when a filter matches nothing', (
    tester,
  ) async {
    await pumpHistory(tester);
    await tester.enterText(find.byType(TextField), 'missing');
    await tester.pump();
    await tester.tap(find.text('Export history'));
    await tester.pump();
    expect(exports.single.$1, 'neolinker-history.txt');
    expect(exports.single.$2, contains('SERIAL-OLD'));
    expect(exports.single.$2, contains('SERIAL-NEW'));
    expect(
      exports.single.$2.indexOf('SERIAL-NEW'),
      lessThan(exports.single.$2.indexOf('SERIAL-OLD')),
    );
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('empty device name renders serial once and sanitizes export name',
      (tester) async {
    controller.sessionHistory
      ..clear()
      ..add(receipt('SN/01:BAD', '', 3));
    await pumpHistory(tester);
    expect(find.text('SN/01:BAD'), findsOneWidget);
    await tester.tap(find.text('View receipt'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Export receipt'));
    await tester.pump();
    expect(exports.last.$1, 'neolinker-receipt-SN01BAD.txt');
  });

  testWidgets('an empty run has no details and cannot be exported', (
    tester,
  ) async {
    controller.sessionHistory.clear();
    await pumpHistory(tester);
    expect(
        find.text('Nothing yet — finished runs appear here'), findsOneWidget);
    expect(find.text('View receipt'), findsNothing);
    expect(
      tester
          .widget<NLButton>(find.widgetWithText(NLButton, 'Export history'))
          .onPressed,
      isNull,
    );
  });
}
