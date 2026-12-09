import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../core/theme/app_spacing.dart';
import '../core/theme/app_theme.dart';
import '../l10n/app_localizations.dart';
import '../models/membership.dart';
import '../models/package_info.dart';
import '../models/payment.dart';
import '../providers/auth_provider.dart';
import '../providers/membership_provider.dart';
import '../services/stripe_payment_service.dart';
import '../services/wallet_service.dart';
import '../utils/error_utils.dart';
import '../utils/navigation_utils.dart';
import '../widgets/adaptive_modal.dart';
import '../widgets/login_required_view.dart';
import '../widgets/plan/plan_badge.dart';
import '../widgets/plan/plan_format.dart';
import '../widgets/plan/plan_usage_bars.dart';
import '../widgets/topup_dialog.dart';
import '../widgets/upgrade_plans_panel.dart';

/// Plan page: current plan & usage, the three plan cards (monthly / yearly),
/// a feature comparison, subscription management, wallet and recent orders.
///
/// Purchases go through the existing Stripe PaymentSheet flow
/// (`POST /api/package_order/subscribe-plan-app`).
class PlanScreen extends StatefulWidget {
  /// Test hook; defaults to the real wallet API.
  final WalletService? walletService;

  const PlanScreen({super.key, this.walletService});

  @override
  State<PlanScreen> createState() => _PlanScreenState();
}

class _PlanScreenState extends State<PlanScreen> {
  late final WalletService _wallet = widget.walletService ?? WalletService();

