import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:go_router/go_router.dart';
import '../widgets/balance_card.dart';
import '../widgets/order_history.dart';
import '../widgets/usage_stats.dart';
import '../widgets/credit_history.dart';
import '../widgets/wallet_usage_history.dart';
import '../widgets/d1v_tab_bar_view.dart';
import '../widgets/d1v_app_bar.dart';
import '../providers/auth_provider.dart';
import '../l10n/app_localizations.dart';
import '../utils/desktop_layout.dart';
import '../widgets/login_required_view.dart';

class OrderScreen extends StatefulWidget {
  final String? initialTab;

  const OrderScreen({super.key, this.initialTab});

  @override
  State<OrderScreen> createState() => _OrderScreenState();
}

class _OrderScreenState extends State<OrderScreen>
    with TickerProviderStateMixin {
  late final TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: 3,
      vsync: this,
      initialIndex: _initialIndexFromTab(widget.initialTab),
    );
  }

  int _initialIndexFromTab(String? tab) {
    switch ((tab ?? '').trim().toLowerCase()) {
      case 'balance':
        return 0;
      case 'orders':
      case 'orderhistory':
        return 1;
      case 'usage':
      case 'dbusage':
      case 'llmusage':
      case 'builderusage':
        return 2;
      case 'price':
      case 'pricing':
        return 0;
      default:
        return 0;
    }
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final user = Provider.of<AuthProvider>(context).user;
    final loc = AppLocalizations.of(context);
    final desktop = isDesktopLayout(context);
    if (user == null) {
      return Scaffold(
        appBar: AppBar(title: Text(loc?.translate('orders_title') ?? 'Orders')),
        body: LoginRequiredView(
          message:
              loc?.translate('login_required_orders_message') ??
              'Please login first.',
          onAction: () => context.go('/login'),
        ),
      );
    }

    return Scaffold(
      appBar: D1VAppBar(
        title: Text(loc?.translate('orders_title') ?? 'Orders'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.tonalIcon(
              key: const ValueKey('orders-open-plan'),
              onPressed: () => context.push('/plan'),
              icon: const Icon(Icons.workspace_premium_outlined, size: 18),
              label: Text(context.tr('plan_title', 'Plan')),
            ),
          ),
        ],
      ),
      body: desktop
          ? DesktopContentFrame(
              maxWidth: 1440,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 260,
                    child: _OrdersDesktopRail(
                      controller: _tabController,
                      labels: [
                        loc?.translate('orders_tab_balance') ?? 'Balance',
                        loc?.translate('orders_tab_orders') ?? 'Orders',
                        loc?.translate('orders_tab_usage') ?? 'Usage',
                      ],
                    ),
                  ),
                  const SizedBox(width: 24),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildPageIntro(context),
                        const SizedBox(height: 18),
                        Expanded(
                          child: D1VTabBarView(
                            controller: _tabController,
                            children: const [
                              BalanceCard(),
                              OrdersTabContent(),
                              UsageStats(),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            )
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                  child: _buildPageIntro(context),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: D1VTabBar(
                    controller: _tabController,
                    tabs: [
                      D1VTab(
                        text: loc?.translate('orders_tab_balance') ?? 'Balance',
                      ),
                      D1VTab(
                        text: loc?.translate('orders_tab_orders') ?? 'Orders',
                      ),
                      D1VTab(
                        text: loc?.translate('orders_tab_usage') ?? 'Usage',
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: D1VTabBarView(
                    controller: _tabController,
                    children: const [
                      BalanceCard(),
                      OrdersTabContent(),
                      UsageStats(),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildPageIntro(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            AppLocalizations.of(context)?.translate('orders_title') ?? 'Orders',
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Review balance, payments, and usage from one place.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _OrdersDesktopRail extends StatelessWidget {
  final TabController controller;
  final List<String> labels;

  const _OrdersDesktopRail({required this.controller, required this.labels});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        return Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: colorScheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(
              color: colorScheme.outlineVariant.withValues(alpha: 0.6),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < labels.length; i++) ...[
                Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: () => controller.animateTo(i),
                    borderRadius: BorderRadius.circular(16),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 14,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(16),
                        color: controller.index == i
                            ? colorScheme.primary.withValues(alpha: 0.10)
                            : Colors.transparent,
                      ),
                      child: Text(
                        labels[i],
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: controller.index == i
                              ? FontWeight.w800
                              : FontWeight.w600,
                          color: controller.index == i
                              ? colorScheme.primary
                              : colorScheme.onSurface,
                        ),
                      ),
                    ),
                  ),
                ),
                if (i != labels.length - 1) const SizedBox(height: 8),
              ],
            ],
          ),
        );
      },
    );
  }
}

class OrdersTabContent extends StatefulWidget {
  const OrdersTabContent({super.key});

  @override
  State<OrdersTabContent> createState() => _OrdersTabContentState();
}

class _OrdersTabContentState extends State<OrdersTabContent>
    with TickerProviderStateMixin {
  late final TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: D1VTabBar(
            controller: _tabController,
            tabs: [
              D1VTab(
                text: loc?.translate('orders_subtab_purchases') ?? 'Purchases',
              ),
              D1VTab(
                text:
                    loc?.translate('orders_subtab_credit_history') ??
                    'Credit History',
              ),
              D1VTab(text: loc?.translate('orders_subtab_usage') ?? 'Usage'),
            ],
          ),
        ),
        Expanded(
          child: D1VTabBarView(
            controller: _tabController,
            children: const [
              OrderHistory(),
              CreditHistory(),
              WalletUsageHistory(),
            ],
          ),
        ),
      ],
    );
  }
}
