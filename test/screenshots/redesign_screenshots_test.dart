// Renders the redesigned screens to PNG files for visual review.
//
// Skipped unless D1V_SCREENSHOT_DIR is set:
//
//   D1V_SCREENSHOT_DIR=/tmp/shots D1V_SCREENSHOT_LOCALE=en \
//     D1V_SCREENSHOT_SIZE=360x800 D1V_SCREENSHOT_TEXT_SCALE=1.3 \
//     flutter test test/screenshots/redesign_screenshots_test.dart
//
// Run once per locale (en / zh): CJK text needs a different font file
// registered under the default family, which cannot change within a process.
// Size defaults to 412x915 and text scale to 1.0.
import 'dart:io';

import 'package:d1vai_app/models/membership.dart';
import 'package:d1vai_app/screens/account_screen.dart';
import 'package:d1vai_app/screens/login_screen.dart';
import 'package:d1vai_app/screens/main_screen.dart';
import 'package:d1vai_app/screens/plan_screen.dart';
import 'package:d1vai_app/screens/project_detail_screen.dart';
import 'package:d1vai_app/services/wallet_service.dart';
import 'package:d1vai_app/widgets/adaptive_modal.dart';
import 'package:d1vai_app/widgets/plan/plan_limit_sheet.dart';
import 'package:d1vai_app/widgets/topup_dialog.dart';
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

