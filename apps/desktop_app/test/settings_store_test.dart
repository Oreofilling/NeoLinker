// Settings tests cover platform defaults, persistence across store instances,
// partial fields, corrupt/unknown values, and disabled storage.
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
    expect(File.fromUri(dir.uri.resolve('settings.json')).existsSync(), isTrue);
    final loaded = SettingsStore(directory: dir.path).load();
    expect(loaded?.theme, ThemeMode.dark);
    expect(loaded?.locale, const Locale('en'));
    // Atomic rename must leave no temporary sibling file behind.
    expect(
      File.fromUri(dir.uri.resolve('settings.json.tmp')).existsSync(),
      isFalse,
    );
  });

  test('macOS persists in Application Support without APPDATA', () async {
    final home = tempDir();
    final environment = {'HOME': home.path};
    final store = SettingsStore(
      operatingSystem: 'macos',
      environment: environment,
    );
    expect(store.enabled, isTrue);
    await store.save(
      const AppSettings(theme: ThemeMode.dark, locale: Locale('zh')),
    );
    final file = File.fromUri(
      home.uri.resolve('Library/Application%20Support/NeoLinker/settings.json'),
    );
    expect(file.existsSync(), isTrue);
    final loaded = SettingsStore(
      operatingSystem: 'macos',
      environment: environment,
    ).load();
    expect(loaded?.theme, ThemeMode.dark);
    expect(loaded?.locale, const Locale('zh'));
  });

  test('missing or empty platform directories disable storage', () async {
    for (final os in ['macos', 'windows']) {
      for (final base in <String?>[null, '']) {
        final environment = <String, String>{
          if (base != null) (os == 'macos' ? 'HOME' : 'APPDATA'): base,
        };
        final store = SettingsStore(
          operatingSystem: os,
          environment: environment,
        );
        expect(store.enabled, isFalse);
        await store.save(const AppSettings(theme: ThemeMode.dark));
        expect(store.load(), isNull);
      }
    }
  });

  test('partial settings keep the unset field null', () async {
    final dir = tempDir();
    final store = SettingsStore(directory: dir.path);

    await store.save(const AppSettings(theme: ThemeMode.system));
    final loaded = store.load();
    expect(loaded?.theme, ThemeMode.system);
    expect(
        loaded?.locale, isNull); // No selected locale means follow the system.
  });

  test('corrupt file degrades to defaults', () async {
    final dir = tempDir();
    File.fromUri(dir.uri.resolve('settings.json'))
        .writeAsStringSync('{ not json');
    expect(SettingsStore(directory: dir.path).load(), isNull);
  });

  test('unknown enum values are ignored field-by-field', () async {
    final dir = tempDir();
    File.fromUri(dir.uri.resolve('settings.json')).writeAsStringSync(
      '{"theme":"neon","locale":"fr"}',
    );
    expect(SettingsStore(directory: dir.path).load(), isNull);
  });

  test('concurrent saves serialize in call order without corrupting JSON',
      () async {
    final dir = tempDir();
    final store = SettingsStore(directory: dir.path);
    await Future.wait([
      store.save(const AppSettings(theme: ThemeMode.dark, locale: Locale('en'))),
      store.save(const AppSettings(theme: ThemeMode.light, locale: Locale('zh'))),
    ]);
    final loaded = SettingsStore(directory: dir.path).load();
    expect(loaded?.theme, ThemeMode.light);
    expect(loaded?.locale, const Locale('zh'));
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
