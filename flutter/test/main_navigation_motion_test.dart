import 'package:d1vai_app/models/membership.dart';
import 'package:d1vai_app/providers/auth_provider.dart';
import 'package:d1vai_app/providers/locale_provider.dart';
import 'package:d1vai_app/providers/membership_provider.dart';
import 'package:d1vai_app/providers/organization_provider.dart';
import 'package:d1vai_app/providers/project_provider.dart';
import 'package:d1vai_app/providers/theme_provider.dart';
import 'package:d1vai_app/screens/main_screen.dart';
import 'package:d1vai_app/screens/projects_home_screen.dart';
import 'package:d1vai_app/screens/terminal_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _app() {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider(create: (_) => AuthProvider()),
      ChangeNotifierProvider(create: (_) => ProjectProvider()),
      ChangeNotifierProvider(create: (_) => OrganizationProvider()),
      ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ChangeNotifierProvider(create: (_) => LocaleProvider()),
      ChangeNotifierProvider(
        create: (_) =>
            MembershipProvider(fetcher: () async => Membership.demo()),
      ),
    ],
    child: const MaterialApp(home: MainScreen()),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('phone layout uses a Material 3 NavigationBar with four tabs', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_app());
    await tester.pump();

    NavigationBar bar() =>
        tester.widget(find.byKey(const ValueKey('main-nav-bar')));

    expect(bar().destinations, hasLength(4));
    expect(bar().selectedIndex, 0);
    expect(find.byKey(const ValueKey('main-nav-rail')), findsNothing);
    expect(find.byType(ProjectsHomeScreen), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('main-nav-item-1')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(bar().selectedIndex, 1);
    expect(find.byType(TerminalScreen), findsOneWidget);

    for (final index in const [0, 1, 0]) {
      await tester.tap(find.byKey(ValueKey('main-nav-item-$index')));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump(const Duration(milliseconds: 400));

    expect(bar().selectedIndex, 0);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('wide layout switches to a NavigationRail', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1100, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_app());
    await tester.pump();

    expect(find.byKey(const ValueKey('main-nav-rail')), findsOneWidget);
    expect(find.byKey(const ValueKey('main-nav-bar')), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
