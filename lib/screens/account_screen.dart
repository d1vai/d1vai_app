import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../core/app_info.dart';
import '../core/theme/app_spacing.dart';
import '../l10n/app_localizations.dart';
import '../models/membership.dart';
import '../models/user.dart';
import '../providers/auth_provider.dart';
import '../providers/locale_provider.dart';
import '../providers/membership_provider.dart';
import '../providers/theme_provider.dart';
import '../services/wallet_service.dart';
import '../widgets/avatar_image.dart';
import '../widgets/login_required_view.dart';
import '../widgets/plan/plan_badge.dart';
import '../widgets/plan/plan_format.dart';
import '../widgets/plan/plan_limit_sheet.dart';
import '../widgets/settings/settings_entry_hero.dart';
import '../widgets/settings/settings_group.dart';

typedef BalanceLoader = Future<double> Function();

/// Account tab: profile header, plan summary, then grouped settings
/// (billing, developer, preferences, support, account).
class AccountScreen extends StatefulWidget {
  /// Test hook; defaults to the wallet API.
  final BalanceLoader? balanceLoader;

  const AccountScreen({super.key, this.balanceLoader});

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  double? _balance;
  int? _balanceUserId;

  Future<void> _loadBalance(int userId) async {
    _balanceUserId = userId;
    try {
      final loader = widget.balanceLoader;
      final double value;
      if (loader != null) {
        value = await loader();
      } else {
        final balance = await WalletService().getBalance();
        value =
            balance.totalBalanceUsd ??
            (balance.balanceExpiringUsd + balance.balanceNonExpiringUsd);
      }
      if (!mounted || _balanceUserId != userId) return;
      setState(() => _balance = value);
    } catch (_) {
      // The wallet row simply shows no amount.
    }
  }

  Future<void> _refresh() async {
    final auth = context.read<AuthProvider>();
    final user = auth.user;
    await Future.wait<void>([
      context.read<MembershipProvider>().refresh(),
      if (user != null) _loadBalance(user.id),
    ]);
  }

  String _themeLabel(AppThemeMode mode) {
    switch (mode) {
      case AppThemeMode.light:
        return context.tr('light_mode', 'Light Mode');
      case AppThemeMode.dark:
        return context.tr('dark_mode', 'Dark Mode');
      case AppThemeMode.system:
        return context.tr('system_mode', 'System');
    }
  }