  bool _yearly = false;
  bool _loadedOnce = false;
  List<PackageInfo> _packages = const [];
  double? _balance;
  SubscriptionState _subscription = SubscriptionState.none;
  List<PaymentTransaction> _orders = const [];
  String? _busyPackageId;
  bool _managing = false;
  final List<Timer> _refreshTimers = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_load());
    });
  }

  @override
  void dispose() {
    for (final timer in _refreshTimers) {
      timer.cancel();
    }
    super.dispose();
  }

  bool get _signedIn => context.read<AuthProvider>().user != null;

  Future<void> _load() async {
    final signedIn = _signedIn;
    final membership = context.read<MembershipProvider>();

    Future<T?> guarded<T>(Future<T> Function() body) async {
      try {
        return await body();
      } catch (e) {
        debugPrint('Plan page section failed to load: $e');
        return null;
      }
    }

    // Each section may fail on its own; apply whatever arrived in one
    // rebuild instead of one rebuild per request.
    final packagesFuture = guarded(() => _wallet.getPackages(publicOnly: true));
    final balanceFuture = signedIn ? guarded(_wallet.getBalance) : null;
    final subscriptionFuture = signedIn
        ? guarded(_wallet.getSubscriptionState)
        : null;
    final ordersFuture = signedIn
        ? guarded(() => _wallet.getTransactions(limit: 5))
        : null;
    final membershipFuture = signedIn ? guarded(membership.refresh) : null;

    final packages = await packagesFuture;
    final balance = await balanceFuture;
    final subscription = await subscriptionFuture;
    final orders = await ordersFuture;
    await membershipFuture;
    if (!mounted) return;
    setState(() {
      if (packages != null) _packages = packages;
      if (balance != null) {
        _balance =
            balance.totalBalanceUsd ??
            (balance.balanceExpiringUsd + balance.balanceNonExpiringUsd);
      }
      if (subscription != null) _subscription = subscription;
      if (orders != null) _orders = orders;
      _loadedOnce = true;
    });
  }

  /// Payment confirmation reaches the backend through a webhook, so the new
  /// plan may show up a few seconds later: refresh now and again shortly.
  /// A second purchase replaces the pending follow-ups instead of stacking.
  void _refreshAfterPurchase() {
    for (final timer in _refreshTimers) {
      timer.cancel();
    }
    _refreshTimers.clear();
    unawaited(_load());
    for (final seconds in const [3, 8, 20]) {
      _refreshTimers.add(
        Timer(Duration(seconds: seconds), () {
          if (mounted) unawaited(_load());
        }),
      );
    }
  }

  PackageInfo? _packageFor(PlanId plan, {required bool yearly}) {
    if (plan == PlanId.free) return null;
    for (final package in _packages) {
      if (package.planGroup != plan.wireName) continue;
      if (yearly ? package.isYearly : package.isMonthly) return package;
    }
    return null;
  }

  void _snack(String message, {bool error = false}) {
    final messenger = ScaffoldMessenger.of(context);
    final scheme = Theme.of(context).colorScheme;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            message,
            style: error ? TextStyle(color: scheme.onErrorContainer) : null,
          ),
          backgroundColor: error ? scheme.errorContainer : null,
        ),
      );
  }

  Future<void> _subscribe(PlanId plan) async {
    if (!_signedIn) {
      context.go('/login?redirect=${Uri.encodeQueryComponent('/plan')}');
      return;
    }
    // iOS keeps using the App Store purchase flow of the legacy panel.
    if (Theme.of(context).platform == TargetPlatform.iOS) {
      await showAdaptiveModal<void>(
        context: context,
        builder: (sheetContext) => UpgradePlansPanel(
          showAsDrawer: true,
          onClose: () => Navigator.of(sheetContext).maybePop(),
        ),
      );
      _refreshAfterPurchase();
      return;
    }

    final package = _packageFor(plan, yearly: _yearly);
    if (package == null) {
      _snack(
        context.tr(
          'plan_package_unavailable',
          'This plan is not available right now. Pull to refresh and try again.',
        ),
        error: true,
      );
      return;
    }
    if (!StripePaymentService.isConfigured) {
      _snack(
        context.tr(
          'topup_unconfigured',
          'Stripe mobile payment is not configured in this build.',
        ),
        error: true,
      );
      return;
    }

    setState(() => _busyPackageId = package.id.toString());
    try {
      final response = await _wallet.subscribePlanApp(
        packageId: package.id.toString(),
      );
      final clientSecret = response['client_secret'] as String?;
      if (clientSecret == null || clientSecret.isEmpty) {
        throw Exception('Missing client secret');
      }
      await StripePaymentService.presentPaymentSheet(
        clientSecret: clientSecret,
        amountUsd: package.priceUsd,
        currencyCode: package.stripeCurrency.toUpperCase(),
      );
      if (!mounted) return;
      _snack(
        PlanFormat.fill(
          context.tr(
            'plan_purchase_success',
            'Payment received. Your {plan} plan will be active in a moment.',
          ),
          {'plan': plan.displayName},
        ),
      );
      _refreshAfterPurchase();
    } catch (e) {
      if (!mounted) return;
      final text = e.toString().toLowerCase();
      // The user closing the PaymentSheet is not an error worth a red bar.
      if (text.contains('cancel')) {
        _snack(context.tr('plan_purchase_cancelled', 'Payment cancelled.'));
      } else {
        _snack(
          context
              .tr('upgrade_subscription_failed', 'Subscription failed: {error}')
              .replaceAll('{error}', humanizeError(e)),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busyPackageId = null);
    }
  }

  Future<void> _cancelSubscription() async {
    final membership = context.read<MembershipProvider>().membership;
    final expires = membership?.expiresAt;
    final body = expires == null
        ? context.tr(
            'plan_cancel_body',
            'Your plan stays active until the end of the period you already paid for. After that your account moves to the Free plan.',
          )
        : PlanFormat.fill(
            context.tr(
              'plan_cancel_body_date',
              'Your plan stays active until {date}. After that your account moves to the Free plan.',
            ),
            {'date': PlanFormat.date(context, expires)},
          );
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          dialogContext.tr('plan_cancel_title', 'Cancel subscription?'),
        ),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(dialogContext.tr('plan_cancel_keep', 'Keep plan')),
          ),
          FilledButton.tonal(
            key: const ValueKey('plan-cancel-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(
              dialogContext.tr('plan_cancel_confirm', 'Cancel subscription'),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _managing = true);
    try {
      await _wallet.cancelPlan();
      if (!mounted) return;
      _snack(
        context.tr(
          'plan_cancel_done',
          'Subscription cancelled. Your plan stays active until the period ends.',
        ),
      );
      await _load();
    } catch (e) {
      if (mounted) _snack(humanizeError(e), error: true);
    } finally {
      if (mounted) setState(() => _managing = false);
    }
  }

  Future<void> _resumeSubscription() async {
    setState(() => _managing = true);
    try {
      await _wallet.resumePlan();
      if (!mounted) return;
      _snack(context.tr('plan_resume_done', 'Subscription resumed.'));
      await _load();
    } catch (e) {
      if (mounted) _snack(humanizeError(e), error: true);
    } finally {
      if (mounted) setState(() => _managing = false);
    }
  }

  Future<void> _topUp() async {
    await showAdaptiveModal<void>(
      context: context,
      builder: (_) => TopUpDialog(
        onSuccess: () {
          if (mounted) _refreshAfterPurchase();
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final user = context.watch<AuthProvider>().user;
    final membership = context.watch<MembershipProvider>().membership;
    final currentPlan = user == null ? null : membership?.plan;
    final isIOS = theme.platform == TargetPlatform.iOS;

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => NavigationUtils.popOrGo(context, '/dashboard'),
        ),
        title: Text(context.tr('plan_title', 'Plan')),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= AppBreakpoints.expanded;
            final maxWidth = wide ? 1080.0 : AppSpacing.contentMaxWidth;
            final horizontal =
                ((constraints.maxWidth - maxWidth) / 2).clamp(
                  AppSpacing.page,
                  double.infinity,
                ) +
                0.0;

            final cards = [
              for (final entry in PlanCatalog.all)
                _PlanCard(
                  key: ValueKey('plan-card-${entry.id.name}'),
                  entry: entry,
                  yearly: _yearly,
                  package: _packageFor(entry.id, yearly: _yearly),
                  monthlyPackage: _packageFor(entry.id, yearly: false),
                  packagesLoaded: _loadedOnce,
                  currentPlan: currentPlan,
                  busy:
                      _busyPackageId != null &&
                      _busyPackageId ==
                          _packageFor(entry.id, yearly: _yearly)?.id.toString(),
                  enabled: _busyPackageId == null,
                  fillHeight: wide,
                  onSubscribe: () => _subscribe(entry.id),
                ),
            ];

            final children = <Widget>[
              if (user == null)
                LoginRequiredView(
                  variant: LoginRequiredVariant.compactCard,
                  message: context.tr(
                    'plan_login_hint',
                    'Sign in to see your plan and usage.',
                  ),
                  onAction: () => context.go(
                    '/login?redirect=${Uri.encodeQueryComponent('/plan')}',
                  ),
                )
              else if (membership != null)
                _CurrentPlanCard(
                  membership: membership,
                  subscription: _subscription,
                  managing: _managing,
                  onCancel: isIOS ? null : _cancelSubscription,
                  onResume: isIOS ? null : _resumeSubscription,
                )
              else if (!_loadedOnce)
                const _LoadingCard(),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.tr('plan_choose_title', 'Choose a plan'),
                    style: theme.textTheme.titleLarge,
                  ),
                  const SizedBox(height: AppSpacing.md),
                  SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<bool>(
                      key: const ValueKey('plan-billing-toggle'),
                      showSelectedIcon: false,
                      segments: [
                        ButtonSegment(
                          value: false,
                          label: Text(
                            context.tr('upgrade_billing_monthly', 'Monthly'),
                            textAlign: TextAlign.center,
                          ),
                        ),
                        ButtonSegment(
                          value: true,
                          label: Text(
                            context.tr(
                              'plan_billing_yearly_save',
                              'Yearly · 2 months free',
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
                      selected: {_yearly},
                      onSelectionChanged: (value) =>
                          setState(() => _yearly = value.first),
                    ),
                  ),
                ],
              ),
              if (wide)
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < cards.length; i++) ...[
                        if (i > 0) const SizedBox(width: AppSpacing.lg),
                        Expanded(child: cards[i]),
                      ],
                    ],
                  ),
                )
              else
                Column(
                  children: [
                    for (var i = 0; i < cards.length; i++) ...[
                      if (i > 0) const SizedBox(height: AppSpacing.lg),
                      cards[i],
                    ],
                  ],
                ),
              Text(
                isIOS
                    ? context.tr(
                        'plan_footer_ios',
                        'Subscriptions are billed through the App Store.',
                      )
                    : (StripePaymentService.isConfigured
                          ? context.tr(
                              'plan_footer',
                              'Secure payment by Stripe. Cancel anytime; your plan stays active until the end of the paid period.',
                            )
                          : context.tr(
                              'topup_unconfigured',
                              'Stripe mobile payment is not configured in this build.',
                            )),
                style: theme.textTheme.bodySmall,
              ),
              _ComparisonCard(
                monthlyCreditCents: {
                  for (final entry in PlanCatalog.all)
                    if ((_packageFor(entry.id, yearly: false)?.creditCents ??
                            0) >
                        0)
                      entry.id: _packageFor(
                        entry.id,
                        yearly: false,
                      )!.creditCents,
                },
              ),
              if (user != null) ...[
                _WalletCard(
                  balance: _balance,
                  onTopUp: isIOS ? null : _topUp,
                  onDetails: () => context.push('/orders?tab=balance'),
                ),
                _RecentOrdersCard(
                  orders: _orders,
                  loaded: _loadedOnce,
                  onViewAll: () => context.push('/orders?tab=orders'),
                ),
              ],
            ];

            return ListView.separated(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                horizontal,
                AppSpacing.sm,
                horizontal,
                AppSpacing.xxl,
              ),
              itemCount: children.length,
              separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.xl),
              itemBuilder: (context, index) => children[index],
            );
          },
        ),
      ),
    );
  }
}

