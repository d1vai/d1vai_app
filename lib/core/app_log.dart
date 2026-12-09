import 'package:flutter/foundation.dart';

/// Logging policy for the app.
///
/// Verbose traces (request URLs, request/response bodies, cache hits) are
/// printed only in debug builds, or in any build compiled with
/// `--dart-define=D1V_VERBOSE_LOGS=true`. Release builds print at most a
/// one-line summary for failures, never payloads: Android's system log is
/// readable by other tooling, and building those strings costs frame time.
class AppLog {
  AppLog._();

  static const bool _optIn = bool.fromEnvironment('D1V_VERBOSE_LOGS');
  static bool? _verboseOverride;

  /// Whether verbose traces are printed.
  static bool get verbose => _verboseOverride ?? (kDebugMode || _optIn);

  /// Forces [verbose] in tests; `null` restores the build default.
  @visibleForTesting
  static set verboseOverride(bool? value) => _verboseOverride = value;

  /// Prints [message] only when [verbose]. The closure is not evaluated
  /// otherwise, so building the string (e.g. `jsonEncode(body)`) is free.
  static void v(String Function() message) {
    if (!verbose) return;
    debugPrint(message());
  }

  /// Prints a single line in every build. Callers must not pass payloads.
  static void summary(String message) {
    debugPrint(message);
  }
}
