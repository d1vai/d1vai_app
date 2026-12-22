import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../l10n/app_localizations.dart';
import '../../models/membership.dart';

/// Small pill with the plan name (Free / Build / Launch).
class PlanBadge extends StatelessWidget {
  final PlanId plan;
  final bool large;

  const PlanBadge({super.key, required this.plan, this.large = false});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    late final Color background;
    late final Color foreground;
    late final IconData icon;
    switch (plan) {
      case PlanId.free:
        background = scheme.surfaceContainerHighest;
        foreground = scheme.onSurfaceVariant;
        icon = Icons.eco_outlined;
      case PlanId.build:
        background = scheme.primaryContainer;
        foreground = scheme.onPrimaryContainer;
        icon = Icons.construction_rounded;
      case PlanId.launch:
        background = scheme.primary;
        foreground = scheme.onPrimary;
        icon = Icons.rocket_launch_rounded;
    }
    return Semantics(
      label: plan.displayName,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: large ? 12 : 10,
          vertical: large ? 6 : 4,
        ),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: large ? 16 : 14, color: foreground),
            const SizedBox(width: 6),
            Text(
              plan.displayName,
              style:
                  (large
                          ? theme.textTheme.labelLarge
                          : theme.textTheme.labelMedium)
                      ?.copyWith(
                        color: foreground,
                        fontWeight: FontWeight.w700,
                      ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "Limited time" marker shown next to the Free / Build hour allowance.
/// Promotional, not a warning: warm tonal chip.
class LimitedTimeTag extends StatelessWidget {
  const LimitedTimeTag({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final status = AppStatusColors.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: status.warningContainer,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        context.tr('plan_tag_limited_time', 'Limited time'),
        style: theme.textTheme.labelSmall?.copyWith(
          color: status.onWarningContainer,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// Generic tonal tag (Popular, Current plan, Save …).
class PlanTag extends StatelessWidget {
  final String label;
  final Color? background;
  final Color? foreground;
  final IconData? icon;

  const PlanTag({
    super.key,
    required this.label,
    this.background,
    this.foreground,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final fg = foreground ?? scheme.onSecondaryContainer;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: background ?? scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 14, color: fg),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: fg,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}
