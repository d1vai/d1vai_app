import 'package:d1vai_app/models/membership.dart';
import 'package:d1vai_app/screens/account_screen.dart';
import 'package:d1vai_app/screens/plan_screen.dart';
import 'package:d1vai_app/screens/projects_home_screen.dart';
import 'package:d1vai_app/services/wallet_service.dart';
import 'package:d1vai_app/widgets/plan/plan_limit_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes/app_fakes.dart';
import 'fakes/app_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(debugResetPlanLimitSheetState);

  group('Projects home', () {
    testWidgets('shows plan usage, projects and the create button', (
      tester,
    ) async {
      await pumpHarness(
        tester,
        child: const ProjectsHomeScreen(),
        membership: Membership.demo(plan: PlanId.build, projects: 4),
        projects: fakeProjects(),
      );

      expect(find.byKey(const ValueKey('plan-usage-card')), findsOneWidget);
      expect(find.text('Ceramics Shop'), findsOneWidget);
      expect(find.text('Studio CRM'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('projects-home-create')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await disposeHarness(tester);
    });

    testWidgets('search filters the list and can be cleared', (tester) async {
      final handles = await pumpHarness(
        tester,
        child: const ProjectsHomeScreen(),
        projects: fakeProjects(),
      );
      const searchKey = ValueKey('projects-home-search');
      const clearKey = ValueKey('projects-home-search-clear');

      expect(find.byKey(clearKey), findsNothing);

      await tester.enterText(find.byKey(searchKey), 'ceramics');
      await tester.pump(const Duration(milliseconds: 300));

      expect(handles.projects.searchQuery, 'ceramics');
      expect(find.text('Ceramics Shop'), findsOneWidget);
      expect(find.text('Studio CRM'), findsNothing);

      await tester.enterText(find.byKey(searchKey), 'zzz');
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.byKey(const ValueKey('projects-home-no-results')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(clearKey));
      await tester.pump(const Duration(milliseconds: 300));

      expect(handles.projects.searchQuery, isEmpty);
      expect(find.text('Studio CRM'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposeHarness(tester);
    });

    testWidgets('empty state invites creating the first project', (
      tester,
    ) async {
      await pumpHarness(tester, child: const ProjectsHomeScreen());

      expect(find.byKey(const ValueKey('projects-home-empty')), findsOneWidget);
      // One "create" action, not a floating one on top of the empty state's.
      expect(find.byKey(const ValueKey('projects-home-create')), findsNothing);
      expect(find.text('Create Project'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposeHarness(tester);
    });

    testWidgets('at the project limit, create opens the upgrade sheet', (
      tester,
    ) async {
      await pumpHarness(
        tester,
        child: const ProjectsHomeScreen(),
        membership: Membership.demo(projects: 10),
        projects: fakeProjects(),
      );

      await tester.tap(find.byKey(const ValueKey('projects-home-create')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(
        find.byKey(const ValueKey('plan-limit-sheet-projects')),
        findsOneWidget,
      );
      expect(find.text('Project limit reached'), findsWidgets);
      expect(find.byKey(const ValueKey('plan-limit-upgrade')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposeHarness(tester);
    });
  });

  group('Plan limit sheet', () {
    testWidgets('explains used-up workspace hours', (tester) async {
      await pumpHarness(
        tester,
        child: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () =>
                    showPlanLimitSheet(context, PlanLimitKind.workspace),
                child: const Text('open'),
              ),
            ),
          ),
        ),
        membership: Membership.demo(workspaceHours: 3),
      );

      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(
        find.byKey(const ValueKey('plan-limit-sheet-workspace')),
        findsOneWidget,
      );
      expect(find.text('Cloud workspace hours used up'), findsOneWidget);
      expect(find.textContaining('all 3 hours'), findsOneWidget);

      await tester.tap(find.text('Not now'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(
        find.byKey(const ValueKey('plan-limit-sheet-workspace')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await disposeHarness(tester);
    });
  });

  group('Plan screen', () {
    testWidgets('lists the three tiers with prices and wallet credit', (
      tester,
    ) async {
      await pumpHarness(
        tester,
        child: PlanScreen(walletService: FakeWalletService()),
        size: const Size(412, 3200),
      );

      for (final id in const ['free', 'build', 'launch']) {
        expect(find.byKey(ValueKey('plan-card-$id')), findsOneWidget);
      }
      expect(find.text('Popular'), findsOneWidget);
      expect(find.text(r'$19'), findsWidgets);
      expect(find.text(r'$49'), findsWidgets);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('plan-credit-build')),
          matching: find.textContaining(
            r'$19 wallet credit included every month',
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('plan-credit-launch')),
          matching: find.textContaining(
            r'$49 wallet credit included every month',
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('plan-current-tag-free')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('plan-comparison')), findsOneWidget);
      expect(find.byKey(const ValueKey('plan-wallet-card')), findsOneWidget);
      expect(find.text('Limited time'), findsWidgets);

      await tester.tap(find.textContaining('Yearly'));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text(r'$190'), findsWidgets);
      expect(find.text(r'$490'), findsWidgets);
      // Yearly packages grant their credit once a year, not every month.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('plan-credit-build')),
          matching: find.textContaining(
            r'$228 wallet credit included every year',
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('plan-credit-launch')),
          matching: find.textContaining(
            r'$588 wallet credit included every year',
          ),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await disposeHarness(tester);
    });

    testWidgets('promises only what the plans include', (tester) async {
      await pumpHarness(
        tester,
        child: PlanScreen(walletService: FakeWalletService()),
        size: const Size(412, 3200),
      );

      for (final claim in const [
        'Custom domain',
        'Priority support',
        'Community support',
      ]) {
        expect(find.textContaining(claim), findsNothing, reason: claim);
      }
      // Free 10 / Build 200 / Launch 2000 projects, 3 h / 50 h / unlimited,
      // basic / standard / performance containers with 5 / 15 / 50 GiB.
      expect(find.text('Up to 10 projects'), findsOneWidget);
      expect(find.text('Up to 200 projects'), findsOneWidget);
      // Grouped with the locale's separator.
      expect(find.text('Up to 2,000 projects'), findsOneWidget);
      expect(
        find.text('3 h / month of cloud workspace & agent'),
        findsOneWidget,
      );
      expect(
        find.text('50 h / month of cloud workspace & agent'),
        findsOneWidget,
      );
      expect(
        find.text('Unlimited cloud workspace & agent hours'),
        findsOneWidget,
      );
      expect(find.text('Basic container · 5 GiB storage'), findsOneWidget);
      expect(find.text('Standard container · 15 GiB storage'), findsOneWidget);
      expect(
        find.text('Performance container · 50 GiB storage'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await disposeHarness(tester);
    });

    testWidgets('names no wallet credit when the packages are unknown', (
      tester,
    ) async {
      await pumpHarness(
        tester,
        child: PlanScreen(
          walletService: FakeWalletService(packagesAvailable: false),
        ),
        size: const Size(412, 3200),
      );

      expect(find.textContaining('wallet credit included every'), findsNothing);
      expect(find.byKey(const ValueKey('plan-credit-build')), findsNothing);
      expect(find.byKey(const ValueKey('plan-credit-launch')), findsNothing);
      expect(find.text('Wallet credit / month'), findsNothing);
      // The published prices still show.
      expect(find.text(r'$19'), findsWidgets);
      expect(find.text(r'$49'), findsWidgets);
      expect(tester.takeException(), isNull);
      await disposeHarness(tester);
    });

    testWidgets('gifted plans say so and offer no cancellation', (
      tester,
    ) async {
      await pumpHarness(
        tester,
        child: PlanScreen(walletService: FakeWalletService()),
        membership: Membership.demo(
          plan: PlanId.launch,
          source: MembershipSource.grant,
          expiresAt: DateTime.utc(2027, 3, 1),
        ),
        size: const Size(412, 3200),
      );

      expect(find.textContaining('Gifted by d1v'), findsOneWidget);
      expect(find.byKey(const ValueKey('plan-cancel')), findsNothing);
      expect(
        find.byKey(const ValueKey('plan-current-tag-launch')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await disposeHarness(tester);
    });

    testWidgets('a live subscription can be cancelled after confirming', (
      tester,
    ) async {
      final wallet = FakeWalletService(
        subscription: const SubscriptionState(
          canCancel: true,
          canResume: false,
          packageName: 'build-monthly',
        ),
        orders: fakeOrders(),
      );
      await pumpHarness(
        tester,
        child: PlanScreen(walletService: wallet),
        membership: Membership.demo(
          plan: PlanId.build,
          expiresAt: DateTime.utc(2027, 1, 1),
        ),
        size: const Size(412, 3200),
      );

      expect(find.byKey(const ValueKey('plan-resume')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('plan-cancel')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Cancel subscription?'), findsOneWidget);
      expect(wallet.cancelCalls, 0);

      await tester.tap(find.byKey(const ValueKey('plan-cancel-confirm')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(wallet.cancelCalls, 1);
      expect(tester.takeException(), isNull);
      await disposeHarness(tester);
    });

    testWidgets('a cancelled subscription can be resumed', (tester) async {
      final wallet = FakeWalletService(
        subscription: const SubscriptionState(
          canCancel: false,
          canResume: true,
          packageName: 'build-monthly',
        ),
      );
      await pumpHarness(
        tester,
        child: PlanScreen(walletService: wallet),
        membership: Membership.demo(plan: PlanId.build),
        size: const Size(412, 3200),
      );

      expect(find.byKey(const ValueKey('plan-cancel')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('plan-resume')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(wallet.resumeCalls, 1);
      expect(tester.takeException(), isNull);
      await disposeHarness(tester);
    });
  });

  group('Account screen', () {
    testWidgets('groups settings and has no two-factor entry', (tester) async {
      await pumpHarness(
        tester,
        child: AccountScreen(balanceLoader: () async => 23.5),
        membership: Membership.demo(plan: PlanId.build),
        size: const Size(412, 1800),
      );

      for (final key in const [
        'account-profile',
        'account-plan-card',
        'account-wallet',
        'account-orders',
        'account-api-keys',
        'account-theme',
        'account-language',
        'account-help',
        'account-about',
        'account-sign-out',
        'account-delete',
      ]) {
        expect(find.byKey(ValueKey(key)), findsOneWidget, reason: key);
      }
      expect(find.text('maker@example.com'), findsWidgets);
      expect(find.textContaining(r'$23.50'), findsOneWidget);
      expect(find.textContaining('2FA'), findsNothing);
      expect(find.textContaining('Two-factor'), findsNothing);
      expect(find.textContaining('Two-Factor'), findsNothing);
      expect(tester.takeException(), isNull);
      await disposeHarness(tester);
    });

    testWidgets('sign out asks for confirmation first', (tester) async {
      await pumpHarness(
        tester,
        child: AccountScreen(balanceLoader: () async => 0),
        size: const Size(412, 1800),
      );

      await tester.tap(find.byKey(const ValueKey('account-sign-out')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Sign out?'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('account-sign-out-confirm')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await disposeHarness(tester);
    });
  });
}
