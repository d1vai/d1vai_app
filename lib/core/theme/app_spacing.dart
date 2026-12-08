import 'package:flutter/widgets.dart';

/// Spacing scale (4dp grid) shared by the redesigned screens.
class AppSpacing {
  AppSpacing._();

  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;

  /// Horizontal page margin on phones.
  static const double page = 16;

  /// Max content width on tablets / wide windows.
  static const double contentMaxWidth = 720;

  static const EdgeInsets pagePadding = EdgeInsets.symmetric(horizontal: page);
}

/// Corner radii following the Material 3 shape scale.
class AppRadius {
  AppRadius._();

  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 28;
}

/// Window size classes (Material 3): compact < 600, medium < 840, expanded.
class AppBreakpoints {
  AppBreakpoints._();

  static const double medium = 600;
  static const double expanded = 840;

  static bool isCompact(BuildContext context) =>
      MediaQuery.sizeOf(context).width < medium;
}
