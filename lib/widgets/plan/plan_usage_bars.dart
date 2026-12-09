import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../l10n/app_localizations.dart';
import '../../models/membership.dart';
import 'plan_badge.dart';
import 'plan_format.dart';

/// One usage row: label (+ optional tag), value, progress bar, hint.
///
/// Colour follows the usage level: primary below 85%, amber from 85%,
/// red when the allowance is used up. Unlimited shows a full soft track.
class PlanUsageBar extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final UsageMeter meter;
  final Widget? tag;
  final String? hint;

  const PlanUsageBar({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    required this.meter,
    this.tag,
    this.hint,
  });

  static Color levelColor(BuildContext context, UsageLevel level) {
    final scheme = Theme.of(context).colorScheme;
    switch (level) {
      case UsageLevel.ok:
        return scheme.primary;
      case UsageLevel.warn:
        return AppStatusColors.of(context).warning;
      case UsageLevel.full:
        return scheme.error;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = AppStatusColors.of(context);
    final level = meter.level;
    final barColor = meter.unlimited
        ? status.success
        : levelColor(context, level);
    final valueColor = level == UsageLevel.ok
        ? scheme.onSurface
        : levelColor(context, level);
    // Keep a sliver visible once anything is used.
    final progress = meter.unlimited
        ? 1.0
        : (meter.used > 0 ? meter.progress.clamp(0.03, 1.0).toDouble() : 0.0);

    return Semantics(
      container: true,
      label: '$label: $value',
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: scheme.onSurfaceVariant),
                const SizedBox(width: 8),
                Expanded(
                  // The tag drops to its own line when label + tag + value do
                  // not fit (large fonts, narrow phones) instead of cutting
                  // the label short.
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        label,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      ?tag,
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  value,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: valueColor,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 8,
                color: meter.unlimited
                    ? barColor.withValues(alpha: 0.35)
                    : barColor,
                backgroundColor: scheme.surfaceContainerHighest,
              ),
            ),
            if ((hint ?? '').isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                hint!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: level == UsageLevel.ok
                      ? scheme.onSurfaceVariant
                      : valueColor,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The two usage rows (projects, cloud workspace hours) used by the home
/// card, the plan page and the limit sheet.
class PlanUsageBars extends StatelessWidget {
  final Membership membership;

  const PlanUsageBars({super.key, required this.membership});

  @override
  Widget build(BuildContext context) {
    final projects = membership.projectsMeter;
    final workspace = membership.workspaceMeter;

    String? projectsHint;
    if (projects.level == UsageLevel.full) {
      projectsHint = context.tr(
        'plan_usage_projects_full',
        'Project limit reached',
      );
    } else if (projects.level == UsageLevel.warn) {
      projectsHint = PlanFormat.fill(
        context.tr('plan_usage_projects_left', '{count} left'),
        {'count': PlanFormat.number(projects.remaining ?? 0)},
      );
    }

    String? workspaceHint;
    if (!workspace.unlimited) {
      final resets = PlanFormat.resetsText(context, membership);
      if (workspace.level == UsageLevel.full) {
        final used = context.tr(
          'plan_usage_workspace_full',
          'Hours used up for this month',
        );
        workspaceHint = resets == null ? used : '$used · $resets';
      } else {
        workspaceHint = resets;
      }
    }

    return Column(
      children: [
        PlanUsageBar(
          icon: Icons.folder_outlined,
          label: context.tr('plan_usage_projects', 'Projects'),
          value: PlanFormat.projectsValue(context, projects),
          meter: projects,
          hint: projectsHint,
        ),
        const SizedBox(height: 16),
        PlanUsageBar(
          icon: Icons.cloud_outlined,
          label: context.tr('plan_usage_workspace', 'Cloud workspace'),
          value: PlanFormat.workspaceValue(context, workspace),
          meter: workspace,
          tag: membership.workspaceHoursLimitedTime
              ? const LimitedTimeTag()
              : null,
          hint: workspaceHint,
        ),
      ],
    );
  }
}
