// v7d receipt export unit tests: the plain-text renderers are pure —
// header, field labels, section join, newest-first history order — and
// the save wrapper degrades to `false` when the platform channel is
// missing (exactly the widget-test environment).
library;

import 'dart:ui' show Locale; // Locale lives in dart:ui, not flutter_test

import 'package:flutter_test/flutter_test.dart';

import 'package:desktop_app/l10n/app_localizations.dart';
import 'package:desktop_app/provisioning/provisioning_controller.dart';
import 'package:desktop_app/services/receipt_export.dart';
import 'package:desktop_app/l10n/app_localizations_zh.dart';

final _zh = AppLocalizationsZh();

SessionReceipt receipt({
  String deviceName = 'NE101-AABBCC',
  DateTime? appliedAt,
}) => SessionReceipt(
  deviceName: deviceName,
  serialNumber: 'NL24Q4001234',
  model: 'NE101',
  sections: const ['wifi', 'mqtt'],
  appliedAt: appliedAt ?? DateTime(2026, 11, 5, 14, 23, 5),
);

void main() {
  late AppLocalizations l;

  setUpAll(() async {
    l = await AppLocalizations.delegate.load(const Locale('zh'));
  });

  test('exportStamp keeps second precision and zero padding', () {
    expect(exportStamp(DateTime(2026, 11, 5, 9, 3, 7)), '2026-11-05 09:03:07');
  });

  test('formatReceiptText carries identity, sections and full stamp', () {
    final text = formatReceiptText(receipt(), l);
    expect(text, contains(_zh.exportReceiptTitle));
    expect(text, contains('${_zh.resultDeviceLabel}: NE101-AABBCC'));
    expect(text, contains('${_zh.resultSerialLabel}: NL24Q4001234'));
    expect(text, contains('${_zh.resultModelLabel}: NE101'));
    expect(text, contains('${_zh.exportSectionsLabel}: wifi, mqtt'));
    expect(text, contains('${_zh.resultAppliedAtLabel}: 2026-11-05 14:23:05'));
  });

  test('formatHistoryText lists newest first and falls back to serial', () {
    final older = receipt(appliedAt: DateTime(2026, 11, 5, 10, 0, 0));
    final newer = receipt(
      deviceName: '',
      appliedAt: DateTime(2026, 11, 5, 11, 0, 0),
    );
    final text = formatHistoryText([older, newer], l);
    expect(text, contains(_zh.histRunScope));
    // Newer receipt first (history order), empty name falls to serial.
    expect(text.indexOf('11:00:00') < text.indexOf('10:00:00'), isTrue);
    expect(text, contains('${_zh.resultDeviceLabel}: NL24Q4001234'));
  });

  test('formatHistoryText renders the empty marker with no receipts', () {
    final text = formatHistoryText(const [], l);
    expect(text, contains(_zh.histRunScope));
    expect(text, contains(_zh.histEmpty));
  });

  test('receiptExportFileName sanitizes serial numbers and handles blanks', () {
    expect(
      receiptExportFileName('NL24Q4-001_A'),
      'neolinker-receipt-NL24Q4-001_A.txt',
    );
    expect(
      receiptExportFileName('../bad:name/1'),
      'neolinker-receipt-badname1.txt',
    );
    expect(receiptExportFileName(''), 'neolinker-receipt.txt');
    expect(receiptExportFileName('///'), 'neolinker-receipt.txt');
  });

  test('exportTextFile returns false without a platform channel', () async {
    // No file_selector Windows implementation in the test VM: the save
    // dialog call must fail closed, never throw into the caller.
    expect(await exportTextFile('a.txt', 'x'), isFalse);
  });
}