  Future<void> _chooseTheme() async {
    final provider = context.read<ThemeProvider>();
    final selected = await showModalBottomSheet<AppThemeMode>(
      context: context,
      useRootNavigator: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final current = provider.themeMode;
        Widget option(AppThemeMode mode, IconData icon) {
          final isSelected = mode == current;
          return ListTile(
            key: ValueKey('account-theme-${mode.name}'),
            leading: Icon(icon),
            title: Text(_themeLabel(mode)),
            trailing: isSelected
                ? Icon(
                    Icons.check_rounded,
                    color: Theme.of(sheetContext).colorScheme.primary,
                  )
                : null,
            selected: isSelected,
            onTap: () => Navigator.of(sheetContext).pop(mode),
          );
        }

        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                child: Text(
                  sheetContext.tr('choose_theme', 'Choose Theme'),
                  style: Theme.of(sheetContext).textTheme.titleLarge,
                ),
              ),
              option(AppThemeMode.system, Icons.brightness_auto_outlined),
              option(AppThemeMode.light, Icons.light_mode_outlined),
              option(AppThemeMode.dark, Icons.dark_mode_outlined),
              const SizedBox(height: 12),
            ],
          ),
        );
      },
    );
    if (selected != null) await provider.setThemeMode(selected);
  }

  void _showAbout() {
    showAboutDialog(
      context: context,
      applicationName: 'd1v.ai',
      applicationVersion: kAppVersion,
      applicationIcon: Icon(
        Icons.apps_rounded,
        size: 40,
        color: Theme.of(context).colorScheme.primary,
      ),
      children: [
        Text(
          context.tr(
            'about_description',
            'An AI-powered app development platform.',
          ),
        ),
      ],
    );
  }

  Future<void> _confirmSignOut() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.logout_rounded),
        title: Text(dialogContext.tr('account_sign_out_title', 'Sign out?')),
        content: Text(
          dialogContext.tr(
            'account_sign_out_body',
            'You will need to sign in again to see your projects.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(dialogContext.tr('cancel', 'Cancel')),
          ),
          FilledButton(
            key: const ValueKey('account-sign-out-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(dialogContext.tr('logout', 'Logout')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final auth = context.read<AuthProvider>();
    try {
      await auth.logout();
    } catch (_) {
      // Still leave the signed-in area.
    }
    if (mounted) context.go('/login');
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final user = auth.user;
    final locale = context.watch<LocaleProvider>();
    final themeMode = context.watch<ThemeProvider>().themeMode;

    if (user != null && _balanceUserId != user.id) {
      final id = user.id;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _balanceUserId != id) unawaited(_loadBalance(id));
      });
    }

    final groups = <Widget>[
      if (user == null)
        LoginRequiredView(
          variant: LoginRequiredVariant.compactCard,
          message: context.tr(
            'login_required_settings_message',
            'Please login first.',
          ),
          onAction: () => context.go('/login'),
        )
      else ...[
        _ProfileHeader(user: user, onTap: () => context.push('/profile')),
        const _PlanSummaryCard(),
        SettingsGroup(
          title: context.tr('account_section_billing', 'Billing'),
          children: [
            SettingsTile(
              key: const ValueKey('account-wallet'),
              leading: const Icon(Icons.account_balance_wallet_outlined),
              title: context.tr('account_wallet', 'Wallet'),
              subtitle: context.tr(
                'account_wallet_subtitle',
                'Balance, top-ups and credits',
              ),
              value: _balance == null
                  ? null
                  : '\$${_balance!.toStringAsFixed(2)}',
              onTap: () => context.push('/orders?tab=balance'),
            ),
            SettingsTile(
              key: const ValueKey('account-orders'),
              leading: const Icon(Icons.receipt_long_outlined),
              title: context.tr('account_orders', 'Orders & usage'),
              subtitle: context.tr(
                'account_orders_subtitle',
                'Purchases, credit history and usage',
              ),
              onTap: () => context.push('/orders?tab=orders'),
            ),
          ],
        ),
        SettingsGroup(
          title: context.tr('developer', 'Developer'),
          children: [
            SettingsTile(
              key: const ValueKey('account-api-keys'),
              leading: SettingsEntryHero(
                tag: SettingsEntryHero.developerTag,
                icon: Icons.key_outlined,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              title: context.tr('account_api_keys', 'API keys & GitHub'),
              subtitle: context.tr(
                'developer_settings_subtitle',
                'Connections, keys, editor, and API diagnostics.',
              ),
              onTap: () => context.push('/settings/developer'),
            ),
            SettingsTile(
              key: const ValueKey('account-invites'),
              leading: const Icon(Icons.group_add_outlined),
              title: context.tr('invites', 'Invites'),
              onTap: () => context.push('/settings/invites'),
            ),
          ],
        ),
      ],
      SettingsGroup(
        title: context.tr('account_section_preferences', 'Preferences'),
        children: [
          SettingsTile(
            key: const ValueKey('account-theme'),
            leading: const Icon(Icons.palette_outlined),
            title: context.tr('theme_title', 'Theme'),
            value: _themeLabel(themeMode),
            onTap: _chooseTheme,
          ),
          SettingsTile(
            key: const ValueKey('account-language'),
            leading: const Icon(Icons.language_rounded),
            title: context.tr('language', 'Language'),
            value: locale.currentLanguageName,
            onTap: () => context.push('/settings/language'),
          ),
          if (user != null)
            SettingsTile(
              key: const ValueKey('account-notifications'),
              leading: SettingsEntryHero(
                tag: SettingsEntryHero.notificationsTag,
                icon: Icons.notifications_outlined,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              title: context.tr('notifications', 'Notifications'),
              onTap: () => context.push('/settings/notifications'),
            ),
        ],
      ),
      SettingsGroup(
        title: context.tr('account_section_support', 'Support'),
        children: [
          SettingsTile(
            key: const ValueKey('account-help'),
            leading: SettingsEntryHero(
              tag: SettingsEntryHero.helpSupportTag,
              icon: Icons.help_outline_rounded,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            title: context.tr('help_support', 'Help & Support'),
            onTap: () => context.push('/settings/help'),
          ),
          SettingsTile(
            key: const ValueKey('account-about'),
            leading: const Icon(Icons.info_outline_rounded),
            title: context.tr('about_title', 'About'),
            value: 'v$kAppVersion',
            onTap: _showAbout,
          ),
        ],
      ),
      if (user != null)
        SettingsGroup(
          title: context.tr('nav_account', 'Account'),
          children: [
            SettingsTile(
              key: const ValueKey('account-sign-out'),
              leading: const Icon(Icons.logout_rounded),
              title: context.tr('logout', 'Logout'),
              onTap: _confirmSignOut,
            ),
            SettingsTile(
              key: const ValueKey('account-delete'),
              leading: SettingsEntryHero(
                tag: SettingsEntryHero.accountDataTag,
                icon: Icons.delete_outline_rounded,
                color: Theme.of(context).colorScheme.error,
              ),
              foreground: Theme.of(context).colorScheme.error,
              title: context.tr('account_delete', 'Delete account'),
              subtitle: context.tr(
                'account_data_subtitle',
                'Data export and account deletion',
              ),
              onTap: () => context.push('/settings/account-data'),
            ),
          ],
        ),
    ];

    return Scaffold(
      appBar: AppBar(title: Text(context.tr('nav_account', 'Account'))),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final horizontal =
                ((constraints.maxWidth - AppSpacing.contentMaxWidth) / 2).clamp(
                  AppSpacing.page,
                  double.infinity,
                ) +
                0.0;
            return ListView.separated(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                horizontal,
                AppSpacing.sm,
                horizontal,
                AppSpacing.xxl,
              ),
              itemCount: groups.length,
              separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.xl),
              itemBuilder: (context, index) => groups[index],
            );
          },
        ),
      ),
    );
  }
}

