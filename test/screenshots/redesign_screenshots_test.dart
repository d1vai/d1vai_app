// Renders the redesigned screens to PNG files for visual review.
//
// Skipped unless D1V_SCREENSHOT_DIR is set:
//
//   D1V_SCREENSHOT_DIR=/tmp/shots D1V_SCREENSHOT_LOCALE=en \
//     flutter test test/screenshots/redesign_screenshots_test.dart
//
// Run once per locale (en / zh): CJK text needs a different font file
// registered under the default family, which cannot change within a process.
import 'dart:io';

import 'package:d1vai_app/models/membership.dart';
import 'package:d1vai_app/screens/account_screen.dart';
import 'package:d1vai_app/screens/main_screen.dart';
import 'package:d1vai_app/screens/plan_screen.dart';
import 'package:d1vai_app/services/wallet_service.dart';
import 'package:d1vai_app/widgets/plan/plan_limit_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../fakes/app_fakes.dart';
import '../fakes/app_harness.dart';

const _cjkFontCandidates = [
  '/Library/Fonts/Arial Unicode.ttf',
  '/System/Library/Fonts/Supplemental/Arial Unicode.ttf',
  '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
];

Future<void> _loadFamily(String family, List<String> paths) async {
  final loader = FontLoader(family);
  var any = false;
  for (final path in paths) {
    final file = File(path);
    if (!file.existsSync()) continue;
    final bytes = file.readAsBytesSync();
    loader.addFont(Future.value(ByteData.view(bytes.buffer)));
    any = true;
  }
  if (any) await loader.load();
}

Future<void> _loadFonts({required bool cjk}) async {
  final root = Platform.environment['FLUTTER_ROOT'] ?? '';
  final fonts = '$root/bin/cache/artifacts/material_fonts';
  if (cjk) {
    final path = _cjkFontCandidates.firstWhere(
      (p) => File(p).existsSync(),
      orElse: () => '',
    );
    if (path.isNotEmpty) await _loadFamily('Roboto', [path]);
  } else {
    await _loadFamily('Roboto', [
      '$fonts/Roboto-Regular.ttf',
      '$fonts/Roboto-Medium.ttf',
      '$fonts/Roboto-Bold.ttf',
    ]);
  }
  await _loadFamily('MaterialIcons', ['$fonts/MaterialIcons-Regular.otf']);
  await _loadFamily('SmileySans', ['assets/fonts/SmileySans-Oblique.ttf']);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final outDir = Platform.environment['D1V_SCREENSHOT_DIR'] ?? '';
  final localeCode = Platform.environment['D1V_SCREENSHOT_LOCALE'] ?? 'en';
  final locale = Locale(localeCode);
  final skip = outDir.isEmpty;

  setUpAll(() async {
    if (skip) return;
    await _loadFonts(cjk: localeCode == 'zh');
  });
  setUp(debugResetPlanLimitSheetState);

  String out(String name) => '$outDir/${name}_$localeCode.png';

  for (final brightness in Brightness.values) {
    final mode = brightness.name;

    testWidgets('home $mode', skip: skip, (tester) async {
      await pumpHarness(
        tester,
        child: const MainScreen(),
        membership: Membership.demo(plan: PlanId.build, projects: 4),
        projects: fakeProjects(emoji: false),
        locale: locale,
        realShadows: true,
        brightness: brightness,
        pixelRatio: 2,
      );
      await captureHarness(tester, out('home_$mode'));
      await disposeHarness(tester);
    });

    testWidgets('plan $mode', skip: skip, (tester) async {
      await pumpHarness(
        tester,
        child: PlanScreen(
          walletService: FakeWalletService(
            subscription: const SubscriptionState(
              canCancel: true,
              canResume: false,
              packageName: 'build-monthly',
            ),
            orders: fakeOrders(),
          ),
        ),
        membership: Membership.demo(
          plan: PlanId.build,
          projects: 4,
          workspaceHours: 21.5,
          expiresAt: DateTime.utc(2027, 1, 1),
        ),
        locale: locale,
        realShadows: true,
        brightness: brightness,
        size: const Size(412, 3300),
        pixelRatio: 2,
      );
      await captureHarness(tester, out('plan_$mode'));
      await disposeHarness(tester);
    });

    testWidgets('account $mode', skip: skip, (tester) async {
      await pumpHarness(
        tester,
        child: AccountScreen(balanceLoader: () async => 23.5),
        membership: Membership.demo(plan: PlanId.build, projects: 4),
        locale: locale,
        realShadows: true,
        brightness: brightness,
        size: const Size(412, 1500),
        pixelRatio: 2,
      );
      await captureHarness(tester, out('account_$mode'));
      await disposeHarness(tester);
    });
  }

  testWidgets('home near limits (free plan)', skip: skip, (tester) async {
    await pumpHarness(
      tester,
      child: const MainScreen(),
      membership: Membership.demo(projects: 10, workspaceHours: 2.7),
      projects: fakeProjects(emoji: false),
      locale: locale,
      realShadows: true,
      pixelRatio: 2,
    );
    await captureHarness(tester, out('home_free_limits'));
    await disposeHarness(tester);
  });

  testWidgets('home empty state', skip: skip, (tester) async {
    await pumpHarness(
      tester,
      child: const MainScreen(),
      membership: Membership.demo(projects: 0, workspaceHours: 0),
      locale: locale,
      realShadows: true,
      pixelRatio: 2,
    );
    await captureHarness(tester, out('home_empty'));
    await disposeHarness(tester);
  });

  testWidgets('home on a tablet (navigation rail)', skip: skip, (tester) async {
    await pumpHarness(
      tester,
      child: const MainScreen(),
      membership: Membership.demo(plan: PlanId.launch, projects: 4),
      projects: fakeProjects(emoji: false),
      locale: locale,
      realShadows: true,
      size: const Size(1180, 820),
      pixelRatio: 1.5,
    );
    await captureHarness(tester, out('home_tablet'));
    await disposeHarness(tester);
  });

  testWidgets('gifted plan', skip: skip, (tester) async {
    await pumpHarness(
      tester,
      child: PlanScreen(walletService: FakeWalletService()),
      membership: Membership.demo(
        plan: PlanId.launch,
        source: MembershipSource.grant,
        expiresAt: DateTime.utc(2027, 3, 1),
      ),
      locale: locale,
      realShadows: true,
      pixelRatio: 2,
    );
    await captureHarness(tester, out('plan_grant'));
    await disposeHarness(tester);
  });

  for (final kind in PlanLimitKind.values) {
    testWidgets('limit sheet ${kind.name}', skip: skip, (tester) async {
      await pumpHarness(
        tester,
        child: const MainScreen(),
        membership: Membership.demo(projects: 10, workspaceHours: 3),
        projects: fakeProjects(emoji: false),
        locale: locale,
        realShadows: true,
        pixelRatio: 2,
      );
      final context = tester.element(
        find.byKey(const ValueKey('projects-home-create')),
      );
      showPlanLimitSheet(context, kind);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await captureHarness(tester, out('limit_sheet_${kind.name}'));
      await disposeHarness(tester);
    });
  }
}
