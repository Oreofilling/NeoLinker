// Stage 3: QR scanning on the guide page, driven through injected fakes
// (a camera cannot exist in `flutter test`). Real camera + zxing-cpp
// correctness is verified on the Windows box against the built app.
library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:discovery_domain/discovery_domain.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neolinker_ui/neolinker_ui.dart';
import 'package:provisioning_session/provisioning_session.dart';

import 'package:desktop_app/l10n/app_localizations.dart';
import 'package:desktop_app/provisioning/device_qr_uri.dart';
import 'package:desktop_app/provisioning/provisioning_controller.dart';
import 'package:desktop_app/shell/pages/qr_guide_page.dart';
import 'package:desktop_app/shell/pages/scan_page.dart';
import 'package:desktop_app/shell/widgets/qr_camera_scanner.dart';
import 'package:desktop_app/shell/widgets/qr_live_scanner.dart';

import 'provisioning_fakes.dart';
import 'package:desktop_app/l10n/app_localizations_zh.dart';

final _zh = AppLocalizationsZh();

const _kValidUri =
    'ctdev://guide-v1/A1B2C3?m=NE101&c=01&g=ne101_config_button_v1';

/// Frame source standing in for the camera: hands out scripted capture
/// paths, remembers when it was closed so tests can prove the loop stops.
final class FakeQrSource implements QrFrameSource {
  FakeQrSource({Object? openError})
      : frames = const [],
        _openError = openError;

  FakeQrSource.withFrames(this.frames) : _openError = null;

  final List<String> frames;
  final Object? _openError;
  int captures = 0;
  int closeCalls = 0;

  @override
  Future<void> open() async {
    if (_openError != null) throw _openError;
  }

  @override
  Future<String?> capture() async {
    final index = captures;
    captures++;
    return index < frames.length ? frames[index] : null;
  }

  @override
  Widget? buildPreview(BuildContext context) => null;

  @override
  Future<void> close() async => closeCalls++;
}

ProvisioningController _wiredController(FakeSource source) =>
    ProvisioningController(
      environmentProbe: readyProbe(),
      discoverySource: source,
      establishPairing: (_) async {},
      connectChannel: (_, __) async => FakeCtDevice(),
      // Zero hold so the virtual clock reaches the scanning phase within a
      // few pumps (the default 5s hold is for the real self-check show).
      selfCheckHold: Duration.zero,
    );

/// Single-frame pumps only — looping skeleton animations forbid
/// pumpAndSettle (same discipline as pages_test).
Future<void> _settle(WidgetTester tester, [int frames = 12]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

Future<void> _pumpGuide(
  WidgetTester tester,
  ProvisioningController controller, {
  QrFrameSource? source,
  QrImageDecoder? decoder,
  QrImagePicker? picker,
  QrRawScannerBuilder? rawScannerBuilder,
}) async {
  tester.platformDispatcher.localesTestValue = const [Locale('zh')];
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('zh'),
      theme: nlTheme(Brightness.light),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: QrGuidePage(
          controller: controller,
          onExit: () {},
          qrFrameSource: source,
          qrDecoder: decoder,
          qrImagePicker: picker,
          qrRawScannerBuilder: rawScannerBuilder,
        ),
      ),
    ),
  );
  // The real shell kicks the session off from SelfcheckPage.initState; this
  // harness never mounts it, so start the phase machine the same way.
  unawaited(controller.runSelfCheck());
}

/// Step 2's upload mode interaction: switch mode, pick, settle. The hint
/// assertions live with each test — the helper only drives the UI.
Future<void> _uploadFlow(
  WidgetTester tester,
  ProvisioningController controller,
) async {
  final modeButton = find.text(_zh.qrModeImage);
  await tester.ensureVisible(modeButton);
  await _settle(tester, 2);
  await tester.tap(modeButton);
  await _settle(tester, 2);

  final choose = find.text(_zh.qrUploadButton);
  await tester.ensureVisible(choose);
  await _settle(tester, 2);
  await tester.tap(choose);
  await _settle(tester);
}

