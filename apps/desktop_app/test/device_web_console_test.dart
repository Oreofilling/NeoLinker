// Embedded device console: host-scoped certificate trust and the platform
// default of the console builder. The widget itself is never pumped here —
// it mounts a real platform view (WebView2 on Windows, WKWebView on macOS).
library;

import 'dart:io' show Platform;

import 'package:desktop_app/services/device_web_console.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';

ServerTrustChallenge _challengeFor(String host) => ServerTrustChallenge(
      protectionSpace: URLProtectionSpace(
        host: host,
        protocol: 'https',
        port: 443,
      ),
    );

void main() {
  group('serverTrustResponseFor', () {
    final console = Uri.parse('https://192.168.93.72/');

    test('trusts the self-signed cert of the device host we opened', () {
      final response = serverTrustResponseFor(
        console,
        _challengeFor('192.168.93.72'),
      );
      expect(response.action, ServerTrustAuthResponseAction.PROCEED);
    });

    test('fails closed for any other host (redirect, foreign page)', () {
      for (final host in ['example.com', '192.168.93.73', '']) {
        final response = serverTrustResponseFor(console, _challengeFor(host));
        expect(
          response.action,
          ServerTrustAuthResponseAction.CANCEL,
          reason: host,
        );
      }
    });
  });

  group('defaultWebConsoleBuilder', () {
    // The suite runs on Windows/Linux/macOS CI hosts alike: the builder is
    // engaged where an embedded web view exists (WebView2 / WKWebView) and
    // null elsewhere, where web mode keeps the system browser.
    test('follows the host platform', () {
      final builder = defaultWebConsoleBuilder();
      final embedded = Platform.isWindows || Platform.isMacOS;
      expect(builder, embedded ? isNotNull : isNull);
    });
  });

  group('web console TLS and session isolation settings', () {
    test('Windows WebView2 environment does not globally disable TLS checks', () {
      final settings = windowsWebViewEnvironmentSettings(
        r'C:\Users\demo\AppData\Roaming\NeoLinker\WebView2',
      );
      expect(
        settings.additionalBrowserArguments ?? '',
        isNot(contains('--ignore-certificate-errors')),
      );
      expect(
        settings.userDataFolder,
        r'C:\Users\demo\AppData\Roaming\NeoLinker\WebView2',
      );
    });

    test('console WebView runs incognito to isolate cookies across devices', () {
      final settings = consoleWebViewSettings();
      expect(settings.javaScriptEnabled, isTrue);
      expect(settings.incognito, isTrue);
    });
  });

  group('leavesConsoleOrigin', () {
    final console = Uri.parse('http://192.168.1.1/');

    test('returns false for requests to the console origin', () {
      const sameOrigin = [
        'http://192.168.1.1/',
        'http://192.168.1.1:80/',
        'http://192.168.1.1/api/v1/system/getDevInfo',
      ];

      for (final url in sameOrigin) {
        final leaves = leavesConsoleOrigin(console, Uri.parse(url));

        expect(leaves, isFalse, reason: url);
      }
    });

    test('returns true once the scheme, host or port differs', () {
      const otherOrigin = [
        // Scheme alone differs: same host, same port.
        'https://192.168.1.1:80/',
        'http://192.168.1.1:81/',
        'http://192.168.1.2/',
        'http://ne101.local/',
      ];

      for (final url in otherOrigin) {
        final leaves = leavesConsoleOrigin(console, Uri.parse(url));

        expect(leaves, isTrue, reason: url);
      }
    });
  });

  group('consoleErrorCodeLabel', () {
    test('prints the native code where the host maps one', () {
      // Act
      final label = consoleErrorCodeLabel(
        nativeCode: -1004,
        name: 'CANNOT_CONNECT_TO_HOST',
      );

      // Assert
      expect(label, '-1004');
    });

    test('falls back to the code name where the host maps none', () {
      // Act
      final label = consoleErrorCodeLabel(
        nativeCode: null,
        name: 'POLICY_FAILED',
      );

      // Assert
      expect(label, 'POLICY_FAILED');
    });
  });

  group('ConsoleNoticePanel', () {
    Widget host(Widget panel) => MaterialApp(home: Scaffold(body: panel));

    ConsoleNoticePanel panel({
      String? detail,
      Uri? address,
      VoidCallback? onRetry,
      VoidCallback? onBrowser,
    }) =>
        ConsoleNoticePanel(
          text: 'load failed',
          detail: detail,
          address: address,
          retryLabel: 'retry',
          onRetry: onRetry ?? () {},
          browserLabel: 'open in browser',
          onBrowser: onBrowser ?? () {},
        );

    testWidgets('runs both actions from their buttons', (tester) async {
      // Arrange
      var retries = 0;
      var opened = 0;
      await tester.pumpWidget(
        host(panel(onRetry: () => retries++, onBrowser: () => opened++)),
      );

      // Act
      await tester.tap(find.text('retry'));
      await tester.tap(find.text('open in browser'));

      // Assert
      expect(retries, 1);
      expect(opened, 1);
    });

    testWidgets('has no detail line without a reason', (tester) async {
      // Arrange
      await tester.pumpWidget(host(panel()));

      // Assert
      expect(find.text('load failed'), findsOneWidget);
      expect(find.byType(Text), findsNWidgets(3));
    });

    testWidgets('shows the engine error under the copy', (tester) async {
      // Arrange
      const detail = 'Error -1004: Could not connect to the server.';
      await tester.pumpWidget(host(panel(detail: detail)));

      // Assert
      expect(find.text(detail), findsOneWidget);
      expect(
        tester.getTopLeft(find.text(detail)).dy,
        greaterThan(tester.getTopLeft(find.text('load failed')).dy),
      );
      // The reason stays secondary to the copy: muted, like other detail
      // lines in the app.
      final context = tester.element(find.text(detail));
      final detailStyle = tester.widget<Text>(find.text(detail)).style;
      expect(
        detailStyle?.color,
        Theme.of(context).colorScheme.onSurfaceVariant,
      );
    });

    testWidgets('shows the engine error above the address that failed', (
      tester,
    ) async {
      // Arrange
      const detail = 'Error -1004: Could not connect to the server.';
      await tester.pumpWidget(
        host(
          panel(detail: detail, address: Uri.parse('http://ne101.local/')),
        ),
      );

      // Assert
      final copyTop = tester.getTopLeft(find.text('load failed')).dy;
      final detailTop = tester.getTopLeft(find.text(detail)).dy;
      final addressTop = tester.getTopLeft(find.text('http://ne101.local/')).dy;
      expect(copyTop, lessThan(detailTop));
      expect(detailTop, lessThan(addressTop));
    });

    testWidgets('skips an empty address', (tester) async {
      // Arrange
      await tester.pumpWidget(host(panel(address: Uri.parse(''))));

      // Assert
      expect(find.byType(Text), findsNWidgets(3));
    });

    testWidgets('shows the address that failed when it left the console', (
      tester,
    ) async {
      // Arrange
      await tester.pumpWidget(
        host(panel(address: Uri.parse('http://ne101.local/'))),
      );

      // Assert
      expect(find.text('http://ne101.local/'), findsOneWidget);
    });
  });
}
