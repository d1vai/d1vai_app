import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';

import '../../l10n/app_localizations.dart';
import '../../models/membership.dart';

/// Formatting helpers shared by every plan / usage surface.
class PlanFormat {
  PlanFormat._();

  static String fill(String template, Map<String, String> args) {
    var out = template;
    args.forEach((k, v) => out = out.replaceAll('{$k}', v));
    return out;
  }

  /// 3 -> "3", 2.6 -> "2.6", 49.96 -> "50".
  static String number(double value) {
    final rounded = (value * 10).round() / 10;
    if (rounded == rounded.roundToDouble()) return rounded.toInt().toString();
    return rounded.toStringAsFixed(1);
  }

  /// Whole number with the locale's grouping: 2000 -> "2,000" in English.
  static String count(BuildContext context, int value) {
    try {
      final tag = Localizations.localeOf(context).toLanguageTag();
      return NumberFormat.decimalPattern(tag).format(value);
    } catch (_) {
      return NumberFormat.decimalPattern('en').format(value);
    }
  }

  static String money(int cents) {
    final dollars = cents / 100.0;
    if (cents % 100 == 0) return '\$${dollars.toStringAsFixed(0)}';
    return '\$${dollars.toStringAsFixed(2)}';
  }

  static String date(BuildContext context, DateTime value) {
    final local = value.toLocal();
    try {
      final tag = Localizations.localeOf(context).toLanguageTag();
      return DateFormat.yMMMd(tag).format(local);
    } catch (_) {
      return DateFormat('yyyy-MM-dd').format(local);
    }
  }

  static String shortDate(BuildContext context, DateTime value) {
    final local = value.toLocal();
    try {
      final tag = Localizations.localeOf(context).toLanguageTag();
      return DateFormat.MMMd(tag).format(local);
    } catch (_) {
      return DateFormat('MM-dd').format(local);
    }
  }

  static String planLabel(BuildContext context, PlanId plan) {
    return fill(context.tr('plan_label', '{plan} plan'), {
      'plan': plan.displayName,
    });
  }

  static String projectsValue(BuildContext context, UsageMeter meter) {
    if (meter.unlimited) {
      return number(meter.used);
    }
    return '${number(meter.used)} / ${number(meter.limit!)}';
  }

  static String workspaceValue(BuildContext context, UsageMeter meter) {
    if (meter.unlimited) return context.tr('plan_unlimited', 'Unlimited');
    return fill(context.tr('plan_hours_value', '{used} / {limit} h'), {
      'used': number(meter.used),
      'limit': number(meter.limit!),
    });
  }

  static String hoursPerMonth(BuildContext context, int? hours) {
    if (hours == null) {
      return context.tr(
        'plan_feature_hours_unlimited',
        'Unlimited cloud workspace & agent hours',
      );
    }
    return fill(
      context.tr(
        'plan_feature_hours',
        '{hours} h / month of cloud workspace & agent',
      ),
      {'hours': hours.toString()},
    );
  }

  static String profileName(BuildContext context, String profile) {
    switch (profile.trim().toLowerCase()) {
      case 'standard':
        return context.tr('plan_profile_standard', 'Standard');
      case 'performance':
        return context.tr('plan_profile_performance', 'Performance');
      default:
        return context.tr('plan_profile_basic', 'Basic');
    }
  }

  /// "Resets Jan 1" for the monthly workspace allowance.
  static String? resetsText(BuildContext context, Membership membership) {
    final end = membership.usage.periodEnd;
    if (end == null) return null;
    return fill(context.tr('plan_usage_resets', 'Resets {date}'), {
      'date': shortDate(context, end),
    });
  }
}