void main() {
  testWidgets('camera scan decodes a spec QR and locates the row', (
    tester,
  ) async {
    // Arrange: one scripted frame that "decodes" to the spec example.
    final bleSource = FakeSource();
    final controller = _wiredController(bleSource);
    final qrSource = FakeQrSource.withFrames(['shot1.png']);
    Future<String?> decoder(String path) async =>
        path == 'shot1.png' ? _kValidUri : null;
    addTearDown(bleSource.close);

    await _pumpGuide(tester, controller, source: qrSource, decoder: decoder);
    await _settle(tester); // self-check passes, scanning starts

    // Act: step 1 mounts the scanner; the loop hits on the first frame.
    await tester.tap(find.text(_zh.qrNext));
    await _settle(tester);

    // Assert: auto-advanced to the match step with the suffix focused.
    expect(controller.qrFocusSuffix, 'A1B2C3');
    expect(find.text('A1B2C3'), findsWidgets);
    expect(qrSource.closeCalls, greaterThan(0)); // scanner disposed

    // The device shows up → match card states it found the row.
    bleSource.emit(sampleCandidate(macSuffix: 'A1B2C3'));
    await _settle(tester);
    expect(find.text(_zh.qrMatchFound), findsOneWidget);
    expect(find.text('NE101-A1B2C3'), findsOneWidget);

    // This harness never leaves the scan family (no connect here), so the
    // scan/sweep timers would still be armed at test end — dispose in the
    // body (addTearDown runs after the binding's pending-timer check).
    controller.dispose();
  });

  testWidgets('no camera falls back to uploading a QR image', (tester) async {
    // Arrange: a machine without a camera; the "picked" file decodes to
    // the spec example.
    final bleSource = FakeSource();
    final controller = _wiredController(bleSource);
    final qrSource = FakeQrSource(openError: QrNoCameraException());
    Future<String?> decoder(String path) async =>
        path == 'picked.png' ? _kValidUri : null;
    addTearDown(bleSource.close);

    await _pumpGuide(tester, controller,
        source: qrSource,
        decoder: decoder,
        picker: () async => 'picked.png');
    await _settle(tester);

    await tester.tap(find.text(_zh.qrNext));
    await _settle(tester);

    // Assert: the quiet no-camera hint appears, capture never runs.
    expect(find.text(_zh.qrCameraNone), findsOneWidget);
    expect(qrSource.captures, 0);

    // Act: upload mode, pick a photo — same parser, same auto-advance.
    await _uploadFlow(tester, controller);
    expect(controller.qrFocusSuffix, 'A1B2C3');
    expect(find.text('A1B2C3'), findsWidgets);

    // Same timer discipline as above: dispose before the body returns.
    controller.dispose();
  });

  testWidgets('unreadable upload stays on the step with an inline hint', (
    tester,
  ) async {
    // Arrange: the picked photo carries no decodable QR.
    final bleSource = FakeSource();
    final controller = _wiredController(bleSource);
    final qrSource = FakeQrSource(openError: QrNoCameraException());
    Future<String?> decoder(String path) async => null;
    addTearDown(bleSource.close);

    await _pumpGuide(tester, controller,
        source: qrSource,
        decoder: decoder,
        picker: () async => 'blurry.png');
    await _settle(tester);

    await tester.tap(find.text(_zh.qrNext));
    await _settle(tester);

    // Act: upload a photo that does not decode to a spec QR.
    await _uploadFlow(tester, controller);

    // Assert: the no-barcode hint, no focus, still on the input step.
    expect(find.text(_zh.qrUploadInvalid), findsOneWidget);
    expect(controller.qrFocusSuffix, isNull);
    expect(find.text(_zh.qrModeCamera), findsOneWidget);

    controller.dispose();
  });

  testWidgets('a foreign QR decodes but shows its content, no advance', (
    tester,
  ) async {
    // Arrange: the picked image carries a perfectly readable QR whose text
    // is not a ctdev:// URI (a payment or packaging code, say).
    final bleSource = FakeSource();
    final controller = _wiredController(bleSource);
    final qrSource = FakeQrSource(openError: QrNoCameraException());
    Future<String?> decoder(String path) async => 'https://example.com/pay';
    addTearDown(bleSource.close);

    await _pumpGuide(tester, controller,
        source: qrSource,
        decoder: decoder,
        picker: () async => 'foreign.png');
    await _settle(tester);

    await tester.tap(find.text(_zh.qrNext));
    await _settle(tester);

    // Act: pick the readable-but-foreign image.
    await _uploadFlow(tester, controller);

    // Assert: the foreign hint names the decoded text, and the walkthrough
    // never focuses a device.
    expect(find.textContaining(_zh.qrUploadForeign('https://example.com/pay')), findsOneWidget);
    expect(find.textContaining('https://example.com/pay'), findsOneWidget);
    expect(controller.qrFocusSuffix, isNull);
    expect(find.text(_zh.qrModeCamera), findsOneWidget);

    controller.dispose();
  });

  // macOS leg: QrLiveScanner keeps the stills loop's contract (fire once
  // on a device code, ignore everything else) but takes its raw text from
  // an injected builder, so these run on every host without a camera.
  group('QrLiveScanner', () {
    late void Function(String) emit;

    Future<void> pumpLive(
      WidgetTester tester,
      List<DeviceQrUri> decoded,
    ) => tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            theme: nlTheme(Brightness.light),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Center(
                // The guide page hosts the card in a narrower column; give
                // it a similar box so the 4:3 preview leaves room below.
                child: SizedBox(
                  width: 320,
                  child: QrLiveScanner(
                    onDecoded: decoded.add,
                    rawScannerBuilder: (context, onRaw) {
                      emit = onRaw;
                      return const SizedBox.expand();
                    },
                  ),
                ),
              ),
            ),
          ),
        );

    testWidgets('a device code fires onDecoded exactly once', (tester) async {
      final decoded = <DeviceQrUri>[];
      await pumpLive(tester, decoded);

      emit(_kValidUri);
      await tester.pump();
      expect(decoded.single.macSuffix, 'A1B2C3');

      // Later detections are ignored: the parent has already advanced.
      emit(_kValidUri);
      await tester.pump();
      expect(decoded, hasLength(1));
    });

    testWidgets('foreign text keeps scanning until a device code arrives', (
      tester,
    ) async {
      final decoded = <DeviceQrUri>[];
      await pumpLive(tester, decoded);

      emit('https://example.com/pay/123');
      emit('');
      await tester.pump();
      expect(decoded, isEmpty);

      emit(_kValidUri);
      await tester.pump();
      expect(decoded, hasLength(1));
    });
  });

  testWidgets('guide page mounts the live scanner on macOS', (tester) async {
    // Only macOS picks the live leg. Elsewhere the page keeps the stills
    // scanner, whose default source needs a real camera — out of unit scope.
    if (!Platform.isMacOS) return;
    final source = FakeSource();
    final controller = _wiredController(source);
    addTearDown(source.close);

    await _pumpGuide(
      tester,
      controller,
      rawScannerBuilder: (context, emit) => TextButton(
        onPressed: () => emit(_kValidUri),
        child: const Text('live'),
      ),
    );
    await _settle(tester); // self-check passes, scanning starts

    // Step 1 mounts the live scanner (not the stills one).
    await tester.tap(find.text(_zh.qrNext));
    await _settle(tester);
    expect(find.text('live'), findsOneWidget);

    // Its raw text flows into the same decode handler as the stills loop.
    await tester.tap(find.text('live'));
    await _settle(tester);
    expect(controller.qrFocusSuffix, 'A1B2C3');
    controller.dispose();
  });

  test('emitCaptureBarcodes forwards every barcode in a multi-code frame', () {
    final received = <String>[];
    emitCaptureBarcodes(
      [null, '', 'https://example.com/packaging', _kValidUri],
      received.add,
    );
    expect(received, ['https://example.com/packaging', _kValidUri]);
  });

  testWidgets('QrGuidePage does not spin-loop when discovery source fails to start',
      (tester) async {
    final source = FakeSource()..startError = StateError('adapter down');
    final controller = _wiredController(source);
    addTearDown(source.close);

    await _pumpGuide(
      tester,
      controller,
      source: FakeQrSource(openError: QrNoCameraException()),
    );
    await _settle(tester, 20);

    expect(controller.phase, SessionPhase.scanEmpty);
    expect(controller.lastProblem?.reason, 'source_start_failed');
    // Must not re-arm endlessly on source_start_failed.
    expect(source.startCount, 1);

    controller.dispose();
  });

  testWidgets(
      'QrGuidePage exits to scan page for non-BLE matches instead of failing',
      (tester) async {
    final source = FakeSource();
    final controller = _wiredController(source);
    var exited = false;
    final qrSource = FakeQrSource.withFrames(['shot1.png']);
    addTearDown(source.close);

    tester.platformDispatcher.localesTestValue = const [Locale('zh')];
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        theme: nlTheme(Brightness.light),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: QrGuidePage(
            controller: controller,
            onExit: () => exited = true,
            qrFrameSource: qrSource,
            qrDecoder: (_) async => _kValidUri,
          ),
        ),
      ),
    );
    unawaited(controller.runSelfCheck());
    await _settle(tester);

    await tester.tap(find.text(_zh.qrNext));
    await _settle(tester);

    // Emit a CT-Disc-only device (e.g. NE503) matching the scanned QR suffix.
    source.emit(
      DiscoveryCandidate(
        candidateId: 'ctdisc:A1B2C3@eth0',
        macSuffix: 'A1B2C3',
        modelHint: 'NE503',
        host: '192.168.1.50',
        channels: const {DiscoveryChannel.ctDisc},
        provisionable: true,
        busy: false,
        lastSeen: DateTime.now(),
      ),
    );
    await _settle(tester);

    await tester.tap(find.text(_zh.qrConnect));
    await _settle(tester);

    expect(exited, isTrue);
    expect(controller.phase, SessionPhase.resultsAvailable);
    expect(controller.qrFocusSuffix, 'A1B2C3');

    controller.dispose();
  });

  testWidgets('ScanPage jumps to qrFocusSuffix once and allows paging afterwards',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final source = FakeSource();
    final controller = _wiredController(source);
    addTearDown(source.close);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        theme: nlTheme(Brightness.light),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: ScanPage(controller: controller)),
      ),
    );
    unawaited(controller.runSelfCheck());
    await _settle(tester);

    // Emit 10 devices (page size is 8 -> 2 pages).
    for (var i = 0; i < 10; i++) {
      final suffix = i.toRadixString(16).toUpperCase().padLeft(6, '0');
      source.emit(
        sampleCandidate(candidateId: 'dev-$i', macSuffix: suffix),
      );
    }
    await _settle(tester);
    expect(find.text(_zh.scanPageInfo(1, 2)), findsOneWidget);

    // Focusing device #9 jumps once to page 2.
    controller.focusQrCandidate('000009');
    await _settle(tester);
    expect(find.text(_zh.scanPageInfo(2, 2)), findsOneWidget);

    // Clicking Prev moves back to page 1 even though qrFocusSuffix stays set.
    final prev = find.text(_zh.scanPrevPage);
    await tester.ensureVisible(prev);
    await tester.tap(prev);
    await _settle(tester);
    expect(find.text(_zh.scanPageInfo(1, 2)), findsOneWidget);

    controller.dispose();
  });
}
