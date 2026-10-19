import 'package:flutter/material.dart';
import 'dart:io';
import '../models/appearance.dart';

ThemeData buildClassroomTheme(
  AppearanceSettings appearance,
  Brightness brightness,
) {
  final p = AppPalette.from(appearance, brightness);
  final base = ThemeData(brightness: brightness, useMaterial3: true);
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(5));
  return base.copyWith(
    extensions: [p],
    colorScheme: base.colorScheme.copyWith(
      primary: p.accent,
      primaryContainer: Color.alphaBlend(
        p.accent.withValues(alpha: .12),
        p.surface,
      ),
      onPrimaryContainer: p.ink,
      onPrimary: brightness == Brightness.dark
          ? const Color(0xff1b241c)
          : Colors.white,
      secondary: p.accent,
      onSecondary: brightness == Brightness.dark
          ? const Color(0xff1b241c)
          : Colors.white,
      secondaryContainer: Color.alphaBlend(
        p.accent.withValues(alpha: .12),
        p.surface,
      ),
      onSecondaryContainer: p.ink,
      tertiary: p.accent,
      onTertiary: brightness == Brightness.dark
          ? const Color(0xff1b241c)
          : Colors.white,
      tertiaryContainer: Color.alphaBlend(
        p.accent.withValues(alpha: .12),
        p.surface,
      ),
      onTertiaryContainer: p.ink,
      surface: p.surface,
      onSurface: p.ink,
      onSurfaceVariant: p.mutedText,
      surfaceContainerHighest: Color.alphaBlend(
        p.lineColor.withValues(alpha: .35),
        p.surface,
      ),
      surfaceContainerHigh: p.surface,
      surfaceContainer: p.surface,
      surfaceContainerLow: p.canvas,
      surfaceContainerLowest: p.canvas,
      outline: p.lineColor,
      outlineVariant: p.lineColor,
      error: p.errorColor,
      surfaceTint: Colors.transparent,
    ),
    scaffoldBackgroundColor: p.canvas,
    textTheme: base.textTheme.apply(
      fontFamily: Platform.isWindows ? 'Microsoft YaHei' : null,
      bodyColor: p.ink,
      displayColor: p.ink,
    ),
    dividerColor: p.lineColor,
    dividerTheme: DividerThemeData(color: p.lineColor, thickness: 1),
    dialogTheme: DialogThemeData(
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: p.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(6),
        side: BorderSide(color: p.lineColor),
      ),
    ),
    tooltipTheme: const TooltipThemeData(
      waitDuration: Duration(milliseconds: 400),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: p.surface,
      selectedColor: Color.alphaBlend(
        p.accent.withValues(alpha: .12),
        p.surface,
      ),
      secondarySelectedColor: Color.alphaBlend(
        p.accent.withValues(alpha: .12),
        p.surface,
      ),
      surfaceTintColor: Colors.transparent,
      side: BorderSide(color: p.lineColor),
      shape: shape,
      labelStyle: TextStyle(fontSize: 12, color: p.ink),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        visualDensity: VisualDensity.compact,
        shape: WidgetStatePropertyAll(shape),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.panel,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(5)),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(5),
        borderSide: BorderSide(color: p.lineColor),
      ),
      labelStyle: TextStyle(fontSize: 12, color: p.mutedText),
      hintStyle: TextStyle(fontSize: 12, color: p.mutedText),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: p.accent,
        foregroundColor: brightness == Brightness.dark
            ? const Color(0xff1b241c)
            : Colors.white,
        shape: shape,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: p.ink,
        side: BorderSide(color: p.lineColor),
        shape: shape,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: p.accent, shape: shape),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}
