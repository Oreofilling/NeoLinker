import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

/// Persisted tool settings. Null fields mean "not chosen, use the default"
/// (language: follow the system locale list; theme: light).
final class AppSettings {
  const AppSettings({this.theme, this.locale});

  final ThemeMode? theme;
  final Locale? locale;

  Map<String, Object?> toJson() => {
        if (theme != null) 'theme': theme!.name,
        if (locale != null) 'locale': locale!.languageCode,
      };
}

/// Tiny JSON settings file in the user's application-data directory.
/// Windows uses %APPDATA%/NeoLinker; macOS uses
/// ~/Library/Application Support/NeoLinker. Storage failures fall back to
/// defaults instead of blocking startup.
final class SettingsStore {
  /// Platform inputs can be overridden to test default paths on any host.
  SettingsStore({
    String? directory,
    String? operatingSystem,
    Map<String, String>? environment,
  }) : _directory = directory ??
            _defaultDirectory(
              operatingSystem ?? Platform.operatingSystem,
              environment ?? Platform.environment,
            );

  /// Disabled store for tests: load returns null and save is a no-op.
  SettingsStore.none() : _directory = null;

  static String? _defaultDirectory(
    String operatingSystem,
    Map<String, String> environment,
  ) {
    final base = environment[operatingSystem == 'macos' ? 'HOME' : 'APPDATA'];
    if (base == null || base.isEmpty) return null;
    return switch (operatingSystem) {
      'macos' => '$base/Library/Application Support/NeoLinker',
      'windows' => '$base\\NeoLinker',
      _ => null,
    };
  }

  final String? _directory;
  Future<void> _pendingWrite = Future<void>.value();

  bool get enabled => _directory != null;

  /// Synchronous load at startup: the file is a few bytes and reading it
  /// before the first build avoids a locale flash.
  AppSettings? load() {
    final dir = _directory;
    if (dir == null) return null;
    try {
      final file = File.fromUri(Directory(dir).uri.resolve('settings.json'));
      if (!file.existsSync()) return null;
      final data = jsonDecode(file.readAsStringSync());
      if (data is! Map<String, Object?>) return null;
      final theme = switch (data['theme']) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        'system' => ThemeMode.system,
        _ => null,
      };
      final locale = switch (data['locale']) {
        'zh' => const Locale('zh'),
        'en' => const Locale('en'),
        _ => null,
      };
      // All-null (empty object or only unknown values) reads as "no stored
      // settings", same as a missing file.
      if (theme == null && locale == null) return null;
      return AppSettings(theme: theme, locale: locale);
    } catch (_) {
      // Missing/corrupt/unreadable: fall back to defaults.
      return null;
    }
  }

  Future<void> save(AppSettings settings) {
    final dir = _directory;
    if (dir == null) return Future<void>.value();
    final write = _pendingWrite.then((_) => _write(dir, settings));
    _pendingWrite = write;
    return write;
  }

  Future<void> _write(String dir, AppSettings settings) async {
    File? tempFile;
    try {
      await Directory(dir).create(recursive: true);
      final target = File.fromUri(Directory(dir).uri.resolve('settings.json'));
      tempFile = File.fromUri(
        Directory(dir).uri.resolve('settings.json.tmp'),
      );
      await tempFile.writeAsString(
        '${jsonEncode(settings.toJson())}\n',
        flush: true,
      );
      await tempFile.rename(target.path);
    } catch (_) {
      // Read-only profile or locked file: settings just don't persist.
      try {
        if (tempFile != null && await tempFile.exists()) {
          await tempFile.delete();
        }
      } catch (_) {}
    }
  }
}
