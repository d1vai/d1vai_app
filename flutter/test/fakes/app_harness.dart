import 'dart:io';
import 'dart:ui' as ui;

import 'package:d1vai_app/core/theme/app_theme.dart';
import 'package:d1vai_app/l10n/app_localizations.dart';
import 'package:d1vai_app/models/membership.dart';
import 'package:d1vai_app/models/project.dart';
import 'package:d1vai_app/providers/auth_provider.dart';
import 'package:d1vai_app/providers/editor_preferences_provider.dart';
import 'package:d1vai_app/providers/locale_provider.dart';
import 'package:d1vai_app/providers/macos_menu_controller.dart';
import 'package:d1vai_app/providers/membership_provider.dart';
import 'package:d1vai_app/providers/organization_provider.dart';
import 'package:d1vai_app/providers/profile_provider.dart';
import 'package:d1vai_app/providers/project_provider.dart';
import 'package:d1vai_app/providers/theme_provider.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_fakes.dart';

const ValueKey<String> kHarnessBoundaryKey = ValueKey('harness-boundary');

final MacosMenuController _menuController = MacosMenuController();

class HarnessHandles {
  HarnessHandles({required this.membership, required this.projects});

  final MembershipProvider membership;
  final FakeProjectProvider projects;
}

/// Pumps [child] inside the real app theme, localizations and providers,
/// with every network-facing dependency replaced by an in-memory fake.
Future<HarnessHandles> pumpHarness(
  WidgetTester tester, {
  required Widget child,
  Membership? membership,
  bool signedIn = true,
  List<UserProject>? projects,
  Locale locale = const Locale('en'),
  Brightness brightness = Brightness.light,
  Size size = const Size(412, 915),
  double pixelRatio = 1,
  double textScale = 1,
  bool realShadows = false,
  bool membershipLoading = false,
  bool projectsLoading = false,
  TargetPlatform? platform,
  Map<String, Object> preferences = const {},
  bool pushed = false,
}) async {
  // The test host is a desktop. [disposeHarness] clears the override again,
  // which the framework requires before a test ends.
  if (platform != null) debugDefaultTargetPlatformOverride = platform;
  // Tests paint shadows as solid outlines unless told otherwise;
  // [captureHarness] restores the default.
  if (realShadows) debugDisableShadows = false;
  SharedPreferences.setMockInitialValues(preferences);
  tester.view.physicalSize = size * pixelRatio;
  tester.view.devicePixelRatio = pixelRatio;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

  final demo = membership ?? Membership.demo();
  final membershipProvider = MembershipProvider(fetcher: () async => demo)
    ..debugSetMembership(signedIn && !membershipLoading ? demo : null);
  final projectProvider = FakeProjectProvider(
    projects ?? const [],
    projectsLoading,
  );
  final organizations = OrganizationProvider(
    service: FakeOrganizationService(),
  );
  final localeProvider = LocaleProvider();
  await localeProvider.setLocale(locale);

  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthProvider>(
          create: (_) => FakeAuthProvider(signedIn ? fakeUser() : null),
        ),
        ChangeNotifierProvider<ProjectProvider>.value(value: projectProvider),
        ChangeNotifierProvider.value(value: organizations),
        ChangeNotifierProvider.value(value: membershipProvider),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
        ChangeNotifierProvider.value(value: localeProvider),
        ChangeNotifierProvider(create: (_) => ProfileProvider()),
        ChangeNotifierProvider(create: (_) => EditorPreferencesProvider()),
        // Not owned by the tree: it notifies from post-frame callbacks.
        ChangeNotifierProvider.value(value: _menuController),
      ],
      child: RepaintBoundary(
        key: kHarnessBoundaryKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: locale,
          supportedLocales: LocaleProvider.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          themeMode: brightness == Brightness.dark
              ? ThemeMode.dark
              : ThemeMode.light,
          themeAnimationDuration: Duration.zero,
          theme: AppTheme.light(locale),
          darkTheme: AppTheme.dark(locale),
          // [pushed] shows the screen the way the router does: on top of
          // another page, so its app bar has a back button.
          home: pushed ? null : child,
          onGenerateRoute: pushed
              ? (_) => MaterialPageRoute<void>(builder: (_) => const Scaffold())
              : null,
          onGenerateInitialRoutes: pushed
              ? (_) => [
                  MaterialPageRoute<void>(builder: (_) => const Scaffold()),
                  MaterialPageRoute<void>(builder: (_) => child),
                ]
              : null,
        ),
      ),
    ),
  );
  // Let post-frame loaders and their fake futures complete.
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
  return HarnessHandles(
    membership: membershipProvider,
    projects: projectProvider,
  );
}

Future<void> disposeHarness(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 30));
  debugDefaultTargetPlatformOverride = null;
}

/// Writes what is currently on screen to [path] as a PNG.
Future<void> captureHarness(WidgetTester tester, String path) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(kHarnessBoundaryKey),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(
      pixelRatio: tester.view.devicePixelRatio,
    );
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(data!.buffer.asUint8List());
  });
  debugDisableShadows = true;
}
