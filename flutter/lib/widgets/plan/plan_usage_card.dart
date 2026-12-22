import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../../models/membership.dart';
import '../../providers/membership_provider.dart';
import 'plan_badge.dart';
import 'plan_usage_bars.dart';

/// "Plan & usage" card at the top of the Projects home.
///
/// Shows the current plan badge and the two usage bars. While loading it
/// keeps its height with a placeholder; it hides itself when there is no
/// data (request failed and nothing cached).
class PlanUsageCard extends StatelessWidget {
  final VoidCallback onOpenPlan;

  const PlanUsageCard({super.key, required this.onOpenPlan});

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<MembershipProvider>();
    final membership = provider.membership;
    if (membership == null) {
      if (provider.resolved) return const SizedBox.shrink();
      return const _PlanUsageCardSkeleton();
    }
    return PlanUsageCardBody(membership: membership, onOpenPlan: onOpenPlan);
  }
}

class PlanUsageCardBody extends StatelessWidget {
  final Membership membership;
  final VoidCallback onOpenPlan;

  const PlanUsageCardBody({
    super.key,
    required this.membership,
    required this.onOpenPlan,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isTop = membership.plan == PlanId.launch;
    return Card(
      key: const ValueKey('plan-usage-card'),
      color: scheme.surfaceContainer,
      child: InkWell(
        onTap: onOpenPlan,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  PlanBadge(plan: membership.plan),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      context.tr('plan_usage_title', 'Plan & usage'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                  TextButton(
                    onPressed: onOpenPlan,
                    child: Text(
                      isTop
                          ? context.tr('plan_action_manage', 'Manage')
                          : context.tr('plan_action_upgrade', 'Upgrade'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: PlanUsageBars(membership: membership),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PlanUsageCardSkeleton extends StatelessWidget {
  const _PlanUsageCardSkeleton();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget bar(double width, double height) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(999),
      ),
    );
    return Card(
      color: scheme.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            bar(96, 24),
            const SizedBox(height: 22),
            bar(double.infinity, 8),
            const SizedBox(height: 36),
            bar(double.infinity, 8),
            const SizedBox(height: 14),
          ],
        ),
      ),
    );
  }
}
