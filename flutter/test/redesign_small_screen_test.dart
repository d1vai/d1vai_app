// Layout and accessibility guards for the redesigned screens on a small
// phone (360x800) with large text (1.3x), in English and Chinese.
//
// The test font draws every glyph as a full square, which is wider than any
// real typeface: a layout that survives here has room to spare on a device.
import 'package:d1vai_app/models/membership.dart';
import 'package:d1vai_app/screens/account_screen.dart';
import 'package:d1vai_app/screens/plan_screen.dart';
import 'package:d1vai_app/screens/projects_home_screen.dart';
import 'package:d1vai_app/services/wallet_service.dart';
import 'package:d1vai_app/widgets/adaptive_modal.dart';
import 'package:d1vai_app/widgets/plan/plan_limit_sheet.dart';
import 'package:d1vai_app/widgets/topup_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes/app_fakes.dart';
import 'fakes/app_harness.dart';

const _phone = Size(360, 800);
const _largeText = 1.3;

/// Scrolls the first vertical scrollable to its end, one screen at a time,
/// so every lazily built child is laid out at least once.
Future<void> _scrollThrough(WidgetTester tester) async {
  final scrollable = find.byType(Scrollable).first;
  for (var i = 0; i < 16; i++) {
    final position = tester.state<ScrollableState>(scrollable).position;
    if (position.pixels >= position.maxScrollExtent) break;
    position.jumpTo(
      (position.pixels + 600).clamp(0.0, position.maxScrollExtent),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(debugResetPlanLimitSheetState);

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final lang = locale.languageCode;

    group('360dp, 1.3x text, $lang', () {
      testWidgets('projects home at both limits', (tester) async {
        final semantics = tester.ensureSemantics();
        await pumpHarness(
          tester,
          child: const ProjectsHomeScreen(),
          membership: Membership.demo(projects: 10, workspaceHours: 3),
          projects: fakeProjects(),
          locale: locale,
          size: _phone,
          textScale: _largeText,
        );

        // Checked one by one: the framework's SearchBar reports its inner
        // text field (not the 52dp bar) to the blanket guidelines.
        for (final target in [
          find.byKey(const ValueKey('projects-home-create')),
          find.byKey(const ValueKey('projects-home-search')),
          find.byKey(const ValueKey('project-terminal-shop')),
          find.byKey(const ValueKey('project-chat-shop')),
          find.byKey(const ValueKey('project-preview-shop')),
        ]) {
          final size = tester.getSize(target);
          expect(size.height, greaterThanOrEqualTo(48), reason: '$target');
          expect(size.width, greaterThanOrEqualTo(48), reason: '$target');
        }
        for (final button in tester.widgetList<IconButton>(
          find.byType(IconButton),
        )) {
          expect(button.tooltip, isNotEmpty, reason: '${button.icon}');
        }
        await _scrollThrough(tester);
        semantics.dispose();
        await disposeHarness(tester);
      });

      testWidgets('projects home: empty and loading', (tester) async {
        await pumpHarness(
          tester,
          child: const ProjectsHomeScreen(),
          membership: Membership.demo(projects: 0, workspaceHours: 0),
          locale: locale,
          size: _phone,
          textScale: _largeText,
        );
        await _scrollThrough(tester);
        await disposeHarness(tester);

        await pumpHarness(
          tester,
          child: const ProjectsHomeScreen(),
          locale: locale,
          size: _phone,
          textScale: _largeText,
          membershipLoading: true,
          projectsLoading: true,
        );
        await disposeHarness(tester);
      });

      for (final plan in PlanId.values) {
        testWidgets('plan screen on ${plan.name}, monthly and yearly', (
          tester,
        ) async {
          final semantics = tester.ensureSemantics();
          await pumpHarness(
            tester,
            child: PlanScreen(
              walletService: FakeWalletService(
                subscription: plan == PlanId.free
                    ? SubscriptionState.none
                    : SubscriptionState(
                        canCancel: true,
                        canResume: false,
                        packageName: '${plan.name}-monthly',
                      ),
                orders: fakeOrders(),
              ),
            ),
            membership: Membership.demo(
              plan: plan,
              projects: plan == PlanId.free ? 10 : 37,
              workspaceHours: plan == PlanId.free ? 3 : 21.5,
              expiresAt: plan == PlanId.free ? null : DateTime.utc(2027, 1, 1),
            ),
            locale: locale,
            size: _phone,
            textScale: _largeText,
          );

          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));

          const toggle = ValueKey('plan-billing-toggle');
          await tester.scrollUntilVisible(
            find.byKey(toggle),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pump(const Duration(milliseconds: 50));
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await tester.tap(
            find
                .descendant(of: find.byKey(toggle), matching: find.byType(Text))
                .last,
          );
          await tester.pump(const Duration(milliseconds: 300));
          await _scrollThrough(tester);
          semantics.dispose();
          await disposeHarness(tester);
        });
      }

      testWidgets('account screen', (tester) async {
        final semantics = tester.ensureSemantics();
        await pumpHarness(
          tester,
          child: AccountScreen(balanceLoader: () async => 1234.5),
          membership: Membership.demo(projects: 10, workspaceHours: 3),
          locale: locale,
          size: _phone,
          textScale: _largeText,
        );

        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await _scrollThrough(tester);
        semantics.dispose();
        await disposeHarness(tester);
      });

      for (final kind in PlanLimitKind.values) {
        testWidgets('plan limit sheet: ${kind.name}', (tester) async {
          final semantics = tester.ensureSemantics();
          await pumpHarness(
            tester,
            child: const ProjectsHomeScreen(),
            membership: Membership.demo(projects: 10, workspaceHours: 3),
            projects: fakeProjects(),
            locale: locale,
            size: _phone,
            textScale: _largeText,
          );
          showPlanLimitSheet(
            tester.element(find.byType(ProjectsHomeScreen)),
            kind,
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 600));

          expect(
            find.byKey(ValueKey('plan-limit-sheet-${kind.name}')),
            findsOneWidget,
          );
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          semantics.dispose();
          await disposeHarness(tester);
        });
      }

      testWidgets('top-up sheet', (tester) async {
        final semantics = tester.ensureSemantics();
        await pumpHarness(
          tester,
          child: const Scaffold(body: SizedBox.expand()),
          locale: locale,
          size: _phone,
          textScale: _largeText,
        );
        showAdaptiveModal<void>(
          context: tester.element(find.byType(Scaffold)),
          builder: (_) => const TopUpDialog(),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));

        expect(find.byType(TopUpDialog), findsOneWidget);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        semantics.dispose();
        await disposeHarness(tester);
      });
    });
  }
}