Size _parseSize(String raw) {
  final parts = raw.toLowerCase().split('x');
  if (parts.length != 2) return const Size(412, 915);
  return Size(
    double.tryParse(parts[0]) ?? 412,
    double.tryParse(parts[1]) ?? 915,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final env = Platform.environment;
  final outDir = env['D1V_SCREENSHOT_DIR'] ?? '';
  final localeCode = env['D1V_SCREENSHOT_LOCALE'] ?? 'en';
  final phone = _parseSize(env['D1V_SCREENSHOT_SIZE'] ?? '');
  final textScale =
      double.tryParse(env['D1V_SCREENSHOT_TEXT_SCALE'] ?? '') ?? 1.0;
  final locale = Locale(localeCode);
  final skip = outDir.isEmpty;
  Size tall(double height) => Size(phone.width, height * textScale);

  setUpAll(() async {
    if (skip) return;
    await _loadFonts(cjk: localeCode == 'zh');
  });
  setUp(debugResetPlanLimitSheetState);

  String out(String name) =>
      '$outDir/${name}_${localeCode}_${phone.width.toInt()}_s$textScale.png';

  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    Membership? membership,
    bool signedIn = true,
    bool withProjects = true,
    Brightness brightness = Brightness.light,
    Size? size,
    bool membershipLoading = false,
    bool projectsLoading = false,
    bool preview = true,
  }) async {
    await pumpHarness(
      tester,
      child: child,
      membership: membership,
      signedIn: signedIn,
      projects: withProjects
          ? fakeProjects(emoji: false, preview: preview)
          : null,
      locale: locale,
      realShadows: true,
      brightness: brightness,
      size: size ?? phone,
      pixelRatio: 2,
      textScale: textScale,
      membershipLoading: membershipLoading,
      projectsLoading: projectsLoading,
    );
  }

  FakeWalletService subscribedWallet(String package) => FakeWalletService(
    subscription: SubscriptionState(
      canCancel: true,
      canResume: false,
      packageName: package,
    ),
    orders: fakeOrders(),
  );

  for (final brightness in Brightness.values) {
    final mode = brightness.name;

    testWidgets('home $mode', skip: skip, (tester) async {
      await pump(
        tester,
        const MainScreen(),
        membership: Membership.demo(plan: PlanId.build, projects: 4),
        brightness: brightness,
      );
      await captureHarness(tester, out('home_$mode'));
      await disposeHarness(tester);
    });

    testWidgets('plan $mode', skip: skip, (tester) async {
      await pump(
        tester,
        PlanScreen(walletService: subscribedWallet('build-monthly')),
        membership: Membership.demo(
          plan: PlanId.build,
          projects: 4,
          workspaceHours: 21.5,
          expiresAt: DateTime.utc(2027, 1, 1),
        ),
        brightness: brightness,
        size: tall(3300),
      );
      await captureHarness(tester, out('plan_build_$mode'));
      await disposeHarness(tester);
    });

    testWidgets('account $mode', skip: skip, (tester) async {
      await pump(
        tester,
        AccountScreen(balanceLoader: () async => 23.5),
        membership: Membership.demo(plan: PlanId.build, projects: 4),
        brightness: brightness,
        size: tall(1500),
      );
      await captureHarness(tester, out('account_$mode'));
      await disposeHarness(tester);
    });

    testWidgets('login $mode', skip: skip, (tester) async {
      await pump(
        tester,
        const LoginScreen(),
        signedIn: false,
        brightness: brightness,
      );
      await captureHarness(tester, out('login_$mode'));
      await disposeHarness(tester);
    });

    testWidgets('top-up $mode', skip: skip, (tester) async {
      await pump(
        tester,
        PlanScreen(walletService: FakeWalletService()),
        brightness: brightness,
      );
      final context = tester.element(find.byType(PlanScreen));
      showAdaptiveModal<void>(
        context: context,
        builder: (_) => const TopUpDialog(),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await captureHarness(tester, out('topup_$mode'));
      await disposeHarness(tester);
    });

    testWidgets('project detail $mode', skip: skip, (tester) async {
      await pump(
        tester,
        const ProjectDetailScreen(projectId: 'crm'),
        membership: Membership.demo(plan: PlanId.build, projects: 4),
        brightness: brightness,
        // The live preview is a platform web view, which tests cannot host.
        preview: false,
      );
      await tester.pump(const Duration(seconds: 1));
      await captureHarness(tester, out('project_detail_$mode'));
      await disposeHarness(tester);
    });
  }

  testWidgets('home near limits (free plan)', skip: skip, (tester) async {
    await pump(
      tester,
      const MainScreen(),
      membership: Membership.demo(projects: 10, workspaceHours: 3),
    );
    await captureHarness(tester, out('home_free_limits'));
    await disposeHarness(tester);
  });

  testWidgets('home empty state', skip: skip, (tester) async {
    await pump(
      tester,
      const MainScreen(),
      membership: Membership.demo(projects: 0, workspaceHours: 0),
      withProjects: false,
    );
    await captureHarness(tester, out('home_empty'));
    await disposeHarness(tester);
  });

  testWidgets('home loading', skip: skip, (tester) async {
    await pump(
      tester,
      const MainScreen(),
      withProjects: false,
      membershipLoading: true,
      projectsLoading: true,
    );
    await captureHarness(tester, out('home_loading'));
    await disposeHarness(tester);
  });

  testWidgets('home signed out', skip: skip, (tester) async {
    await pump(tester, const MainScreen(), signedIn: false);
    await captureHarness(tester, out('home_signed_out'));
    await disposeHarness(tester);
  });

  testWidgets('home on a tablet (navigation rail)', skip: skip, (tester) async {
    await pump(
      tester,
      const MainScreen(),
      membership: Membership.demo(plan: PlanId.launch, projects: 4),
      size: const Size(1180, 820),
    );
    await captureHarness(tester, out('home_tablet'));
    await disposeHarness(tester);
  });

  testWidgets('plan: free, hours used up', skip: skip, (tester) async {
    await pump(
      tester,
      PlanScreen(walletService: FakeWalletService()),
      membership: Membership.demo(projects: 10, workspaceHours: 3),
      size: tall(3300),
    );
    await captureHarness(tester, out('plan_free_exhausted'));
    await disposeHarness(tester);
  });

  testWidgets('plan: launch, yearly prices', skip: skip, (tester) async {
    await pump(
      tester,
      PlanScreen(walletService: subscribedWallet('launch-yearly')),
      membership: Membership.demo(
        plan: PlanId.launch,
        projects: 37,
        workspaceHours: 212,
        expiresAt: DateTime.utc(2027, 11, 20),
      ),
      size: tall(3300),
    );
    await tester.tap(
      find
          .descendant(
            of: find.byKey(const ValueKey('plan-billing-toggle')),
            matching: find.byType(Text),
          )
          .last,
    );
    await tester.pump(const Duration(milliseconds: 400));
    await captureHarness(tester, out('plan_launch_yearly'));
    await disposeHarness(tester);
  });

  testWidgets('plan: first screenful', skip: skip, (tester) async {
    await pump(
      tester,
      PlanScreen(walletService: FakeWalletService()),
      membership: Membership.demo(projects: 9, workspaceHours: 2.6),
    );
    await captureHarness(tester, out('plan_fold'));
    await disposeHarness(tester);
  });

  testWidgets('plan: signed out', skip: skip, (tester) async {
    await pump(
      tester,
      PlanScreen(walletService: FakeWalletService()),
      signedIn: false,
      size: tall(2600),
    );
    await captureHarness(tester, out('plan_signed_out'));
    await disposeHarness(tester);
  });

  testWidgets('gifted plan', skip: skip, (tester) async {
    await pump(
      tester,
      PlanScreen(walletService: FakeWalletService()),
      membership: Membership.demo(
        plan: PlanId.launch,
        source: MembershipSource.grant,
        expiresAt: DateTime.utc(2027, 3, 1),
      ),
    );
    await captureHarness(tester, out('plan_grant'));
    await disposeHarness(tester);
  });

  testWidgets('account first screenful', skip: skip, (tester) async {
    await pump(
      tester,
      AccountScreen(balanceLoader: () async => 23.5),
      membership: Membership.demo(projects: 10, workspaceHours: 3),
    );
    await captureHarness(tester, out('account_fold'));
    await disposeHarness(tester);
  });

  for (final kind in PlanLimitKind.values) {
    testWidgets('limit sheet ${kind.name}', skip: skip, (tester) async {
      await pump(
        tester,
        const MainScreen(),
        membership: Membership.demo(projects: 10, workspaceHours: 3),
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
