import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/api_client.dart';
import '../../core/plan_limit_bus.dart';
import '../../l10n/app_localizations.dart';
import '../../models/membership.dart';
import '../../providers/membership_provider.dart';
import 'plan_format.dart';
import 'plan_usage_bars.dart';

export '../../core/api_client.dart' show PlanLimitKind, PlanLimitException;

/// Route of the plan page (upgrade entry point).
const String kPlanRoute = '/plan';

bool _planLimitSheetOpen = false;
DateTime? _workspaceSheetDismissedAt;

/// Workspace status polling can return 40302 over and over. After the user
/// closes the sheet, automatic (bus-triggered) re-opens stay quiet for a
/// while; explicit user actions still show it.
const Duration _workspaceReopenSuppress = Duration(minutes: 5);

/// If [error] is a plan-limit error (40301 / 40302), shows the upgrade sheet
/// and returns true so the caller can skip its raw error message.
bool handlePlanLimitError(BuildContext context, Object? error) {
  final kind = PlanLimitException.kindOf(error);
  if (kind == null) return false;
  unawaited(showPlanLimitSheet(context, kind));
  return true;
}

/// Shows the unified plan-limit bottom sheet.
///
/// [automatic] marks sheets raised by the global listener rather than by a
/// direct user action; those respect the workspace re-open suppression.
Future<void> showPlanLimitSheet(
  BuildContext context,
  PlanLimitKind kind, {
  bool automatic = false,
}) async {
  if (_planLimitSheetOpen) return;
  if (automatic && kind == PlanLimitKind.workspace) {
    final dismissedAt = _workspaceSheetDismissedAt;
    if (dismissedAt != null &&
        DateTime.now().difference(dismissedAt) < _workspaceReopenSuppress) {
      return;
    }
  }
  if (!context.mounted) return;

  // Usage just changed (that is why we are here): refresh it.
  MembershipProvider? provider;
  try {
    provider = Provider.of<MembershipProvider>(context, listen: false);
    unawaited(provider.refresh());
  } catch (_) {
    provider = null;
  }

  _planLimitSheetOpen = true;
  try {
    final upgrade = await showModalBottomSheet<bool>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => PlanLimitSheet(kind: kind),
    );
    if (kind == PlanLimitKind.workspace) {
      _workspaceSheetDismissedAt = DateTime.now();
    }
    if (upgrade == true && context.mounted) {
      GoRouter.maybeOf(context)?.push(kPlanRoute);
    }
  } finally {
    _planLimitSheetOpen = false;
  }
}

@visibleForTesting
void debugResetPlanLimitSheetState() {
  _planLimitSheetOpen = false;
  _workspaceSheetDismissedAt = null;
}

/// Sheet body; pops `true` when the user chooses to see plans.
class PlanLimitSheet extends StatelessWidget {
  final PlanLimitKind kind;

  const PlanLimitSheet({super.key, required this.kind});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    Membership? membership;
    try {
      membership = context.watch<MembershipProvider>().membership;
    } catch (_) {
      membership = null;
    }
    final plan = membership?.plan ?? PlanId.free;
    final catalog = PlanCatalog.of(plan);
    final isProjects = kind == PlanLimitKind.projects;

    final title = isProjects
        ? context.tr('plan_limit_projects_title', 'Project limit reached')
        : context.tr(
            'plan_limit_workspace_title',
            'Cloud workspace hours used up',
          );

    late final String description;
    if (isProjects) {
      final limit = membership?.limits.maxProjects ?? catalog.maxProjects;
      description = PlanFormat.fill(
        context.tr(
          'plan_limit_projects_body',
          'The {plan} plan includes up to {limit} projects. Upgrade to create more, or delete projects you no longer need.',
        ),
        {'plan': plan.displayName, 'limit': PlanFormat.count(context, limit)},
      );
    } else {
      final seconds = membership?.limits.workspaceSecondsPerMonth;
      final hours = seconds != null
          ? PlanFormat.number(seconds / 3600.0)
          : (catalog.workspaceHoursPerMonth?.toString() ?? '');
      final end = membership?.usage.periodEnd;
      final base = PlanFormat.fill(
        context.tr(
          'plan_limit_workspace_body',
          'You have used all {hours} hours of cloud workspace and cloud agent time included in the {plan} plan this month. Upgrade to keep working in the cloud.',
        ),
        {'plan': plan.displayName, 'hours': hours},
      );
      description = end == null
          ? base
          : '$base ${PlanFormat.fill(context.tr('plan_limit_workspace_resets', 'Your hours reset on {date}.'), {'date': PlanFormat.date(context, end)})}';
    }

    return SingleChildScrollView(
      key: ValueKey('plan-limit-sheet-${kind.name}'),
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: scheme.errorContainer,
                shape: BoxShape.circle,
              ),
              child: Icon(
                isProjects
                    ? Icons.folder_off_outlined
                    : Icons.timer_off_outlined,
                color: scheme.onErrorContainer,
                size: 28,
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            title,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          Text(
            description,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          if (membership != null) ...[
            const SizedBox(height: 20),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    PlanFormat.planLabel(context, plan),
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 12),
                  PlanUsageBars(membership: membership),
                ],
              ),
            ),
          ],
          const SizedBox(height: 24),
          FilledButton(
            key: const ValueKey('plan-limit-upgrade'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.tr('plan_limit_view_plans', 'View plans')),
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.tr('plan_limit_later', 'Not now')),
          ),
        ],
      ),
    );
  }
}

/// Listens to [PlanLimitBus] and raises the sheet for limit errors coming
/// from anywhere in the app (terminal, chat, deploy …), so no screen shows
/// the raw backend message. Mounted once above the router's navigator.
class PlanLimitHost extends StatefulWidget {
  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  const PlanLimitHost({
    super.key,
    required this.navigatorKey,
    required this.child,
  });

  @override
  State<PlanLimitHost> createState() => _PlanLimitHostState();
}

class _PlanLimitHostState extends State<PlanLimitHost> {
  StreamSubscription<PlanLimitKind>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = PlanLimitBus.stream.listen(_onLimit);
  }

  void _onLimit(PlanLimitKind kind) {
    // Let the failing call unwind first; a screen that handles the error
    // itself then wins and this becomes a no-op.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final navContext =
          widget.navigatorKey.currentState?.overlay?.context ??
          widget.navigatorKey.currentContext;
      if (navContext == null) return;
      unawaited(showPlanLimitSheet(navContext, kind, automatic: true));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
