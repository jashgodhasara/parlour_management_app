import 'package:flutter/material.dart';
import 'app_tokens.dart';

/// Shared Parlour Pro Light & Dark ThemeData built from [ParlourPalette].
/// Uses Poppins with clean Gujarati & Devanagari fallbacks.
class ParlourTheme {
  ParlourTheme._();

  static const List<String> _fontFallback = [
    'Poppins',
    'Inter',
    'Noto Sans Gujarati',
    'Noto Sans Devanagari',
    'Segoe UI',
    'sans-serif',
  ];

  static TextStyle numericStyle({
    double fontSize = 22,
    FontWeight fontWeight = FontWeight.w700,
    Color? color,
  }) {
    return TextStyle(
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
  }

  static ThemeData light({Color? brandPrimaryOverride}) {
    final primary = brandPrimaryOverride ?? ParlourPalette.lightPrimary;
    final colorScheme = ColorScheme(
      brightness: Brightness.light,
      primary: primary,
      onPrimary: Colors.white,
      primaryContainer: const Color(0xFFF4E6EE),
      onPrimaryContainer: primary,
      secondary: ParlourPalette.lightSecondary,
      onSecondary: Colors.white,
      secondaryContainer: const Color(0xFFF7EAEC),
      onSecondaryContainer: const Color(0xFF5A2A32),
      tertiary: ParlourPalette.lightAccent,
      onTertiary: ParlourPalette.lightTextPrimary,
      error: ParlourPalette.lightError,
      onError: Colors.white,
      errorContainer: const Color(0xFFFBE9EC),
      onErrorContainer: ParlourPalette.lightError,
      surface: ParlourPalette.lightSurface,
      onSurface: ParlourPalette.lightTextPrimary,
      onSurfaceVariant: ParlourPalette.lightTextMuted,
      outline: ParlourPalette.lightBorder,
      outlineVariant: ParlourPalette.lightBorder,
      surfaceContainerHighest: ParlourPalette.lightSurfaceAlt,
    );

    return _buildBase(
      colorScheme: colorScheme,
      scaffoldBg: ParlourPalette.lightBackground,
      semantic: ParlourSemanticColors.light,
    );
  }

  static ThemeData dark({Color? brandPrimaryOverride}) {
    final primary = brandPrimaryOverride ?? ParlourPalette.darkPrimary;
    final colorScheme = ColorScheme(
      brightness: Brightness.dark,
      primary: primary,
      onPrimary: const Color(0xFF28101E),
      primaryContainer: const Color(0xFF3E2233),
      onPrimaryContainer: ParlourPalette.darkTextPrimary,
      secondary: ParlourPalette.darkSecondary,
      onSecondary: const Color(0xFF33181D),
      secondaryContainer: const Color(0xFF3B2429),
      onSecondaryContainer: ParlourPalette.darkTextPrimary,
      tertiary: ParlourPalette.darkAccent,
      onTertiary: const Color(0xFF2B200B),
      error: ParlourPalette.darkError,
      onError: const Color(0xFF381016),
      errorContainer: const Color(0xFF471F26),
      onErrorContainer: ParlourPalette.darkError,
      surface: ParlourPalette.darkSurface,
      onSurface: ParlourPalette.darkTextPrimary,
      onSurfaceVariant: ParlourPalette.darkTextMuted,
      outline: ParlourPalette.darkBorder,
      outlineVariant: ParlourPalette.darkBorder,
      surfaceContainerHighest: ParlourPalette.darkSurfaceAlt,
    );

    return _buildBase(
      colorScheme: colorScheme,
      scaffoldBg: ParlourPalette.darkBackground,
      semantic: ParlourSemanticColors.dark,
    );
  }

  static ThemeData _buildBase({
    required ColorScheme colorScheme,
    required Color scaffoldBg,
    required ParlourSemanticColors semantic,
  }) {
    final base = ThemeData(
      useMaterial3: true,
      brightness: colorScheme.brightness,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: scaffoldBg,
      fontFamilyFallback: _fontFallback,
      extensions: [semantic],
    );

    return base.copyWith(
      appBarTheme: AppBarTheme(
        backgroundColor: colorScheme.surface,
        foregroundColor: colorScheme.onSurface,
        elevation: 0,
        scrolledUnderElevation: 0.5,
        centerTitle: false,
        titleTextStyle: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w600,
          color: colorScheme.onSurface,
          fontFamilyFallback: _fontFallback,
        ),
        shape: Border(
          bottom: BorderSide(color: semantic.border, width: 1),
        ),
      ),
      cardTheme: CardThemeData(
        color: colorScheme.surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(ParlourRadii.lg),
          side: BorderSide(color: semantic.border),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colorScheme.surface,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(ParlourRadii.md),
          borderSide: BorderSide(color: semantic.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(ParlourRadii.md),
          borderSide: BorderSide(color: semantic.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(ParlourRadii.md),
          borderSide: BorderSide(color: colorScheme.primary, width: 1.5),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 44),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(ParlourRadii.md),
          ),
          textStyle: const TextStyle(fontWeight: FontWeight.w600),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 44),
          side: BorderSide(color: semantic.border),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(ParlourRadii.md),
          ),
          textStyle: const TextStyle(fontWeight: FontWeight.w600),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: colorScheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(ParlourRadii.lg),
        ),
      ),
      chipTheme: base.chipTheme.copyWith(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(ParlourRadii.pill),
        ),
        side: BorderSide(color: semantic.border),
      ),
      dividerTheme: DividerThemeData(
        color: semantic.border,
        thickness: 1,
        space: 1,
      ),
    );
  }
}