class _ProfileHeader extends StatelessWidget {
  final User user;
  final VoidCallback onTap;

  const _ProfileHeader({required this.user, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final name = user.companyName.trim().isNotEmpty
        ? user.companyName.trim()
        : ((user.email ?? '').contains('@')
              ? user.email!.split('@').first
              : context.tr('account_default_name', 'd1v user'));
    return Card(
      child: InkWell(
        key: const ValueKey('account-profile'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              AvatarImage(
                key: ValueKey(user.picture),
                imageUrl: user.picture.isEmpty ? 'placeholder' : user.picture,
                size: 64,
                borderRadius: BorderRadius.circular(32),
                fit: BoxFit.cover,
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleLarge,
                    ),
                    if ((user.email ?? '').isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        user.email!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Tooltip(
                message: context.tr('account_edit_profile', 'Edit profile'),
                child: Icon(
                  Icons.edit_outlined,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Compact plan summary linking to the plan page.
class _PlanSummaryCard extends StatelessWidget {
  const _PlanSummaryCard();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final provider = context.watch<MembershipProvider>();
    final membership = provider.membership;
    final plan = membership?.plan ?? PlanId.free;

    String? detail;
    if (membership != null) {
      final parts = <String>[
        PlanFormat.fill(
          context.tr('account_plan_projects', '{value} projects'),
          {
            'value': PlanFormat.projectsValue(
              context,
              membership.projectsMeter,
            ),
          },
        ),
        membership.workspaceUnlimited
            ? context.tr(
                'account_plan_hours_unlimited',
                'Unlimited cloud hours',
              )
            : PlanFormat.fill(
                context.tr('account_plan_hours', '{value} cloud hours'),
                {
                  'value': PlanFormat.workspaceValue(
                    context,
                    membership.workspaceMeter,
                  ),
                },
              ),
      ];
      detail = parts.join(' · ');
      if (membership.isGrant) {
        final expires = membership.expiresAt;
        final grant = expires == null
            ? context.tr('plan_grant_note_forever', 'Gifted by d1v')
            : PlanFormat.fill(
                context.tr('plan_grant_note', 'Gifted by d1v · expires {date}'),
                {'date': PlanFormat.date(context, expires)},
              );
        detail = '$grant\n$detail';
      }
    }

    return Card(
      key: const ValueKey('account-plan-card'),
      color: scheme.surfaceContainer,
      child: InkWell(
        onTap: () => context.push(kPlanRoute),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  PlanBadge(plan: plan, large: true),
                  const Spacer(),
                  Icon(
                    Icons.chevron_right_rounded,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                PlanFormat.planLabel(context, plan),
                style: theme.textTheme.titleMedium,
              ),
              if (detail != null) ...[
                const SizedBox(height: 4),
                Text(
                  detail,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              FilledButton.tonal(
                key: const ValueKey('account-plan-action'),
                onPressed: () => context.push(kPlanRoute),
                child: Text(
                  plan == PlanId.launch
                      ? context.tr('account_plan_manage', 'Manage plan')
                      : context.tr('account_plan_upgrade', 'View plans'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