class _LoadingCard extends StatelessWidget {
  const _LoadingCard();

  @override
  Widget build(BuildContext context) {
    return const Card(
      child: SizedBox(
        height: 160,
        child: Center(child: CircularProgressIndicator()),
      ),
    );
  }
}

class _CurrentPlanCard extends StatelessWidget {
  final Membership membership;
  final SubscriptionState subscription;
  final bool managing;
  final VoidCallback? onCancel;
  final VoidCallback? onResume;

  const _CurrentPlanCard({
    required this.membership,
    required this.subscription,
    required this.managing,
    required this.onCancel,
    required this.onResume,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final expires = membership.expiresAt;

    String? note;
    IconData noteIcon = Icons.info_outline_rounded;
    if (membership.isGrant) {
      noteIcon = Icons.card_giftcard_rounded;
      note = expires == null
          ? context.tr('plan_grant_note_forever', 'Gifted by d1v')
          : PlanFormat.fill(
              context.tr('plan_grant_note', 'Gifted by d1v · expires {date}'),
              {'date': PlanFormat.date(context, expires)},
            );
    } else if (membership.isSubscription && expires != null) {
      noteIcon = Icons.event_repeat_rounded;
      note = PlanFormat.fill(
        subscription.canResume
            ? context.tr('plan_ends_on', 'Cancelled · active until {date}')
            : context.tr('plan_renews_on', 'Current period ends {date}'),
        {'date': PlanFormat.date(context, expires)},
      );
    } else if (membership.plan == PlanId.free) {
      note = context.tr(
        'plan_free_note',
        'You are on the Free plan. Upgrade any time for more projects and cloud hours.',
      );
    }

    final showCancel = subscription.canCancel && onCancel != null;
    final showResume =
        !subscription.canCancel &&
        subscription.canResume &&
        membership.isSubscription &&
        onResume != null;

    return Card(
      key: const ValueKey('plan-current-card'),
      color: scheme.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    context.tr('plan_current_title', 'Current plan'),
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                PlanBadge(plan: membership.plan, large: true),
              ],
            ),
            if (note != null) ...[
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(noteIcon, size: 18, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      note,
                      key: const ValueKey('plan-current-note'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 16),
            PlanUsageBars(membership: membership),
            const SizedBox(height: 16),
            Wrap(
              spacing: 16,
              runSpacing: 8,
              children: [
                _Spec(
                  icon: Icons.memory_rounded,
                  text: PlanFormat.fill(
                    context.tr('plan_spec_container', '{profile} container'),
                    {
                      'profile': PlanFormat.profileName(
                        context,
                        membership.limits.workspaceProfile,
                      ),
                    },
                  ),
                ),
                if (membership.limits.workspaceStorageGib != null)
                  _Spec(
                    icon: Icons.sd_storage_outlined,
                    text: PlanFormat.fill(
                      context.tr('plan_spec_storage', '{size} GiB storage'),
                      {
                        'size': membership.limits.workspaceStorageGib
                            .toString(),
                      },
                    ),
                  ),
              ],
            ),
            if (showCancel || showResume) ...[
              const SizedBox(height: 16),
              const Divider(),
              const SizedBox(height: 8),
              // Title and action share a line when they fit and stack when
              // they do not (large fonts, long translations).
              SizedBox(
                width: double.infinity,
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  runSpacing: 4,
                  children: [
                    Text(
                      context.tr('plan_manage_title', 'Manage subscription'),
                      style: theme.textTheme.titleSmall,
                    ),
                    if (managing)
                      const SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(strokeWidth: 3),
                      )
                    else if (showCancel)
                      TextButton(
                        key: const ValueKey('plan-cancel'),
                        onPressed: onCancel,
                        style: TextButton.styleFrom(
                          foregroundColor: scheme.error,
                        ),
                        child: Text(
                          context.tr(
                            'plan_cancel_confirm',
                            'Cancel subscription',
                          ),
                        ),
                      )
                    else
                      FilledButton.tonal(
                        key: const ValueKey('plan-resume'),
                        onPressed: onResume,
                        child: Text(
                          context.tr('plan_resume', 'Resume subscription'),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Spec extends StatelessWidget {
  final IconData icon;
  final String text;

  const _Spec({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 18, color: scheme.onSurfaceVariant),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            text,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}

class _PlanCard extends StatelessWidget {
  final PlanCatalogEntry entry;
  final bool yearly;
  final PackageInfo? package;
  final PackageInfo? monthlyPackage;

  /// False until the package list was requested once; the wallet credit line
  /// keeps its place meanwhile.
  final bool packagesLoaded;

  /// `null` when signed out or not loaded yet.
  final PlanId? currentPlan;
  final bool busy;
  final bool enabled;

  /// Cards sit side by side and share a height: pin the button to the bottom.
  final bool fillHeight;
  final VoidCallback onSubscribe;

  const _PlanCard({
    super.key,
    required this.entry,
    required this.yearly,
    required this.package,
    required this.monthlyPackage,
    required this.packagesLoaded,
    required this.currentPlan,
    required this.busy,
    required this.enabled,
    required this.fillHeight,
    required this.onSubscribe,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = AppStatusColors.of(context);
    final plan = entry.id;
    final isFree = plan == PlanId.free;
    final isCurrent = currentPlan == plan;
    final popular =
        plan == PlanId.launch ||
        (package?.marketingTag ?? '').toLowerCase() == 'popular';
    final highlighted = popular && !isCurrent;

    final priceCents =
        package?.price ??
        (yearly ? entry.yearlyPriceCents : entry.monthlyPriceCents);
    final monthlyCents = monthlyPackage?.price ?? entry.monthlyPriceCents;
    // Wallet credit is granted per billing period and only the backend
    // package knows the amount: no package, no claim.
    final creditCents = package?.creditCents ?? 0;
    final yearlySaving = monthlyCents * 12 - priceCents;

    final features = <({String text, bool limited})>[
      (
        text: PlanFormat.fill(
          context.tr('plan_feature_projects', 'Up to {count} projects'),
          {'count': PlanFormat.count(context, entry.maxProjects)},
        ),
        limited: false,
      ),
      (
        text: PlanFormat.hoursPerMonth(context, entry.workspaceHoursPerMonth),
        limited: entry.workspaceHoursLimitedTime,
      ),
      (
        text: PlanFormat.fill(
          context.tr(
            'plan_feature_container',
            '{profile} container · {size} GiB storage',
          ),
          {
            'profile': PlanFormat.profileName(context, entry.workspaceProfile),
            'size': entry.workspaceStorageGib.toString(),
          },
        ),
        limited: false,
      ),
    ];

    Widget? action;
    if (isCurrent) {
      action = OutlinedButton(
        onPressed: null,
        child: Text(context.tr('plan_current_title', 'Current plan')),
      );
    } else if (!isFree) {
      final rank = currentPlan?.rank ?? 0;
      final label = PlanFormat.fill(
        plan.rank > rank
            ? context.tr('plan_cta_upgrade', 'Upgrade to {plan}')
            : context.tr('plan_cta_switch', 'Switch to {plan}'),
        {'plan': plan.displayName},
      );
      final child = busy
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            )
          : Text(label);
      final onPressed = enabled && !busy ? onSubscribe : null;
      action = highlighted
          ? FilledButton(
              key: ValueKey('plan-subscribe-${plan.name}'),
              onPressed: onPressed,
              child: child,
            )
          // Outlined, not tonal: the pale tonal fill made an enabled
          // upgrade look disabled. The popular plan stays the filled one.
          : OutlinedButton(
              key: ValueKey('plan-subscribe-${plan.name}'),
              onPressed: onPressed,
              style: OutlinedButton.styleFrom(
                foregroundColor: scheme.primary,
                side: BorderSide(color: scheme.primary, width: 1.5),
              ),
              child: child,
            );
    }

    return Card(
      color: highlighted ? scheme.surfaceContainerHigh : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        side: BorderSide(
          color: highlighted
              ? scheme.primary
              : (isCurrent ? scheme.outline : scheme.outlineVariant),
          width: highlighted ? 2 : 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  plan.displayName,
                  style: theme.textTheme.titleLarge?.copyWith(fontSize: 24),
                ),
                if (popular)
                  PlanTag(
                    label: context.tr('plan_tag_popular', 'Popular'),
                    icon: Icons.star_rounded,
                    background: scheme.primary,
                    foreground: scheme.onPrimary,
                  ),
                if (isCurrent)
                  PlanTag(
                    key: ValueKey('plan-current-tag-${plan.name}'),
                    label: context.tr('plan_current_title', 'Current plan'),
                    icon: Icons.check_rounded,
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              switch (plan) {
                PlanId.free => context.tr(
                  'plan_tagline_free',
                  'Try d1v and ship your first ideas.',
                ),
                PlanId.build => context.tr(
                  'plan_tagline_build',
                  'For builders working on real projects.',
                ),
                PlanId.launch => context.tr(
                  'plan_tagline_launch',
                  'For teams shipping to production.',
                ),
              },
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  PlanFormat.money(priceCents),
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontSize: 36,
                    height: 44 / 36,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      isFree
                          ? context.tr('plan_price_forever', 'forever')
                          : (yearly
                                ? context.tr('plan_price_per_year', '/ year')
                                : context.tr(
                                    'plan_price_per_month',
                                    '/ month',
                                  )),
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            if (!isFree && yearly && yearlySaving > 0) ...[
              const SizedBox(height: 4),
              Text(
                PlanFormat.fill(
                  context.tr(
                    'plan_yearly_saving',
                    'Save {amount} compared with paying monthly',
                  ),
                  {'amount': PlanFormat.money(yearlySaving)},
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: status.success,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            const SizedBox(height: 16),
            if (isFree || creditCents > 0 || !packagesLoaded) ...[
              Container(
                key: ValueKey('plan-credit-${plan.name}'),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: isFree || creditCents <= 0
                      ? scheme.surfaceContainerHighest
                      : scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.account_balance_wallet_rounded,
                      color: isFree || creditCents <= 0
                          ? scheme.onSurfaceVariant
                          : scheme.onPrimaryContainer,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        isFree
                            ? context.tr(
                                'plan_credit_free',
                                'No wallet credit included — top up when you need it',
                              )
                            : (creditCents <= 0
                                  // Still loading: hold the line's place.
                                  ? ''
                                  : PlanFormat.fill(
                                      yearly
                                          ? context.tr(
                                              'plan_credit_included_yearly',
                                              '{amount} wallet credit included every year',
                                            )
                                          : context.tr(
                                              'plan_credit_included',
                                              '{amount} wallet credit included every month',
                                            ),
                                      {'amount': PlanFormat.money(creditCents)},
                                    )),
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: isFree
                              ? scheme.onSurfaceVariant
                              : scheme.onPrimaryContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
            ],
            for (final feature in features)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.check_rounded, size: 20, color: scheme.primary),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(feature.text, style: theme.textTheme.bodyMedium),
                          if (feature.limited) const LimitedTimeTag(),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            if (action != null) ...[
              if (fillHeight) const Spacer(),
              const SizedBox(height: 8),
              action,
            ],
          ],
        ),
      ),
    );
  }
}

class _ComparisonCard extends StatelessWidget {
  /// Wallet credit of each paid plan's monthly package, as reported by the
  /// backend. Empty until the packages load; the row is left out meanwhile.
  final Map<PlanId, int> monthlyCreditCents;

  const _ComparisonCard({required this.monthlyCreditCents});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    const plans = PlanCatalog.all;
    final no = Icon(Icons.remove_rounded, size: 18, color: scheme.outline);

    // Values are single words or figures: shrink them a little on narrow
    // screens / large fonts instead of breaking them mid-word.
    Widget text(String value, {bool strong = false}) => FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        value,
        maxLines: 1,
        softWrap: false,
        textAlign: TextAlign.center,
        style: theme.textTheme.bodySmall?.copyWith(
          color: scheme.onSurface,
          fontWeight: strong ? FontWeight.w700 : FontWeight.w400,
        ),
      ),
    );

    final rows = <(String, List<Widget>)>[
      (
        context.tr('plan_compare_price', 'Price / month'),
        [for (final p in plans) text(PlanFormat.money(p.monthlyPriceCents))],
      ),
      if (monthlyCreditCents.isNotEmpty)
        (
          context.tr('plan_compare_credit', 'Wallet credit / month'),
          [
            for (final p in plans)
              (monthlyCreditCents[p.id] ?? 0) <= 0
                  ? no
                  : text(
                      PlanFormat.money(monthlyCreditCents[p.id]!),
                      strong: true,
                    ),
          ],
        ),
      (
        context.tr('plan_usage_projects', 'Projects'),
        [for (final p in plans) text(PlanFormat.count(context, p.maxProjects))],
      ),
      (
        context.tr(
          'plan_compare_hours',
          'Cloud workspace & agent hours / month',
        ),
        [
          for (final p in plans)
            text(
              p.workspaceHoursPerMonth == null
                  ? context.tr('plan_unlimited', 'Unlimited')
                  : '${p.workspaceHoursPerMonth} h${p.workspaceHoursLimitedTime ? ' *' : ''}',
            ),
        ],
      ),
      (
        context.tr('plan_compare_container', 'Container'),
        [
          for (final p in plans)
            text(PlanFormat.profileName(context, p.workspaceProfile)),
        ],
      ),
      (
        context.tr('plan_compare_storage', 'Storage'),
        [for (final p in plans) text('${p.workspaceStorageGib} GiB')],
      ),
    ];

    TableRow row(Widget label, List<Widget> cells, {bool header = false}) {
      return TableRow(
        decoration: header
            ? null
            : BoxDecoration(
                border: Border(top: BorderSide(color: scheme.outlineVariant)),
              ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 12, 8, 12),
            child: label,
          ),
          for (final cell in cells)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 2),
              child: Center(child: cell),
            ),
        ],
      );
    }

    return Card(
      key: const ValueKey('plan-comparison'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.tr('plan_compare_title', 'Compare plans'),
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Table(
              columnWidths: const {
                0: FlexColumnWidth(1.7),
                1: FlexColumnWidth(1),
                2: FlexColumnWidth(1.1),
                3: FlexColumnWidth(1.35),
              },
              defaultVerticalAlignment: TableCellVerticalAlignment.middle,
              children: [
                row(const SizedBox.shrink(), [
                  for (final p in plans)
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        p.id.displayName,
                        maxLines: 1,
                        softWrap: false,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.labelLarge,
                      ),
                    ),
                ], header: true),
                for (final r in rows)
                  row(
                    Text(
                      r.$1,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    r.$2,
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              context.tr(
                'plan_compare_limited_note',
                '* Limited-time allowance; it may change later.',
              ),
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

class _WalletCard extends StatelessWidget {
  final double? balance;
  final VoidCallback? onTopUp;
  final VoidCallback onDetails;

  const _WalletCard({
    required this.balance,
    required this.onTopUp,
    required this.onDetails,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      key: const ValueKey('plan-wallet-card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.account_balance_wallet_outlined,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    context.tr('plan_wallet_title', 'Wallet balance'),
                    style: theme.textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              balance == null ? '—' : '\$${balance!.toStringAsFixed(2)}',
              style: theme.textTheme.titleLarge?.copyWith(
                fontSize: 28,
                height: 36 / 28,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              context.tr(
                'plan_wallet_hint',
                'Wallet credit pays for AI usage, databases and deployments.',
              ),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                if (onTopUp != null)
                  FilledButton.tonalIcon(
                    key: const ValueKey('plan-topup'),
                    onPressed: onTopUp,
                    icon: const Icon(Icons.add_rounded),
                    label: Text(context.tr('topup', 'Top up')),
                  ),
                OutlinedButton(
                  onPressed: onDetails,
                  child: Text(
                    context.tr('plan_wallet_details', 'Credits & usage'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _RecentOrdersCard extends StatelessWidget {
  final List<PaymentTransaction> orders;
  final bool loaded;
  final VoidCallback onViewAll;

  const _RecentOrdersCard({
    required this.orders,
    required this.loaded,
    required this.onViewAll,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final shown = orders.take(3).toList(growable: false);
    return Card(
      key: const ValueKey('plan-orders-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    context.tr('plan_orders_title', 'Order history'),
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                TextButton(
                  onPressed: onViewAll,
                  child: Text(context.tr('dashboard_view_all', 'View All')),
                ),
              ],
            ),
          ),
          if (shown.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Text(
                loaded
                    ? context.tr('plan_orders_empty', 'No orders yet.')
                    : context.tr('loading', 'Loading...'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            )
          else
            for (var i = 0; i < shown.length; i++) ...[
              if (i > 0) const Divider(indent: 16),
              ListTile(
                title: Text(
                  shown[i].productName ??
                      context.tr('plan_orders_item', 'Order'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  [
                    if (DateTime.tryParse(shown[i].createdAt ?? '') != null)
                      PlanFormat.date(
                        context,
                        DateTime.parse(shown[i].createdAt!),
                      ),
                    shown[i].status,
                  ].join(' · '),
                ),
                trailing: Text(
                  '\$${shown[i].amount.toStringAsFixed(2)}',
                  style: theme.textTheme.titleSmall,
                ),
              ),
            ],
          const SizedBox(height: 4),
        ],
      ),
    );
  }
}
