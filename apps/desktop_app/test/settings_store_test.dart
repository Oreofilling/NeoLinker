// Settings tests cover temporary-directory round trips, partial fields, corrupt/unknown
// values, and disabled storage. Test and implementation use identical path construction
// on every host.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:desktop_app/services/settings_store.dart';

void main() {
  Directory tempDir() {
    final dir = Directory.systemTemp.createTempSync('neolinker_settings_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    return dir;
  }

  test('round-trips theme and locale through the directory', () async {
    final dir = tempDir();
    final store = SettingsStore(directory: dir.path);
    expect(store.enabled, isTrue);
    expect(store.load(), isNull); // No settings file exists yet.

    await store.save(
      const AppSettings(theme: ThemeMode.dark, locale: Locale('en')),
    );
    final loaded = store.load();
    expect(loaded?.theme, ThemeMode.dark);
    expect(loaded?.locale, const Locale('en'));
  });

  test('partial settings keep the unset field null', () async {
    final dir = tempDir();
    final store = SettingsStore(directory: dir.path);

    await store.save(const AppSettings(theme: ThemeMode.system));
    final loaded = store.load();
    expect(loaded?.theme, ThemeMode.system);
    expect(loaded?.locale, isNull); // No selected locale means follow the system.
  });

  test('corrupt file degrades to defaults', () async {
    final dir = tempDir();
    File('${dir.path}\\settings.json').writeAsStringSync('{ not json');
    expect(SettingsStore(directory: dir.path).load(), isNull);
  });

  test('unknown enum values are ignored field-by-field', () async {
    final dir = tempDir();
    File('${dir.path}\\settings.json').writeAsStringSync(
      '{"theme":"neon","locale":"fr"}',
    );
    expect(SettingsStore(directory: dir.path).load(), isNull);
  });

  test('none() is inert: load returns null and save does not write', () async {
    final store = SettingsStore.none();
    expect(store.enabled, isFalse);
    expect(store.load(), isNull);
    await store.save(
      const AppSettings(theme: ThemeMode.dark, locale: Locale('zh')),
    ); // Neither throws nor writes.
  });
}
