import 'package:flutter/material.dart';

/// Material 3 type scale.
///
/// Sizes, line heights and tracking follow the M3 baseline; titles are a
/// touch heavier for a product (not editorial) feel. Text uses the platform
/// font (Roboto / Noto on Android); `SmileySans` stays available as the
/// display face for Chinese headlines.
class AppTypography {
  AppTypography._();

  static const String fontFamilyDisplay = 'SmileySans';

  static bool _useChineseDisplayFont(Locale? locale) {
    return locale?.languageCode == 'zh';
  }

  static TextTheme getTheme(
    bool isDark, {
    Locale? locale,
    ColorScheme? scheme,
  }) {
    final Color primary =
        scheme?.onSurface ?? (isDark ? Colors.white : const Color(0xFF191C20));
    final Color secondary =
        scheme?.onSurfaceVariant ??
        (isDark ? const Color(0xFFC4C6D0) : const Color(0xFF44474E));
    final display = _useChineseDisplayFont(locale) ? fontFamilyDisplay : null;

    TextStyle s(
      double size,
      double lineHeight,
      FontWeight weight,
      double tracking, {
      Color? color,
      String? family,
    }) {
      return TextStyle(
        fontFamily: family,
        fontSize: size,
        height: lineHeight / size,
        fontWeight: weight,
        letterSpacing: tracking,
        color: color ?? primary,
      );
    }

    return TextTheme(
      displayLarge: s(57, 64, FontWeight.w400, -0.25, family: display),
      displayMedium: s(45, 52, FontWeight.w400, 0, family: display),
      displaySmall: s(36, 44, FontWeight.w400, 0, family: display),
      headlineLarge: s(32, 40, FontWeight.w600, 0, family: display),
      headlineMedium: s(28, 36, FontWeight.w600, 0, family: display),
      headlineSmall: s(24, 32, FontWeight.w600, 0, family: display),
      titleLarge: s(22, 28, FontWeight.w600, 0),
      titleMedium: s(16, 24, FontWeight.w600, 0.15),
      titleSmall: s(14, 20, FontWeight.w600, 0.1),
      bodyLarge: s(16, 24, FontWeight.w400, 0.5),
      bodyMedium: s(14, 20, FontWeight.w400, 0.25),
      bodySmall: s(12, 16, FontWeight.w400, 0.4, color: secondary),
      labelLarge: s(14, 20, FontWeight.w600, 0.1),
      labelMedium: s(12, 16, FontWeight.w600, 0.5),
      labelSmall: s(11, 16, FontWeight.w600, 0.5, color: secondary),
    );
  }
}
