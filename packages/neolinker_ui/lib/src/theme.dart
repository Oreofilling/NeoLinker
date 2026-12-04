import 'package:flutter/material.dart';

import 'tokens.dart';

/// NL theme: border-only content cards, underline tabs, monochrome primary actions, and
/// skeleton loading. ThemeExtension supplies NLColors through context.nl.
ThemeData nlTheme(Brightness brightness) {
  final colors = brightness == Brightness.light ? NLColors.light : NLColors.dark;
  final base = ThemeData(brightness: brightness, useMaterial3: true);
  return base.copyWith(
    scaffoldBackgroundColor: colors.background,
    colorScheme: base.colorScheme.copyWith(
      primary: colors.primary,
      onPrimary: colors.primaryForeground,
      surface: colors.card,
      onSurface: colors.foreground,
      surfaceContainerHighest: colors.muted,
      onSurfaceVariant: colors.mutedForeground,
      error: colors.error,
      outline: colors.border,
      outlineVariant: colors.border,
    ),
    textTheme: base.textTheme.apply(
      bodyColor: colors.foreground,
      displayColor: colors.foreground,
      fontFamily: 'Plus Jakarta Sans',
      fontFamilyFallback: const ['Noto Sans SC', 'Microsoft YaHei'],
    ),
    dividerTheme: DividerThemeData(color: colors.border, thickness: 1, space: 1),
    tabBarTheme: const TabBarThemeData(
      indicatorSize: TabBarIndicatorSize.label,
      dividerColor: Colors.transparent,
    ),
    splashFactory: NoSplash.splashFactory,
    extensions: [colors],
  );
}

extension NLContext on BuildContext {
  /// Convenient design-token access, such as context.nl.primary.
  NLColors get nl => Theme.of(this).extension<NLColors>()!;
}
