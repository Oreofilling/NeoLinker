import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neolinker_ui/neolinker_ui.dart';

void main() {
  testWidgets('NLBadge, NLCard, and NLButton render in light and dark themes', (tester) async {
    for (final brightness in [Brightness.light, Brightness.dark]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: nlTheme(brightness),
          home: const Scaffold(
            body: Column(
              children: [
                NLCard(
                  child: NLBadge(
                    label: 'Pass',
                    variant: NLBadgeVariant.success,
                    dot: true,
                  ),
                ),
                NLButton(label: 'Recheck'),
              ],
            ),
          ),
        ),
      );
      expect(find.text('Pass'), findsOneWidget);
      expect(find.text('Recheck'), findsOneWidget);
    }
  });

  testWidgets('NLSkeleton animates continuously without exceptions', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: nlTheme(Brightness.light),
        home: const Scaffold(body: NLSkeleton(width: 120, height: 10)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(NLSkeleton), findsOneWidget);
  });

  testWidgets('NLLogo renders light, dark, and reversed variants', (tester) async {
    for (final brightness in [Brightness.light, Brightness.dark]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: nlTheme(brightness),
          home: const Scaffold(
            body: Row(
              children: [
                NLLogo(size: 22), // Simplified shape.
                NLLogo(size: 32), // Full shape.
                NLLogo(size: 32, onPrimary: true), // Reversed mark on a primary tile.
              ],
            ),
          ),
        ),
      );
      expect(find.byType(NLLogo), findsNWidgets(3));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
    'v7d: destructive/elevated/interactive matrix builds in both themes',
    (tester) async {
      for (final brightness in [Brightness.light, Brightness.dark]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: nlTheme(brightness),
            home: const Scaffold(
              body: Column(
                children: [
                  NLButton(label: 'Primary action', variant: NLButtonVariant.primary),
                  NLButton(label: 'Secondary action', variant: NLButtonVariant.secondary),
                  NLButton(label: 'Ghost', variant: NLButtonVariant.ghost),
                  NLButton(
                    label: 'Discard and exit',
                    variant: NLButtonVariant.destructive,
                  ),
                  NLButton(label: 'Disabled', onPressed: null),
                  NLCard(child: SizedBox(width: 20, height: 8)),
                  NLCard(elevated: true, child: SizedBox(width: 20, height: 8)),
                  NLCard(
                    interactive: true,
                    child: SizedBox(width: 20, height: 8),
                  ),
                ],
              ),
            ),
          ),
        );
        expect(find.text('Primary action'), findsOneWidget);
        expect(find.text('Discard and exit'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets('v7d: hover and pressed states render without errors', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: nlTheme(Brightness.light),
        home: const Scaffold(
          body: Center(
            child: NLButton(label: 'Hover me', variant: NLButtonVariant.secondary),
          ),
        ),
      ),
    );
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer();
    addTearDown(gesture.removePointer);
    await tester.pump();
    // Hover: move the mouse pointer onto the button, then press and release.
    await gesture.moveTo(tester.getCenter(find.text('Hover me')));
    await tester.pump(const Duration(milliseconds: 200));
    await gesture.down(tester.getCenter(find.text('Hover me')));
    await tester.pump(const Duration(milliseconds: 200));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Hover me'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
