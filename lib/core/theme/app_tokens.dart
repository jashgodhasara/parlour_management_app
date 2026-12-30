import 'package:flutter/material.dart';

/// Approved Parlour Pro Design System tokens:
/// Deep Plum & Warm Rose-Gold on Warm Ivory (Light) / Deep Espresso (Dark).
class ParlourPalette {
  ParlourPalette._();

  // Light mode
  static const Color lightPrimary = Color(0xFF5B2344); // Deep Plum
  static const Color lightSecondary = Color(0xFFB76E79); // Rose Gold
  static const Color lightAccent = Color(0xFFC9A25E); // Champagne Gold
  static const Color lightBackground = Color(0xFFFAF7F4); // Warm Ivory
  static const Color lightSurface = Color(0xFFFFFFFF);
  static const Color lightSurfaceAlt = Color(0xFFF3ECEF);
  static const Color lightTextPrimary = Color(0xFF23181E);
  static const Color lightTextMuted = Color(0xFF6E5D66);
  static const Color lightBorder = Color(0xFFEAE1E6);
  static const Color lightSuccess = Color(0xFF2E7D5B);
  static const Color lightWarning = Color(0xFFC97A1B);
  static const Color lightError = Color(0xFFB83B4A);

  // Dark mode
  static const Color darkPrimary = Color(0xFFD495B8); // Soft Plum
  static const Color darkSecondary = Color(0xFFE2A8B1); // Warm Rose
  static const Color darkAccent = Color(0xFFE0BE7D); // Soft Gold
  static const Color darkBackground = Color(0xFF161114); // Deep Espresso
  static const Color darkSurface = Color(0xFF221B1F);
  static const Color darkSurfaceAlt = Color(0xFF2D2329);
  static const Color darkTextPrimary = Color(0xFFF5EEF2);
  static const Color darkTextMuted = Color(0xFFB6A3AD);
  static const Color darkBorder = Color(0xFF352A30);
  static const Color darkSuccess = Color(0xFF5CC393);
  static const Color darkWarning = Color(0xFFF0B35A);
  static const Color darkError = Color(0xFFEF7A88);
}

class ParlourRadii {
  ParlourRadii._();
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double pill = 999;
}

class ParlourSpacing {
  ParlourSpacing._();
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;
}

@immutable
class ParlourSemanticColors extends ThemeExtension<ParlourSemanticColors> {
  const ParlourSemanticColors({
    required this.accent,
    required this.success,
    required this.warning,
    required this.danger,
    required this.surfaceAlt,
    required this.border,
    required this.mutedText,
  });

  final Color accent;
  final Color success;
  final Color warning;
  final Color danger;
  final Color surfaceAlt;
  final Color border;
  final Color mutedText;

  static const light = ParlourSemanticColors(
    accent: ParlourPalette.lightAccent,
    success: ParlourPalette.lightSuccess,
    warning: ParlourPalette.lightWarning,
    danger: ParlourPalette.lightError,
    surfaceAlt: ParlourPalette.lightSurfaceAlt,
    border: ParlourPalette.lightBorder,
    mutedText: ParlourPalette.lightTextMuted,
  );

  static const dark = ParlourSemanticColors(
    accent: ParlourPalette.darkAccent,
    success: ParlourPalette.darkSuccess,
    warning: ParlourPalette.darkWarning,
    danger: ParlourPalette.darkError,
    surfaceAlt: ParlourPalette.darkSurfaceAlt,
    border: ParlourPalette.darkBorder,
    mutedText: ParlourPalette.darkTextMuted,
  );

  @override
  ParlourSemanticColors copyWith({
    Color? accent,
    Color? success,
    Color? warning,
    Color? danger,
    Color? surfaceAlt,
    Color? border,
    Color? mutedText,
  }) {
    return ParlourSemanticColors(
      accent: accent ?? this.accent,
      success: success ?? this.success,
      warning: warning ?? this.warning,
      danger: danger ?? this.danger,
      surfaceAlt: surfaceAlt ?? this.surfaceAlt,
      border: border ?? this.border,
      mutedText: mutedText ?? this.mutedText,
    );
  }

  @override
  ParlourSemanticColors lerp(
    covariant ThemeExtension<ParlourSemanticColors>? other,
    double t,
  ) {
    if (other is! ParlourSemanticColors) return this;
    return ParlourSemanticColors(
      accent: Color.lerp(accent, other.accent, t)!,
      success: Color.lerp(success, other.success, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      surfaceAlt: Color.lerp(surfaceAlt, other.surfaceAlt, t)!,
      border: Color.lerp(border, other.border, t)!,
      mutedText: Color.lerp(mutedText, other.mutedText, t)!,
    );
  }
}

extension ParlourThemeX on BuildContext {
  ParlourSemanticColors get parlourColors =>
      Theme.of(this).extension<ParlourSemanticColors>() ??
      ParlourSemanticColors.light;
}
